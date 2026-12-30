# `agent`: plan

`agent` starts the agent UI for the current directory. It reads `.agentrc` in
the current directory, runs the listed provisioners, optionally enters klod,
and runs the agent command line.

Status: implemented 2026-10-29; the items below marked open need a run with
sudo or AWS.

## Acceptance criteria

Every item is checked before `agent` is called done.

- [x] `agent` is one word on PATH in every shell, zuu shell or not
      (`~/.local/bin/agent` symlink to `~/projects/klod/agent`).
- [x] `agent` reads `.agentrc` from the current directory and stops with an
      error when it is missing.
- [x] `.agentrc` names the agent command line (the UI to run).
- [x] `.agentrc` says whether the command runs under klod.
- [x] `.agentrc` lists the provisioners to run.
- [x] The IAM role assumption of `thenard/bin/agent-sandbox` is available as
      the provisioner `aws` (`provisioners/aws`).
- [ ] `aws` works outside the zuu shell; `.agentrc` names the credential
      files it assumes the role with. Open: needs a real assume-role run.
- [x] `claude-desktop` runs through `agent` with klod and `aws`:
      `command = claude-desktop --profile <name>`. 2026-10-29 run.
- [x] `agent` does not run `.agentrc` as code.
- [x] A process inside the sandbox cannot change `.agentrc`: with
      `klod = yes`, `agent` stops unless `.agentsdeny` lists `.agentrc` and
      `.agentsdeny`.
- [x] `agent` runs the command in the foreground and returns after the
      command exits, so provisioner cleanup runs after the agent UI quits.
- [ ] Quitting the agent UI returns the prompt in the terminal where `agent`
      runs. Open: 2026-10-29 closing the claude-desktop window left the
      main process running with no tray icon, so there was no way to quit
      and `agent` did not return. The fix must not turn off the tray or
      any other app feature, and must be part of `agent`, not a manual
      change to the app's config. It must enforce, not depend on the app:
      when the last window closes, the app dies. Provisioner
      `last-window` does this. 2026-10-29 real run: the app died after the
      window closed, the chain exited, `aws` cleaned up.
- [ ] A login in the agent UI persists to the next `agent` run. Open:
      2026-10-29 the tree kill dropped the login (no session cookie,
      `Cookies-journal` from the kill); `last-window` now sends SIGTERM to
      the window owner only. Needs a run: log in, close, start again.
- [x] Plain `klod` and `thenard/bin/agent-sandbox` keep working unchanged.
      `agent-sandbox` is untouched; klod's existing tests pass.
- [x] klod's `test/run-tests.sh` passes, including the new `[run]` tests;
      `test/agent-tests.sh` passes with its `[klod]` tests not skipped.
      2026-10-29: 46/46 and 23/23, no skips.
- [ ] A `claude-desktop` session through `agent` has everything a session under
      `agent-sandbox` had. See "Continuity with `~/.claude`".

## Continuity with `~/.claude`

Added 2026-11-09. The first design listed only the code of `agent-sandbox`
as requirements. A session under `agent-sandbox` runs Claude Code with the
default config directory `~/.claude`, so it also had that directory's
memory, transcripts, plans, history and login. The `claude-desktop`
provisioner moved Claude Code to `$AGENT_PROFILE_DIR/claude-code` and linked
six entries back. The rest stayed behind: on 2026-11-09 a cerise session
started with an empty memory directory, because
`projects/-home-rulatir-projects-cerise/memory` in the profile was a new
directory, not the link to the zuu memory store that `~/.claude` has.

### Requirements

1. Continuing work in `claude-desktop` through `agent` loses nothing that a
   session under `agent-sandbox` had: memory, transcripts (a session can be
   resumed from either), plans, file history, history, the login.
2. The baseline is the `claude` CLI run by the same user, with the same
   Claude account, in different directories. What those CLI sessions share
   (one `~/.claude`: login, `.claude.json`, history, plans, settings) is
   shared by `agent` sessions. What is per directory for them
   (`projects/<slug>/`: transcripts, memory) is per directory for `agent`
   sessions, and what is per session stays per session (state keyed by
   session id; the daemon directory that klod gives each sandbox, 96a4d3b).
   `.agentrc` can change this for a project only where it says so, as for
   memory (requirement 4).
3. The change from the first design is automatic and per project: the next
   `agent` run in a project directory migrates that run's profile. No manual
   step.
4. Memory is separate per project by default. Clones of `webzuu/zuu` for
   different eras share `~/.local/share/zuu-memory`. Each such clone sets
   `"autoMemoryDirectory": "~/.local/share/zuu-memory"` in its own
   `.claude/settings.local.json`, a documented Claude Code setting that
   terminal and `claude-desktop` sessions both read. `agent` does nothing
   for memory.
5. `.agentrc` is read from `$PWD` only, never from a parent directory.
   Worktrees and `claude-desktop` scratch folders
   (`~/.config/Claude-<profile>/scratch-workspaces/…`, made for a session
   with no project folder) get no handling of their own.
6. Migration deletes nothing.
7. When both sides have the same file, migration merges them automatically
   where the format allows. Where it does not, the copy with the most recent
   context wins, and the other copy is set aside in the profile and
   reported.

8. Every session listed in the `claude-desktop` sidebar before migration is
   still listed after it, and opens with its transcript. `claude-desktop`
   keeps the list
   outside `CLAUDE_CONFIG_DIR`, in its Electron data directory:
   `~/.config/Claude-<profile>/claude-code-sessions/<account>/<org>/local_<id>.json`,
   one file per session, with `cliSessionId` and `cwd`. Migration does not
   change those files. For each of them, the transcript
   `projects/<slug of cwd>/<cliSessionId>.jsonl` (and the directory of the
   same name) resolves under the profile's `CLAUDE_CONFIG_DIR` after
   migration, with every entry it had before. The migration test checks
   this for every record.

9. `agent` creates no dot file or dot directory directly under `$HOME`
   unless bare `claude` uses that path too (`~/.claude`, `~/.claude.json`).
   Other state goes under `$XDG_CONFIG_HOME` or `$XDG_DATA_HOME`.

10. An unchanged `.agentrc` keeps working. The next `agent` run with it
    migrates everything that a change to `agent`'s defaults, naming or
    layout affects, with no manual step.

11. Added 2026-11-10. Damage that an `agent` change causes is repaired by
    the next `agent` run with no manual step, the same as a migration.
    Requirement 3 covers it. Case: on 2026-11-10 the provisioner started
    `claude-desktop` without `CLAUDE_CONFIG_DIR`, so the launcher used
    `~/.claude-<profile>`. `claude-desktop` then removed the
    `cliSessionId` of each sidebar record it could not resume and gave the
    record a new session.
    Repair: `lib/repair-2026-11-10`, run by the provisioner before the
    command, once per profile, only under `claude-desktop-extra
    4.23118.0-6`. It merges `~/.claude-<profile>` into `~/.claude`
    (`~/.claude.json` keeps every key it has) and writes each removed
    `cliSessionId` back. It reads the removal from the `main.log` line of
    `clearStaleResumeHandle`. Undocumented logic is allowed here because
    this is a one-off tied to that release.

12. Added 2026-11-10. `agent` holds all knowledge of how to move any
    directory where the user used to run `claude` (in a terminal or under
    `agent-sandbox`) to `agent` with `claude-desktop`. It needs nothing
    stored in or for that directory beyond what `agent-sandbox` already
    read. No project gets a migration of its own.

### Merge rules

| Kind of file | Merge |
|---|---|
| JSONL (transcripts, `history.jsonl`) | lines of both copies, each once: the lines both start with, then the rest of the older file, then the rest of the newer one. No field is read. |
| memory files | see "Memory" below |
| plans and other Markdown | if one copy contains the other, the larger copy; otherwise the newer one |
| JSON state (`.claude.json`, caches) | key by key, the newer side winning a key both sides set, where the file allows it; otherwise the newer file |
| binary and unknown files | the newer file |

"Newer" means the later file mtime. Every merge reports what it merged,
which copy won and what it set aside.

### Memory

1. Two memory files are the same memory when they have the same filename or
   the same frontmatter `name`.
2. Each pair becomes one file by the Markdown rule above. When the filenames
   differ, the winning copy's filename stays.
3. The store's `MEMORY.md` keeps its lines in their order; a line can link
   several files. A link to a copy that lost in step 2 is changed to the
   winning file. A file the profile won takes the line from the profile's
   index. A line whose links all point to missing files is dropped; a
   second single-link line for one file is dropped; both are reported.
   Profile files that no store line links are appended with the profile's
   line, or a line built from the frontmatter. Store files that no line
   links stay without a line: on 2026-11-09 the zuu store had 214 such
   files of 362, and one line per file would grow the index past the part
   Claude Code loads.

### Facts the design rests on

Only documented behaviour of Claude Code, kernel facts and `agent`'s own
files. No fact comes from reading the code or the data files of Claude Code
or `claude-desktop`; those can change in any release.

- Documented (code.claude.com, "Explore the .claude directory"): with
  `CLAUDE_CONFIG_DIR` set, every `~/.claude` path is under that directory,
  and so is `.claude.json`, which otherwise is `~/.claude.json`.
- Documented: Claude Code reads project settings from
  `<project>/.claude/settings.json` and `settings.local.json` whatever
  `CLAUDE_CONFIG_DIR` is. `autoMemoryDirectory` sets the memory directory
  from any settings file. Session start reads the first 200 lines or 25 KB
  of `MEMORY.md`.
- Documented: a `SessionStart` hook's `systemMessage` is shown to the user.
- The first design's `claude-desktop` provisioner exported
  `CLAUDE_CONFIG_DIR=$AGENT_PROFILE_DIR/claude-code`, so every process of a
  session it started has that value in `/proc/<pid>/environ`.
- `/proc/<pid>/fd` lists the files a process has open.
- The per-sandbox state of 96a4d3b is `/tmp/cc-daemon-<uid>`, a tmpfs that
  klod mounts. It is not under `CLAUDE_CONFIG_DIR`.

### Design

`claude-desktop` sessions get the CLI baseline of requirement 2 by starting
Claude Code the way a terminal does:

1. The `claude-desktop` provisioner sets `CLAUDE_CONFIG_DIR` to
   `~/.claude` after migration. The `claude-desktop` launcher
   (`/usr/bin/claude-desktop`) sets an empty `CLAUDE_CONFIG_DIR` to
   `~/.claude-<profile>`, so leaving it unset does not give `~/.claude`.
   2026-11-10: a cerise session started that way could not find its
   earlier transcript ("Session not found on disk"). When the variable is
   already set (for example by `env.CLAUDE_CONFIG_DIR` in `.agentrc`), the
   provisioner keeps it, warns, and does not migrate.
2. Before it starts the command, the provisioner migrates the run's profile
   when `$AGENT_PROFILE_DIR/claude-code` is a directory.
   `lib/claude-config-merge` merges `<profile>/claude-code/.claude.json`
   into `~/.claude/.claude.json` (the file Claude Code reads with
   `CLAUDE_CONFIG_DIR=~/.claude`) and every other path into `~/.claude`
   (merge rules above), then replaces the directory with a link to
   `~/.claude`. The link
   keeps old absolute paths into the profile valid. A migrated profile is a
   link, and the step does nothing. Not merged: `plugins/` (installed plugin
   code; `~/.claude/plugins` has its own) and `.claude.json.*` (earlier
   copies).
3. Migration stops while any process of the user runs with
   `CLAUDE_CONFIG_DIR` set to the profile's `claude-code` directory (the
   `claude-desktop` of the first design). A file that any process has open
   is deferred, and the profile stays a directory until a later run. A
   merged file replaces its target only when the target's size and mtime
   are the ones the merge read; otherwise the merge reads it again. `flock`
   on `$AGENT_PROFILE_DIR/migration.lock` keeps two runs from migrating at
   once.
4. `$AGENT_PROFILE_DIR/migration-set-aside/<UTC timestamp>/` holds
   `profile/` (the profile's `claude-code` directory, renamed, unchanged)
   and `claude/<relative path>` (each file of `~/.claude` before a merge
   replaced it). The report goes to
   `$AGENT_PROFILE_DIR/migration-<UTC timestamp>.log`. JSONL merges keep
   every line of the target, so the old target copy is not set aside.
5. The merge is a Python 3 program (standard library only),
   `lib/claude-config-merge`. Each merged file is written to a temporary
   file next to its target and renamed over it.
6. Terminal `claude` reads and writes `~/.claude.json`; `claude-desktop`
   sessions read `~/.claude/.claude.json`. On every run, before the
   command, `lib/claude-json-seed` adds each key of `~/.claude.json` that
   `~/.claude/.claude.json` lacks, at every level of nested objects. A key
   `~/.claude/.claude.json` has keeps its value. So a directory used with
   terminal `claude` has its state in `claude-desktop` on the next run.
7. Without `.agentrc`, `agent` uses defaults for a directory where the
   user ran `claude` before (requirement 12): `command =
   claude-desktop --profile <profile>`, `provision = last-window
   claude-desktop`, `klod = yes` when `.agentsdeny` exists and `no`
   otherwise. `agent-sandbox` always ran klod, and every directory used
   with it has an `.agentrc`.
8. `hooks/check-config-dir` is a `SessionStart` hook that warns, through
   `systemMessage` and `additionalContext`, when a session runs with
   `CLAUDE_CONFIG_DIR` set to a directory other than `~/.claude`. It is
   registered in each project's
   `.claude/settings.local.json`, because `~/.claude/settings.json` does
   not load when the variable points elsewhere.

### Tests

`test/migrate-tests.sh`, on a temporary `HOME`:

- each merge rule, including a transcript present on both sides with
  different later entries, and two memory files paired by frontmatter `name`;
- a second run after migration changes nothing;
- requirement 8: for every sidebar record of a fixture profile, the
  transcript resolves after migration with every entry it had before;
- a process with `CLAUDE_CONFIG_DIR` set to the profile stops migration; a
  file a process has open is deferred, and a later run finishes;
- `.claude.json` goes to `~/.claude.json`; `plugins/` and `.claude.json.*`
  are not merged;
- the command runs with `CLAUDE_CONFIG_DIR` = `~/.claude`, and a stub with
  the launcher's rule keeps it; a set value stays and is reported;
- nothing is deleted: every file of the profile before migration is in
  `~/.claude` or in the set-aside directory after it.

Before the first real run: a run against copies of the `cerise` and
`thenard` profiles, `~/.claude`, `~/.claude.json` and the zuu memory store
(`scrap/migrate-rehearsal.sh`). 2026-11-10: both profiles migrated with
status 0; all 19 sidebar records (2 cerise, 17 thenard) resolve with every
line; the memory store unchanged.

## `.agentrc` format

One `key = value` per line. A line starting with `#` is a comment. Blank lines
are ignored. Keys outside the table below and keys set twice are errors.
When `.agentrc` does not exist, `agent` uses the defaults of design step 7
in "Continuity with `~/.claude`"; the "required" below applies only to an
existing `.agentrc`.

| Key | Value | Default |
|---|---|---|
| `command` | agent command line, split on whitespace | required |
| `ui` | program identifier, `[A-Za-z0-9_-]+`, exported as `AGENT_UI` | `claude-desktop` |
| `state` | state directory name, `[A-Za-z0-9_-]+`; `profile` in a file without sections | the current directory's name |
| `klod` | `yes` or `no` | `yes` |
| `docker` | `yes` or `no`. With `no`, no process started by the command reaches the Docker daemon: `agent` passes `--no-docker` to klod, which starts the sandbox without the group `docker`. Needs `klod = yes`. | `yes` |
| `git` | `read` or `write`. With `read`, no process started by the command changes the Git repository of the current directory (commits, index, branches, config); commands that read it work. `agent` passes `--git-read-only` to klod, which denies writing under the repository's Git directory. Needs `klod = yes`. | `write` |
| `federation` | path to a federation manifest; the primary project must be a member (see "Federation") | none |
| `provision` | provisioner names, split on whitespace, run in order | none |
| `<provisioner>.<key>` | setting passed to that provisioner as `--<key>=<value>` | none |
| `env.<NAME>` | exported to the provisioners and the command | none |

Values expand `~` and `$NAME` the way klod's `expand_entry` does, without
`eval`. An unset variable is an error. The command line has no quoting:
arguments containing spaces go after `agent` on its own command line, which
appends them to `command`. Provisioners run in the directory of `.agentrc`,
so relative paths in their settings resolve against it.

Example for thenard with `claude-desktop`:

```
command = claude-desktop --profile thenard
klod = yes
provision = aws last-window claude-desktop
aws.role_arn = arn:aws:iam::164629628951:role/zuu-agent-logs-role
aws.region = eu-central-1
aws.profile = agent-logs
aws.config_file = internment/aws/config
aws.credentials_file = internment/aws/credentials
```

`.agentsdeny` then lists `.agentrc` and `.agentsdeny`.

## Profiles in `.agentrc` (designed 2026-12-12)

Requirement (user, 2026-12-12): one `.agentrc` holds several named profiles.
A profile can extend another profile and override its settings. `agent
[<profile>]` selects a profile, and a general section names the default.
thenard and cerise get `[common]` (today's settings without the program)
and the derived profiles `[claude]` (claude-desktop) and `[open]`
(OpenCode; first opencode-desktop, now OpenChamber, see "OpenChamber").
Provisioners support both programs where relevant.

### Format

```
[agent]
default = claude

[common]
klod = yes
provision = sideshow aws github-mcp changelist-mcp last-window $ui

[claude : common]
ui = claude-desktop
command = claude-desktop --profile thenard
provision: artifact-reader:$ui
provision: claude-desktop:$ui

[open : common]
ui = openchamber
command = ~/projects/klod/lib/openchamber-open openchamber-desktop
provision: opencode-config:$ui
env.OPENCHAMBER_DATA_DIR = ~/.config/claude-agent/profiles/thenard/openchamber
env.OPENCODE_BINARY = /usr/bin/opencode
```

- `[<name>]` starts a profile; `[<name> : <parent>]` starts a profile that
  extends `<parent>`. A name matches `[A-Za-z0-9_-]+`. A parent must exist,
  and a cycle is an error.
- `[agent]` is the general section. Its only key is `default`, the profile
  that `agent` runs without an argument. `[agent]` is not a profile.
- A file without any section header is one profile, read as before
  (requirement 10 of "Continuity with `~/.claude`"). In a file with
  sections, a key line before the first header is an error.
- Inside one section the rules of the flat format hold: a key set twice is
  an error. A key that a profile sets replaces the value it inherits.
  `restrict-exec` lines form one value: a profile that has any replaces all
  inherited ones.
- `ui` identifies the program for agent and the provisioners. agent exports
  it as `AGENT_UI` without reading it. Default: `claude-desktop`, which is
  the program of every `.agentrc` written before profiles. `command` is
  still the command line, used as written (user, 2026-12-12: "Command used
  verbatim, UI identifier used verbatim").
- `state` replaces the key `profile`: the name of the state directory
  `$XDG_CONFIG_HOME/claude-agent/profiles/<state>`, default the current
  directory's name. All profiles of one `.agentrc` share it, so they share
  tokens. A file without sections still accepts `profile`. The exported
  names `AGENT_PROFILE` and `AGENT_PROFILE_DIR` do not change. agent
  exports the selected section's name as `AGENT_RC_PROFILE`.
- Command line: `agent [<profile>] [-- <args>...]` for a file with
  sections; `<args>` are appended to `command`. A file without sections
  takes `agent [<args>...]` as before. With no argument and no `default`,
  agent stops and lists the profiles.

### Editing `provision`

`provision = <names>` replaces the inherited list. Edits are lines
`provision: <spec>`, applied in file order on top of the inherited list.
A section's `provision = …` line comes before its edit lines.

- A word that starts with `$` is a slot: a named position in the list that
  never appears in the chain. `0` is a predefined anchor: the beginning of
  the list. Anchors are slots or `0`.
- `provision: x` appends item `x`, or moves it to the end.
- `provision: x:$s` inserts item `x` before slot `$s`, or moves it there.
- `provision: $s:x` inserts item `x` after slot `$s`, or moves it there.
- `provision: 0:x` inserts item `x` at the beginning, or moves it there.
- `provision: $s` appends a new slot. `provision: 0:$s` prepends a new
  slot. In `provision: $a:$b`, exactly one of `$a` and `$b` must already
  exist: it is the anchor, and the other one is inserted as a new slot.
- Slots do not move: placing a slot that exists is an error. To rearrange
  slots, a profile sets `provision = …` again (user, 2026-12-12).
- Errors: an anchor that does not exist; two items (`x:y`); an item after
  `0` written as `x:0`; a name twice in `provision = …`.

### OpenChamber

Facts (checked 2026-12-12; opencode 2.5.0, OpenChamber 2.10.0):

- OpenCode V2 is client and server: a server runs every shell command,
  file edit and MCP call. opencode-desktop uses the shared background
  service (`opencode serve --service`, outside any sandbox, without the
  run's environment) and documents no way to choose another server except
  pasting a pairing link. It also hands a second start over to a running
  instance, and documents no setting of its own for its data directory.
  The user ruled it out (2026-12-12).
- OpenChamber (AUR `openchamber-desktop-bin`, chat-style UI): "OpenChamber
  manages its own server on an allocated port"; `OPENCODE_BINARY` names the
  opencode it runs; `OPENCHAMBER_DATA_DIR` "Overrides the OpenChamber data
  directory"; "the thinking level has its own menu beside the model"
  (docs.openchamber.dev/environment, release notes 2.10.0). Its launcher
  `openchamber-desktop` execs the Electron app.
- `OPENCODE_CONFIG=<file>` adds a config file. The V1 docs document it;
  the V2 docs do not. `opencode debug config --standalone` lists the file.
  `OPENCODE_CONFIG_DIR` replaces the global directory and is not used.

Rejected on the way (user, 2026-12-12): a server per project with pairing
by paste (not acceptable per run); deep links found in the app bundle (no
reverse-engineered protocols); XDG_CONFIG_HOME for the app (reaches every
program the app starts); a Chromium app window and a WebKitGTK window
(no separate browsers, no writing clients); Zed (VS Code-style layout).
CodeNomad uses the shared service; AionUi and DeepChat document no
per-instance setting.

Design:

0. Project directory (user, 2026-12-12: a run from `~/projects/thenard`
   works in `~/projects/thenard`, known to OpenChamber, not through prose
   in a prompt). `lib/openchamber-open` is the command: it starts
   `openchamber-desktop`, finds this run's OpenChamber server, takes the
   latest session whose directory is `$PWD` or creates one there through
   OpenCode's `session.create` field `location`, and opens it with
   `openchamber://session/<id>`. OpenChamber then lists `$PWD` among its
   projects. The parts that OpenChamber does not document are in
   `notes/upstream-reports.md`. Real run 2026-12-12 against 2.10.0 in a
   scratch folder: the folder became the project and the session's
   directory.
1. `[open]` runs `openchamber-desktop` (through `lib/openchamber-open`) as
   the command, inside klod, with
   `env.OPENCHAMBER_DATA_DIR` set to a directory per project in the state
   directory and `env.OPENCODE_BINARY = /usr/bin/opencode`. The server that
   OpenChamber starts is its child, so it runs inside klod with the run's
   environment, and last-window stops it with the app.
2. The provisioner `opencode-config`, at the `$ui` slot after the
   provisioners that write fragments, writes the run config and exports
   `OPENCODE_CONFIG`. Before the command it runs `opencode debug config
   --standalone` and stops when the file is not among the config sources.
3. Per-run OpenCode config: agent exports `AGENT_OPENCODE_CONFIG_DIR`
   (`$XDG_RUNTIME_DIR/agent-opencode/<agent's PID>`) when `ui =
   openchamber`. A provisioner adds MCP servers by writing
   `<provisioner>.json` there (`lib/opencode-fragment`), an OpenCode config
   fragment; `opencode-config` merges them into `opencode.json` there.
4. The merged config lists under `instructions` the memory store's
   `MEMORY.md` (the project's `autoMemoryDirectory`, else
   `~/.claude/projects/<slug>/memory`) and the startup prompt items
   (`$AGENT_STARTUP_PROMPT_DIR/*.md`). Nothing tells Savant to write
   memories (user, 2026-12-12).
5. agent builds the per-project Claude Code config only for `ui =
   claude-desktop`.
6. Provisioners by `AGENT_UI`: `github-mcp`, `changelist-mcp` and
   `sideshow` write a fragment for `openchamber` and do what they do
   today for `claude-desktop`. `claude-desktop` and `artifact-reader` are
   listed only in `[claude]`. `aws`, `gh`, `phorge` and `last-window` do not
   depend on the program.

## Federation

A federation is a set of project directories whose `.agentsdeny` files all
apply to one sandbox. The federation is defined separately from every
member, and a project joins it through its `.agentrc`.

The federation manifest (`member = <project-dir>` lines, relative to the
manifest's directory, `#` comments allowed) is named by the selected profile's
`federation = <file>` (relative to `.agentrc`'s directory). `agent` resolves
the selected profile first, then the manifest. Values in `.agentrc`, the
manifest and each `.agentsdeny` expand a leading `~` and `$NAME`; symlinks are
resolved with `realpath` for the manifest, every member and every deny entry.
Starting `agent` in any member loads the whole federation:

- The primary project (the directory of `.agentrc`) must be listed in the
  manifest. If it is not, `agent` stops with an error and lists the members.
- Every listed member that exists, has an `.agentrc` that subscribes to this
  manifest, and has a readable `.agentsdeny` contributes its `.agentsdeny`
  entries. Each entry is resolved against that member's directory, and
  `agent-only:` entries keep their group. No member can remove another
  member's rule.
- A member entry that points to a nonexistent directory, a non-directory, a
  directory without `.agentrc`, an `.agentrc` with no profile that resolves
  `federation` to this manifest, or a directory without `.agentsdeny` produces
  a warning on stderr and is ignored. The run continues with the remaining
  members.
- A member subscribes when at least one profile in its `.agentrc`, after
  inheritance and expansion, resolves `federation` to the same manifest.
- Federation is not transitive: a member's `.agentrc` is read only to check
  its subscription, never for settings, provisioners or another federation.
- The manifest is denied inside the sandbox automatically. The control files
  (`.agentrc`, `.agentsdeny`) of active members are checked to be denied by
  the merged profile.
- `agent --federation <file>` overrides the configured manifest for one run;
  `agent --no-federation` ignores the configured federation. Both are checked
  as the resolved manifest above.

`agent` passes the active peer directories to `klod` as `--federation <dir>`
(a repeatable plumbing option). `klod` merges their `.agentsdeny` files with
the primary project's into the same `deny-list` and `agent-only` groups before
it writes the AppArmor profile.

## Chain

`agent` builds one command and replaces itself with it:

```
<provisioner 1> --key=value ... -- <provisioner 2> ... -- klod --run <dir> -- <command> [args]
```

Provisioners run outside the sandbox, in `.agentrc` order. klod is innermost,
so only the agent command runs under the AppArmor profile. `agent` uses the
klod next to it, not the one on PATH.

## Provisioner protocol

A provisioner is an executable `~/projects/klod/provisioners/<name>`
(`AGENT_PROVISIONERS_DIR` overrides the directory). It is called as
`<name> [--key=value ...] -- <command ...>`. It prepares the environment,
runs `<command>` as a child, waits for it, cleans up, and exits with the
command's status. It stops with an error on a setting it does not know.

### `aws`

Port of `thenard/bin/agent-sandbox` without the `ZUU_DIR` check and without
the fixed role. Settings: `role_arn` (required), `region` (required),
`profile` (default `agent`), `config_file` and `credentials_file` (the
developer's AWS files; default: the AWS CLI's own lookup). Renewal every
45 min, credentials in `$XDG_RUNTIME_DIR/agent-provision-aws/<pid>`, deleted
on exit, as in `agent-sandbox`.

### `phorge`

Gives the command access to a Phorge install's Conduit API. Settings: `url`
(required, the install's base URL) and `token` (required, one Conduit API
token; it is in `.agentrc` as `phorge.token`). The provisioner writes the
token to `$XDG_RUNTIME_DIR/agent-provision-phorge/<pid>/conduit-token`,
exports `PHORGE_URL` and `PHORGE_CONDUIT_TOKEN_FILE`, and deletes the
directory on exit. The command gets the token as that file only. `agent`
passes the token to the provisioner as an argument, so the provisioner's
own process has it in its argument list while the command runs.

### `gh`

Gives the command the GitHub CLI's token. No settings. The token is the
project's token file `gh.token` (see "Tokens"). The provisioner exports
`GH_TOKEN`; `gh` takes a token from the environment or from its own login
files only. It also exports `GH_CONFIG_DIR`, an empty directory of the run,
because `gh` stops when it cannot read its configuration directory. What
the command may do on GitHub is set by the token's permissions: a
fine-grained personal access token with read-only permissions gives
read-only access. The command holds the token.

A fine-grained token names one resource owner: the user's own account or an
organization the user belongs to. It does not reach a repository that
another person's account owns; for that, see `github-mcp`.

Before the command starts, the provisioner makes one request to
`<API>/rate_limit` (`AGENT_GITHUB_API_URL` overrides the API's base URL;
code in `lib/github-token-check`) and reads the response header
`GitHub-Authentication-Token-Expiration`. When GitHub refuses the token and
there is a terminal, the provisioner asks for a new token and checks again. GitHub
documents the header's name (changelog of 2021-07-26) and not its value's
format, so the provisioner parses the value with `date -d`.

| Outcome | stderr | Startup prompt item |
|---|---|---|
| expires in more than 7 days | "valid until" | none |
| expires within 7 days | "expires on" | yes |
| expiry time in the past | "expired on" | yes |
| HTTP 401 | "refuses the token" | yes |
| no expiry header | "no expiry date" | none |
| value that `date -d` cannot parse | "cannot read" | yes: the check does not work |
| curl fails, or another HTTP status | "not checked" | none |

The command runs in every case. The token goes to curl in a header file
that is deleted after the request.

### `github-mcp`

Gives the command read-only access to GitHub as the user, without giving it
the token. For repositories that a fine-grained token does not reach: a
classic token with the scope `repo` reads everything the user's account
reads, and it can also write, so the command must not hold it.

The provisioner starts GitHub's MCP server
(`github-mcp-server stdio --read-only --toolsets=<list>`) outside the
sandbox with the token in its environment, behind the bridge `supergateway`,
which serves it as streamable HTTP on a free port of `127.0.0.1` with an API
key made for the run. `--read-only` removes every tool that changes
something on GitHub. The command gets `AGENT_GITHUB_MCP_URL` and
`AGENT_GITHUB_MCP_KEY` and no token. The provisioner adds the session's MCP
server entry `agent-github` for the project when it does not exist
(`claude mcp add-json -s local`); the entry names the two variables, so it
is the same for every run:

```
{"type": "http", "url": "${AGENT_GITHUB_MCP_URL}",
 "headers": {"Authorization": "Bearer ${AGENT_GITHUB_MCP_KEY}"}}
```

When `github-mcp-server` or `supergateway` is not installed, the provisioner
installs it (`lib/agent-install`), asking on the terminal before each
installation: a pacman package of the program's name, then an AUR package
through `yay` or `paru` (`github-mcp-server-bin`, `github-mcp-server`), then
the project's release archive, checked against the release's checksum file,
into `$XDG_DATA_HOME/claude-agent/tools/<program>-<version>/`. The pacman
and AUR steps cover Arch Linux; on another distribution the release archive
is the only step. The settings `server` and `bridge` name a program that is
installed already and switch the installation off.

Settings: `server` (default `github-mcp-server`), `bridge` (default
`supergateway`), `toolsets` (default
`repos,issues,pull_requests,actions,dependabot`). The token is the
project's token file `github-mcp.token`. Token expiry as in `gh`. When the
server does not answer an MCP initialize request within 30 s, the command
still runs and the startup prompt item `github-mcp.server.md` says so.

The server's own HTTP mode takes the token from the client on every
request, which is why the bridge is needed. The server has no option that
limits it to one repository (pull request 3809 of its repository is open).
`awmg proxy --read-only` (github/gh-aw-mcpg) was ruled out: it forwards the
client's token and has no route for Dependabot alerts.

### `changelist-mcp`

Starts `lib/changelist-mcp-server` outside the sandbox. Its tool
`move_to_changelist` puts new files under version control (`git add`) and
moves the changes of the given files into a PhpStorm changelist, while the
sandbox keeps `.git` read-only. Its tool `unstage_files` runs `git reset`
(HEAD, or `git rm --cached` when there is no HEAD) on the named files, so a
staged file can leave the index and the changelist without PhpStorm's
interactive Rollback Changes dialog; the working tree is never changed.
Built 2026-11-25 for the agent project only.

Requirements (user, 2026-11-26, higher precedence than the earlier
agent-project-only design: "THIS MUST FUCKING WORK"):

- [x] "The project is opened in PhpStorm" is the only prerequisite for
      building a changelist in any project: the agent project or any other
      repository. Optional `projectPath` on `move_to_changelist`;
      `test/changelist-mcp-server-tests.py` passes (5); real run below.
- [x] The server adds a new file only when PhpStorm has the project open
      and the file is inside that project's Git work tree, not ignored and
      not tracked; it never stages a modification. Tests: a project that
      PhpStorm does not have open is refused before `git add`.
- [x] No window in which the changeset exists and an added file is still
      under Unversioned Files (user, 2026-11-26: on the console-v4 run the
      changeset held 5 changes while `FilesTree.test.jsx` was unversioned,
      because the move followed `git add` before PhpStorm re-read the
      index). Fix: after `git add`, invoke `ChangesView.Refresh`, poll
      `get_changelists` until each added file is a change (timeout fails
      the request, nothing moved), move, read the changeset back and fail
      on a missing file. Tests pass (8). Real run 2026-11-26 12:45:22,
      klod: 4 new files added, waited for, moved and read back without
      error: PhpStorm listed each added file as a change before the move.
- [ ] Every project directory `agent` runs in has `changelist-mcp` in its
      `.agentrc`; the missing-URL error gives full instructions.
- [x] Real run: the console-v4 changelist with its new test file, built
      from a cerise session (2026-11-26, `projectPath`
      `/home/rulatir/projects/console-v4`; 6 files, new file added, active).

## Tokens

Acceptance criteria (user, 2026-11-23):

- [x] A token's file has a conventional location; `.agentrc` names no file
      and holds no token.
- [x] The location is per project.
- [x] The provisioner asks for the token when the file is not found; the
      user creates no file and sets no mode by hand.
- [x] `test/run-tests.sh` passes with the `--deny` and `ptrace` cases (they
      need sudo). Passed 2026-11-23 15:20 (75 and 112).
- [x] Real run, 2026-11-23, cerise: the session has the tools of
      `agent-github`, reads Dependabot alerts and commits of a repository
      that another person's account owns, has no GitHub token in its
      environment, and cannot open the token directory.

Design:

1. `agent` exports `AGENT_SECRETS_DIR`, `$AGENT_PROFILE_DIR/secrets` (mode
   700), and `AGENT_LIB_DIR`. A provisioner's token is the file
   `<provisioner>.token` there.
2. `lib/agent-secret` reads the file. When it does not exist, it asks on
   the terminal without echo and writes the file with mode 600. Without a
   terminal the provisioner stops and names the file.
3. With `klod = yes`, `agent` passes `--deny $AGENT_SECRETS_DIR` to klod.
4. No token is in an argument list: every process on the machine can read
   `/proc/<pid>/cmdline`.
5. klod's profile grants ptrace access only towards processes of the same
   sandbox, so a sandboxed process cannot read `/proc/<pid>/environ` of a
   provisioner or of a process the provisioner started.
6. `phorge.token` is still a setting and an argument.

These rules block the known ways to read a token from inside the sandbox.
The sandbox runs as the same user on the same desktop session as the
provisioners; a way that nobody has listed stays open.

## Startup prompt

A platform feature of `agent`: any provisioner can add items, and the
session gets them as one text. With no item there is no startup prompt.

Acceptance criteria (user, 2026-11-23):

- [x] Any provisioner can add items to the startup prompt.
- [x] All items arrive as one prompt.
- [x] When no provisioner adds an item, there is no startup prompt.
- [x] The hook or the AI agent can remove a resolved item.
- [x] Run `agent`, leave the item unresolved, close, run `agent` again: the
      prompt is shown again.
- [x] Run directories do not accrue.
- [ ] Seen in a real `claude-desktop` session: the AI agent acts on the item
      in its first reply, and the user sees the `systemMessage` line.

Design:

1. `agent` exports `AGENT_STARTUP_PROMPT_DIR`, an empty directory for the
   run: `$XDG_RUNTIME_DIR/agent-startup-prompt/<agent's PID>`. It also
   exports `AGENT_PROVISION`, the provisioner names in `.agentrc` order.
   Without `XDG_RUNTIME_DIR` there is no directory.
2. A provisioner adds an item by writing `<provisioner>.md` or
   `<provisioner>.<name>.md` into the directory. The file is Markdown
   addressed to the AI agent.
3. `hooks/startup-prompt` is a `SessionStart` hook. It joins the files, in
   the order of `AGENT_PROVISION`, into one `additionalContext` text; each
   item is followed by its file's path. `systemMessage` shows the user the
   count and the provisioners. With no file it prints nothing. It is
   registered in a project's `.claude/settings.local.json`, like
   `hooks/check-config-dir`.
4. Deleting an item's file removes the item. The directory is writable from
   inside the klod sandbox.
5. `agent` replaces itself with the chain, so it runs no code at exit. At
   each start it deletes the directories named after a PID that no longer
   runs. A new run starts with an empty directory, and each provisioner
   writes its item again when its condition still holds.
6. `claude-desktop` starts no turn by itself: the AI agent gets the text at
   session start and acts on it in its first reply.

## Profiles

`agent` creates `$XDG_CONFIG_HOME/claude-agent/profiles/<profile>` and exports
`AGENT_PROFILE` and `AGENT_PROFILE_DIR` to the provisioners and the command.
XDG has no convention for profiles; Chromium-style apps keep mixed config
and state under `$XDG_CONFIG_HOME/<app>/`, and this follows that.

### `claude-desktop`

Runs the command without setting `CLAUDE_CONFIG_DIR`, and migrates the
first design's `$AGENT_PROFILE_DIR/claude-code`. See "Continuity with
`~/.claude`" → "Design". The first design set `CLAUDE_CONFIG_DIR` to
`$AGENT_PROFILE_DIR/claude-code`.

#### Session on start (user, 2026-11-26)

A session started through `agent` in a project ran in another folder
(`~/projects/pkg/phorge`, the folder of the last session claude-desktop had
started), so its memory directory and memory recall were wrong.

- [ ] `agent` in a project directory resumes the last session of that
      project directory in claude-desktop.
- [ ] When that project directory has no session, claude-desktop starts a
      new session in that project directory.
- [ ] This holds for every project directory `agent` runs in.
- [ ] No solution that inspects command arguments (standing rule, see
      "sideshow").
- [ ] No dependence on claude-desktop internals; a documented interface,
      or a check on every run that stops with a message.

### `last-window`

Watchdog for GUI agents on KDE Plasma 6. It runs the command and loads a
KWin script over D-Bus. The script calls `org.klod.Agent.Windows` on the
provisioner's D-Bus name with the pids of all normal and dialog windows that
are not hidden, each time a window appears, disappears or changes its hidden
state. After the command's process tree has shown a window and then shows
none for `grace` seconds (default 3), the provisioner sends SIGTERM to the
processes that owned the windows, and SIGKILL to every process of the tree
still alive after `term_timeout` seconds (default 10). SIGTERM to the whole
tree at once (first version, 2026-10-29) killed Chromium's network process
before it wrote the cookie store, and the login was lost; SIGTERM to the
Electron main process lets the app quit in order.
It is a child subreaper (prctl(2) `PR_SET_CHILD_SUBREAPER`), so a process
that detaches from the command's tree stays its descendant and is killed
with the tree. When the command exits by itself, the processes it left get
SIGTERM, and SIGKILL after `term_timeout`. Found 2026-12-12: OpenChamber's
server detaches (own session, parent `systemd --user` without a subreaper)
and outlived the run together with its `opencode serve` and MCP servers.
It stops before starting the command when the KWin script does not load,
and kills the tree when no report comes in the first 10 seconds. The app's
own close behaviour is unchanged: with the tray on, closing the window hides
it, and the watchdog then kills it.

## klod change

`klod --run [project-dir] -- <command ...>` does what `klod` does and runs
`<command>` in place of `bash`. `[project-dir]` defaults to the current
directory. Plain `klod` runs `bash` as before.

`klod --deny <path>` denies `<path>` like an entry of `.agentsdeny`; the
option may be repeated. `agent` passes the project's token directory.

klod's profile has `ptrace peer=<this profile>` and
`ptrace (readby, tracedby) peer=unconfined` in place of the unlimited
`ptrace` rule. A process inside reads `/proc/<pid>/environ` and
`/proc/<pid>/mem` only of processes of the same sandbox; a process outside
that runs without a profile reads and traces the processes inside. The
argument list `/proc/<pid>/cmdline` of every process is readable inside:
the kernel asks for no ptrace access there.

## Decisions

- `.agentrc` is parsed as data, not sourced. Reason: `agent` runs from any
  directory, and klod's deny list format is also parsed as data.
- `.agentsdeny` must list itself as well as `.agentrc`. Reason: a sandbox that
  can edit `.agentsdeny` can remove `.agentrc` from it, and edit `.agentrc` on
  the next run.
- `agent` checks the two entries in the output of `klod --print-profile`, so
  it applies klod's own parsing. A path with characters that klod escapes in
  the profile does not match, and `agent` stops.
- Superseded 2026-11-10 by design step 1: the `claude-desktop`
  provisioner sets `CLAUDE_CONFIG_DIR` to `~/.claude`.
  `agent` does not set `CLAUDE_CONFIG_DIR`. Recorded 2026-10-29: the
  `claude-desktop` launcher sets it to `~/.claude-<profile>` for a named
  profile when it is unset. That is launcher behaviour of one release, not
  something `agent` relies on. If it still holds, `hooks/check-config-dir`
  warns at session start, and the open question is how to start
  `claude-desktop` sessions with the terminal's config.
- `agent` copies klod's `expand_entry` in place of sharing it, so klod does
  not change beyond `--run`.
- `agent-sandbox` stays in thenard unchanged. Callers move to `agent`, then
  it is removed.
- `agent`, klod and the provisioners live in the klod repo. Reason: klod is
  the only part `agent` cannot run without.
- The `aws` provisioner runs the `aws` found on PATH. Outside the zuu shell
  that is `~/.local/bin/aws` (2021); an `aws.cli` setting is added if that
  version fails.

## `claude-desktop` notes

- Run `agent` in the foreground and quit `claude-desktop` before closing the
  shell.
  The launcher detaches with `setsid` only when started as a background job,
  and the provisioners clean up when the launcher exits.
- A second start of a `claude-desktop` profile that is already running hands over to
  the running instance and exits, so its provisioners clean up at once. The
  running instance keeps its own chain. Unverified.

## `sideshow` (reconsidered 2026-11-14, built 2026-11-15)

Provisioner `provisioners/sideshow`. Settings in `.agentrc`:

| Key | Value | Default |
|---|---|---|
| `sideshow.data_dir` | directory of the server's database; relative to the directory of `.agentrc` | `./data/sideshow` |
| `sideshow.image` | Docker image with Node 22.18 or newer and `npx` | `node:22-slim` |
| `sideshow.plain_port` | plain mode only: the port of the plugin's URL option | `8228` |

Two modes (user, 2026-11-15): "Singletonization is tied to the zuu shell
mode. Plain mode is not to use the container, just system node."

**Plain mode** (`ZUU_SHELL_CONFIGURED` not set): no container, no launcher,
no lock; `data_dir` and `image` are not used. The provisioner starts
`npx -y sideshow serve --port <plain_port> --host 127.0.0.1` with the
system's node and stops it when the command exits (a watcher stops it when
the provisioner is killed). The port is the plugin's own URL option's,
because without the launcher the plugin's processes use that option. When
a server already answers there, the provisioner starts none. The database
is where sideshow keeps it (`~/.sideshow`). Real run 2026-11-15 with the
system's Node 26.13.1: HTTP 200, no container, no process left.

**Zuu shell mode** (`ZUU_SHELL_CONFIGURED` set), the rest of this section:

Every run starts its own sideshow server in a Docker container
(`docker run -d --name agent-sideshow-<profile>-<pid> --user <uid>:<gid>
-p 127.0.0.1:<free port>:8228 -v <data_dir>:/sideshow-home/.sideshow
--entrypoint npx <image> -y sideshow serve --port 8228 --host 0.0.0.0`, with
`HOME=/sideshow-home`), waits until it answers HTTP 200, runs the command
with `SIDESHOW_URL` and `AGENT_SIDESHOW_URL` set to it, and removes the
container when the command exits. A watcher process removes the container
when the provisioner is killed. The database outlives the run in `data_dir`.

One run per `.agentrc`: the provisioner takes a `flock` lock on
`$XDG_RUNTIME_DIR/agent-provision-sideshow/lock-<hash of the .agentrc
path>` and stops with an error when another run holds it. The command
inherits the lock's file descriptor, so the lock lasts as long as the
command.

The provisioner reads `ZUU_SHELL_CONFIGURED` and nothing else about the
shell. In zuu shell mode it installs the launcher file described under
"Mechanism" into `$(npm config get prefix)/bin/sideshow`, mode 755, stops
when a foreign file of that name is there, and removes the launcher when
the last run that uses it exits; the watcher removes it too when the
provisioner is killed. Per-run files are in
`$XDG_RUNTIME_DIR/agent-provision-sideshow/<pid>/`. Tests: `[sideshow]` in
`test/agent-tests.sh`, with stand-ins for `npm`, `docker` and `npx`.

History: a `sideshow` provisioner existed and was removed on 2026-11-13 on
the user's instruction; the session that did it was deleted, so its design
is not recorded. On 2026-11-14 the user reconsidered: the plugin
(`sideshow@sideshow`, marketplace `modem-dev/sideshow`) worked; its fault is
that it starts everything through a bare `npx`, which in a session started
from the zuu shell is `node-legacy` (Node 14.21.2, npx 7.24.2).

Commands the plugin starts (plugin 0.1.0):
- MCP server, `plugin.json`: `npx -y sideshow mcp`.
- Monitor, `monitors.json`: `npx -y sideshow watch`, as a shell command.
- The skill tells the model to run `npx sideshow serve` when no server runs.

Acceptance criteria (user):
- [ ] A wrapper makes the plugin's `npx` calls run with `node-modern`'s
      `node` and `npx`. (2026-11-14)
- [ ] The wrapper affects only sideshow, nothing else. (2026-11-15) A bare
      `node`, `npm`, or an `npx` call for any other package behaves as it
      does without the wrapper.

- [ ] No solution that inspects command arguments. (2026-11-15: "I reject
      all solutions that sniff arguments.")
- [ ] No fork of the plugin. (2026-11-15) The plugin's files keep the bare
      `npx`.
- [ ] Based on PATH and subshells: `nave use node-modern` switches a
      subshell; no hand-made PATH edits per tool. (2026-11-15)

Mechanism found 2026-11-15 (probe in the session scratchpad, npx 7.24.2 on
Node 14.21.2): `npx -y <name> args` runs an executable called `<name>` from
npm's global bin directory before it asks the registry. An executable that
is only on PATH is not used (registry error). The legacy global bin is
`$ZUU_DIR/internment/npm/node-legacy/global/bin` (`npm config get prefix`
plus `/bin`); it holds `yarn` and `yarnpkg`. So a file `sideshow` there with
the body `exec nave use node-modern npx -y sideshow "$@"` receives every
`npx … sideshow …` call made under `node-legacy` and runs the real package
under `node-modern`, whose own prefix
(`…/nave/store/installed/node-modern`) has no such file. The user accepted
this mechanism 2026-11-15 ("Acceptable."). Tested the same day with the
real package and a probe prefix (`npm_config_prefix`), `npx -y sideshow
--version` under `node-legacy`: without the file, `SyntaxError: Unexpected
token '??='` (Node 14); with it, stdout `sideshow 0.14.0` and nothing else
on stdout (npm's notices and one "Unknown env config" warning go to
stderr). Not tested: the MCP server and the monitor started by Claude Code.
Open: who installs that file (the directory is inside the
clone's `internment/`, which the zuu shell manages).

- [x] The provisioner detects the zuu shell: this strategy in a zuu shell,
      plain `npx` otherwise. (2026-11-15) Tests: "outside a zuu shell it
      writes nothing", "in a zuu shell it installs the launcher".

- [x] Standing policy, restated 2026-11-15: closing the last
      `claude-desktop` window kills everything `agent` started. The
      provisioner stops its server when the command exits; a watcher
      process stops it when the provisioner is killed; the launcher is
      removed when the last run that uses it exits. Tests: "after the
      command exits the server is gone", "a killed provisioner leaves no
      server", "when the last run exits, its server and the launcher are
      gone". Real container, 2026-11-15 (cerise
      `scrap/sideshow-watcher-real.sh`): after SIGKILL of the provisioner
      the container was gone within 2 s, and a new run for the same
      directory started.
- [x] Different `agent` invocations start different servers on different
      ports. (2026-11-15) Each run asks the kernel for a free port on
      127.0.0.1 and exports `SIDESHOW_URL` and `AGENT_SIDESHOW_URL`; the
      launcher sets `SIDESHOW_URL` from `AGENT_SIDESHOW_URL`, because the
      plugin passes its own URL option to its processes. Test: "two runs at
      once have two servers on different ports". Real run 2026-11-15 in the
      cerise zuu shell: server on a per-run port, HTTP 200, bound to
      127.0.0.1 only, `npx -y sideshow --version` under node-legacy answers
      `sideshow 0.14.0`, no process and no launcher left afterwards.
- [x] Persistent database per `agent` project, that is per `.agentrc`; its
      location can be set in `.agentrc`, default `./data/sideshow`; it is
      mounted into the container. (2026-11-15) Tests: "the default data
      directory ./data/sideshow is created next to .agentrc", "data_dir and
      image settings are used". Real run with a local image
      (`public.ecr.aws/lambda/nodejs:22`): a post published in run 1 was
      served in run 2 (HTTP 200); the database files belong to the calling
      user; the real `~/.sideshow` did not change.
- [x] The sideshow provisioner refuses a second `agent` launch on the same
      `.agentrc`. (2026-11-15) Tests: "a second run for the same .agentrc
      stops with an error and runs nothing", "after the first run exits, a
      new run for that .agentrc starts". Real run: second run exit 1.
- [x] RESOLVED by the container and `data_dir` (was BLOCKING), found
      2026-11-15: the sideshow server keeps its data in
      `~/.sideshow/sideshow.db` (SQLite, with `-shm` and `-wal` files; the
      directory exists since 2026-08-26, and the real run touched it). Every
      server, whatever its port, opens that one database, so two runs share
      posts and sessions. The path is a dot directory under `$HOME`, and
      neither `sideshow --help`, the README nor the repo's AGENTS.md names a
      flag or variable that moves it (`SIDESHOW_STORE=json` selects another
      store, location not stated). User's decision.
- [x] Singletonization is tied to the zuu shell mode; plain mode uses no
      container, just the system's node. (2026-11-15) Tests: "plain mode
      starts the server with the system's npx on plain_port: no container,
      launcher or data directory", "plain mode has no lock; a second run
      uses the server that already answers".

In a session, 2026-11-15 (cerise, `provision = aws sideshow last-window
claude-desktop`, `sideshow.data_dir = ./var/sideshow`): the container was
up, `SIDESHOW_URL` set, the launcher present, the database in
`var/sideshow`. The plugin's MCP server, started by Claude Code as
`npx -y sideshow mcp`, ran through the launcher under Node 22.23.3, and
`publish_post` published a post that the server serves (HTTP 200).
- Claude Code first refused to dial the server: "Skipping connection
  (recent failure cached; retries automatically in 15 min…)", left from
  starts made before the provisioner was in `.agentrc`. A reconnect from the
  session's MCP servers list cleared it.
- No `sideshow watch` process ran: the plugin's comment monitor did not
  start. Cause not established. Checked: the monitor's command, run by hand
  in the session (`npx -y sideshow watch`), runs without an error;
  `claude plugin validate` (Claude Code 2.1.318) passes the plugin and does
  not flag the monitor, although the plugin reference says a monitor command
  cannot reference `${user_config.*}` and this one does; the session's
  Claude Code process runs with `--input-format stream-json --output-format
  stream-json`, and the plugin reference says monitors do not start with the
  `-p` flag. Comments still reach the session through the MCP tools'
  `userFeedback` and `wait_for_feedback`.

Container feasibility, probed 2026-11-15 (cerise
`scrap/sideshow-home-files.sh`, `scrap/sideshow-container-probe.sh`):
- Only the server writes under the home directory (`.sideshow/sideshow.db`
  and its `-shm`, `-wal`). `sideshow publish`, `sideshow mcp` and
  `sideshow watch` wrote nothing under their home or working directory.
- The server ran in a container (`public.ecr.aws/lambda/nodejs:22`, Node
  22.23.5, chosen only because it was already local; entrypoint `npx -y
  sideshow serve --port 8228 --host 0.0.0.0`, `HOME` and the npm cache under
  `/tmp` in the container, port published as `127.0.0.1:<free port>:8228`).
  It answered after 7 s. A host client under `node-modern` published a post
  to it. The database was inside the container; the real `~/.sideshow` did
  not change. After `docker rm -f` no container and no listener were left.
- Decided by the user 2026-11-15: posts outlive a run (`data_dir`).

- Decided by the user 2026-11-15: the stock Node image (`node:22-slim`).
- Decided by the user 2026-11-15: plain mode as described above.
- Which UX standards did the first provisioner fail?

## Per-project Claude Code config (built 2026-11-25; first real run pending)

Built: `lib/claude-config-build` (prepare, record), wired into `agent`;
`provisioners/claude-desktop` and `hooks/check-config-dir` accept
`AGENT_CLAUDE_CONFIG=built`. Tested on scratch inputs and in
`test/agent-tests.sh`; the criteria below are checked after the first real
`agent` run.

Requirement (user, 2026-11-25): the agent rig is per project, nothing of it
goes into the project's source tree, and the user decides in one place what
is shared between projects (memory at least) and what is per project (MCP
entries, among others). Today the `claude-desktop` provisioner gives every
profile `CLAUDE_CONFIG_DIR=~/.claude`, so all projects share one
`.claude.json` and every `claude mcp add` entry of every project lands in
it.

### Acceptance criteria

- [ ] A run's Claude Code config directory is built from scratch at every
      `agent` start from two inputs: the shared input and the project's
      overrides.
- [ ] What is shared between projects is decided by the user with
      symbolic links in the inputs, as memory is shared today; the build
      copies a link as a link, so its target stays shared.
- [ ] A provisioner can add to the built config (for example an MCP entry),
      and its additions reach only that project's run.
- [ ] After the run, a tree diff of the built config against the config as
      built carries the run's changes back into the project's overrides
      only, also when the changed value came from the shared input.
      Writing back to the shared input is out of scope until a need
      arises (user, 2026-11-25).
- [ ] Provisioner additions are not carried back.
- [ ] Nothing per project is written into the project's source tree.
- [ ] The design rests only on documented Claude Code behaviour.

### Facts the design rests on

- Documented ([.claude directory](https://code.claude.com/docs/en/claude-directory)):
  with `CLAUDE_CONFIG_DIR` set, every `~/.claude` path is under that
  directory, and so is `.claude.json`.
- Documented ([authentication](https://code.claude.com/docs/en/authentication)):
  on Linux the login is `.credentials.json` in that directory.
- Documented ([MCP](https://code.claude.com/docs/en/mcp)): `claude mcp
  add-json` writes to local scope unless given `--scope project` or
  `--scope user`; user scope is `.claude.json`.
- Documented ([settings](https://code.claude.com/docs/en/settings)):
  `.claude.json` holds MCP server configurations and per-project state such
  as trust decisions.

### Design

1. Inputs: the shared input (the current `~/.claude` and its
   `.claude.json`) and the project's overrides
   (`$AGENT_PROFILE_DIR/overrides/`, a tree with the same layout).
2. Sharing: a symbolic link in an input is copied as a link (memory today:
   `projects/<project, e.g. -home-rulatir-projects-thenard>/memory` links
   to the zuu memory store). A write through a link reaches its target
   directly and is not part of the carry-back.
3. Build: `agent` would rebuild `$AGENT_PROFILE_DIR/claude-code` from the
   shared input with the project's overrides applied; JSON files merged
   key path by key path, the override winning.
4. Provisioners would get the built directory as `CLAUDE_CONFIG_DIR` and
   add to it with documented commands (`claude mcp add-json --scope
   user`). `agent` would record the tree as it stands after the
   provisioners ran in `$AGENT_PROFILE_DIR/claude-code.as-built`.
5. After the command exits, `agent` would diff `claude-code` against
   `claude-code.as-built`: the directory tree (added, removed, changed
   paths) and, inside structured config files, a structured diff by key
   path, not a line diff (user, 2026-11-25); other files whole. It writes
   each difference into the project's overrides. Both directories are
   outside the source tree and survive a reboot, so a run that did not
   reach its carry-back is carried back at the next start, before the
   rebuild.
6. Migration (user, 2026-11-25): automatic, on the first `agent` run of a
   project that has no overrides directory yet.
