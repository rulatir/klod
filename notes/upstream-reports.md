# Upstream reports

Interfaces that work, or that people use, without being documented, and
documentation gaps that block a requirement of `agent`. Each entry is to be
reported to its project: ask to document the interface, or to provide a
supported one. Started 2026-12-12 (user: "every last one of them should be
reported").

Status per entry: `to report`, `reported <link>`, `resolved <version>`.

## OpenCode

### `OPENCODE_CONFIG` in V2 (to report)

- Works: `OPENCODE_CONFIG=<file>` adds a config file to a V2 server.
  Probe 2026-12-12, opencode 2.5.0: `opencode debug config --standalone`
  lists the file as a config source; MCP entries and `instructions` from it
  reach the server (`opencode debug config --server <url>`).
- Docs: the V1 config page documents it; the V2 config page
  (opencode.ai/docs/config) does not. OpenChamber's environment page lists
  it among the variables it passes through.
- Ask: document `OPENCODE_CONFIG` (and `OPENCODE_CONFIG_CONTENT`, which also
  works) in the V2 docs.
- Used by: `provisioners/opencode-config`, which checks on every run that
  the server lists the file.

### Pairing link for a private server (to report; gap)

- Works: `opencode api --server <url> POST /api/pair` with
  `OPENCODE_PASSWORD` returns a one-time code for that private server;
  `<url>/auth/connect/<code>` signs a client in.
- Docs: the Web page documents `opencode pair` only. `opencode pair --url
  <url>` makes its code on the shared background service, and a private
  server refuses that link with 401. No documented way pairs a client with
  a server started by `opencode serve`.
- Ask: document pairing for `opencode serve`, or make `opencode pair` take
  `--server <url>`.
- Used by: nothing now (the opencode-desktop attempt was dropped).

### opencode-desktop cannot be pointed at a server (to report; gap)

- Docs: the desktop app connects to the shared background service; the
  only documented way to use another server is pasting a pairing link into
  its server address field or scanning the QR code. No command-line
  option, variable or deep link selects a server, and no app-specific
  setting gives a second instance its own data directory.
- Ask: a documented option or deep link that opens the app on a given
  server URL, and an app-specific data directory option.

## OpenChamber

### Registering a project without the UI (to report)

- Used by people: issue openchamber/openchamber#3473 describes a terminal
  helper: append the directory to `projects` with `PUT
  /api/config/settings`, create a session with `POST /api/session` and the
  header `x-opencode-directory: <dir>`, open `openchamber://session/<id>`.
  A maintainer closed it as fixed in v2.0.2. PR #3508 (closed) describes
  the same flow. The `openchamber://project/<path>` deep link was removed
  in v1.16.2 ("fix(desktop): disable project deep links"), recorded as a
  product/security decision.
- Probe 2026-12-12, OpenChamber 2.10.0 desktop: `PUT /api/config/settings`
  with `{"projects": [..., {"path": <dir>}]}` answers 200 and leaves
  `projects` unchanged. `POST /api/session` with `x-opencode-directory`
  creates the session in `$HOME`, not in `<dir>`. Opening
  `openchamber://session/<id>` (argument to a second `openchamber-desktop`)
  makes the session's directory a project and `lastDirectory`.
- Probe 2026-12-12, second run: creating the session through OpenCode's
  documented `session.create` body field `location` (`{"location":
  {"directory": <dir>}}`, sent to the OpenChamber server's `/api/session`)
  puts the session in `<dir>`; opening `openchamber://session/<id>` then
  sets OpenChamber's `lastDirectory` to `<dir>`. `<dir>` did not appear in
  `projects`.
- Works, undocumented: the OpenChamber server passes OpenCode's API
  (`/api/session`, `/api/info`) through to its managed OpenCode server,
  without credentials from loopback. The managed OpenCode server's own port
  requires auth, and its password is not exposed.
- The `x-opencode-directory` header from #3473 has no effect on 2.10.0.
- Docs: projects are added only in the UI (docs.openchamber.dev/projects).
  Session deep links appear only in the Electron README.
- Ask: a documented way to open a project from outside: a CLI command, a
  deep link, or a documented API call.

### Address of the desktop app's server (to report)

- Works: the desktop app's OpenChamber Server listens on 127.0.0.1 (port
  57123 in both probes) and answers without credentials from loopback;
  `GET /api/system/info` returns `{"runtime":"desktop","pid":...,
  "port":...}`.
- Docs: no variable sets the port; the environment page documents
  `OPENCHAMBER_HOST` and `OPENCHAMBER_UI_PASSWORD` only. The Electron
  README mentions `openchamber status --json`; the desktop package ships no
  `openchamber` CLI.
- Ask: document the port (or a variable for it) and how a local client
  finds the running desktop server.

### Separate desktop instances (to report)

- Works (per README, not probed): `OPENCHAMBER_DESKTOP_USER_DATA_DIR` moves
  the Electron profile, which holds the single-instance lock. The Electron
  README calls it a "Test hook used by `profile:startup`". Issue #6717:
  `OPENCHAMBER_DATA_DIR` moves every OpenChamber-owned path, but not the
  Electron profile.
- Observed 2026-12-12: with a new empty `OPENCHAMBER_DATA_DIR`, the server's
  settings came back with `lastDirectory` and a project from another data
  directory's run; the shared Electron profile (`~/.config/OpenChamber`)
  is the likely carrier.
- Ask: a documented, supported option for a separate desktop instance
  (Electron profile and data directory together).

## SAME

### Project directory on the command line (to report)

- Docs: the README shows it only in a development command: `cargo run -p
  same-app -- /path/to/your/project` ("optionally pass a project directory
  to open immediately"). The release binary's argument is not documented.
- Not tested yet (SAME is deferred).
- Ask: document the argument for the release binary, and whether a second
  start opens its own instance.
