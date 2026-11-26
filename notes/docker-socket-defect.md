# Defect: a denied Unix socket stays reachable

Found 2026-11-20 in a cerise session. Fixed for Docker on 2026-11-21; see
"What klod does now". The sections after it record the investigation.

## What klod does now

The user's decision (2026-11-20): if an AppArmor version that mediates Unix
socket connections is installable from the normal Arch repositories, use it;
otherwise start the sandbox without the group `docker`. AppArmor 5.0.2 is in
`extra-testing` only, so klod removes the group.

- `.agentrc` states the intention: `docker = no` (default `yes`; needs
  `klod = yes`). `agent` then calls `klod --no-docker --run ...`.
- `klod --no-docker` starts the sandbox with a second `sudo` command
  (`setpriv --groups`) that passes every group of the user except `docker`.
  `/run/docker.sock` need not exist when klod starts.
- klod stops with a message when the removal cannot work: `docker` is the
  user's primary group, the socket belongs to the user, or the socket's mode
  admits every user.
- A Unix socket that `.agentsdeny` lists and that exists when klod starts:
  klod removes the socket's group in the same way. A listed socket that does
  not exist yet stays reachable once created. The file deny rule stops no
  socket connection (table below).
- Tests: section `--no-docker:` in `test/run-tests.sh`, `docker = no` cases
  in `test/agent-tests.sh`. Both suites passed on 2026-11-21 09:31 (58/58,
  66/66).

## What happens

- `.agentsdeny` of cerise lists the Docker socket. `klod --print-profile
  /home/rulatir/projects/cerise | grep -n docker` prints
  `57:  deny "/run/docker.sock{,/,/**}" rwlkmx,` (the user's run, 2026-11-20).
- A Claude session under the profile `klod_cerise_47209` (enforce) ran
  `docker ps`, `docker inspect`, `docker exec` and `docker compose` on
  2026-11-18 and 2026-11-20. Every call reached the daemon.
- Through the daemon a process reads what klod masks: `docker inspect` prints
  a container's env with its secrets, `docker exec` reads files inside a
  container, a new container can mount any host path.

## Why the rule does not hold (not established)

`write_profile` writes one blanket rule per kind (`file,`, `unix,`,
`network,`, ...) and then a file rule `deny <path> rwlkmx,` per entry. A
program does not open a socket as a file; it asks the kernel to connect to
it. Two candidates, neither confirmed:

- The kernel asks AppArmor a `unix` question for the connection. The blanket
  `unix,` allows it, and the file deny rule is not consulted.
- The kernel asks a file question with a path other than `/run/docker.sock`.
  Inside the sandbox `/run` is a mount of its own.

The kernel log would show which. The session could not read it.

## First requirement (user, 2026-11-20; replaced by the decision above)

"Of course klod should check WHAT sits under the path, and create a rule of
the APPROPRIATE kind."

- [ ] For each deny entry klod looks at what is at the resolved path and
      writes the kind of rule that denies access to that kind of thing: a
      file rule for a file or a directory, a socket rule for a Unix socket.
- [ ] A process inside the sandbox cannot connect to a Unix socket that
      `.agentsdeny` lists. The test suite has a test that connects to a
      listed socket and expects a failure; today the tests only read a
      masked file.

## Read in apparmor.d(5) on the machine, 2026-11-20

- "Unix domain sockets with file system paths are mediated via file access
  rules." The file deny rule is the kind of rule that applies, so the first
  candidate above is contradicted by the manual.
- `attach_disconnected`: "this mode is unsafe and can result in aliasing and
  access to objects that should not be allowed." klod's profile has this
  flag. A socket made by a daemon outside the sandbox may be such an object,
  and AppArmor may then see it under a name other than `/run/docker.sock`.
  This fits the second candidate. Not confirmed.

## Probes run by the user, 2026-11-20

`scrap/socket-probe.sh` (through klod): the sandbox connected to a listed
socket inside the project folder and to one under `/run/user/<uid>`. So the
path seen inside the sandbox is not the cause: klod stops no connection to
any listed socket.

`scrap/abi-probe.sh` (no klod, no bwrap; profiles of klod's form under
`aa-exec`), kernel 7.3.4-arch1-2, parser 4.1.8:

| ABI line | read of a denied file | connection to a denied socket |
|---|---|---|
| `abi <abi/4.0>,` (klod today) | denied | allowed |
| none | denied | allowed |
| `abi <kernel>,` | denied | allowed |

No AppArmor denial for the socket in the kernel log. The kernel lists Unix
socket mediation only as `network_v9/af_unix`; `network_v8/af_unix` is
absent. The newest ABI file installed is 4.0, which has `network_v8` only.
Conclusion so far: with this parser and this kernel, a file deny rule does
not stop a connection to a socket, whatever the ABI line; the statement in
apparmor.d(5) does not hold here. Whether a parser that knows `network_v9`
makes it hold is not tested.

