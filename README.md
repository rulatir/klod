# klod
A simple bubblewrapper to host an AI harness.

klod runs a command in a bubblewrap sandbox, under an AppArmor profile that
allows everything and denies the paths klod is given. klod keeps those
denials in named rule groups:

- `deny-list`: the entries of `<project-dir>/.agentsdeny` without a prefix,
  and the paths given with `--deny`.
- `agent-only`: the `.agentsdeny` entries written with the prefix
  `agent-only:`.
- `git-read-only`: the Git repository state that `--git-read-only` makes
  read-only, for the primary project and every federation member.

The sandbox profile always applies `deny-list`, and it applies
`git-read-only` when the flag is given.

- `klod [project-dir]` starts a shell in that sandbox.
- `klod --run [project-dir] -- <command>` runs `<command>` there in place of
  the shell.
- `klod --exec-layer <exe>[=<group>,...]` starts a layer at `<exe>`. A layer
  is a second AppArmor profile that is stacked on the sandbox profile when
  `<exe>` runs: both profiles stay applied to `<exe>` and to every process
  it starts, so the process can only lose access, never gain it. The layer
  applies the rule groups named after `=`, and a bare option applies every
  group. `agent-only` entries are denied only to layers, so the app that
  starts the agent keeps access to them while the agent does not.
- `agent` reads `./.agentrc`, runs its provisioners (`provisioners/`), then
  klod, then the agent UI it names. See `notes/agent-plan.md`.
- Federation: a profile's `federation = <file>` in `.agentrc` joins a
  manifest of member project directories (`member = <dir>` lines). Every
  member's `.agentsdeny` is merged into the sandbox, resolved against that
  member's directory. The project that starts `agent` must be a member; other
  invalid member entries are warnings and are ignored. `agent --federation
  <file>` overrides the manifest for one run, and `--no-federation` disables
  it.

Tests: `test/run-tests.sh` (klod) and `test/agent-tests.sh` (agent). Both
need `sudo` for their AppArmor tests.
