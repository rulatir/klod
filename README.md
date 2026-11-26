# klod
A simple bubblewrapper to host an AI harness.

- `klod [project-dir]` starts a shell in which the paths listed in
  `<project-dir>/.agentsdeny` are denied.
- `klod --run [project-dir] -- <command>` runs `<command>` there in place of
  the shell.
- `klod --exec-grant <exe>=<right>` runs one executable inside klod's
  directory with rights that the rest of the sandbox lacks. Each right is a
  file in `grants/` that names the deny-rule groups it lifts.
- `agent` reads `./.agentrc`, runs its provisioners (`provisioners/`), then
  klod, then the agent UI it names. See `notes/agent-plan.md`.

Tests: `test/run-tests.sh` (klod) and `test/agent-tests.sh` (agent). Both
need `sudo` for their AppArmor tests.
