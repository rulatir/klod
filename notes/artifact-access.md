# Reading artifacts shared with the user

Goal: a session reads any claude.ai artifact the user can open in the
default browser, including artifacts other accounts share with the user.

## Requirements

- [x] Unilateral: works without help from the artifact's owner (no
      component on the owner's account). Met 2026-12-08 by
      `artifact-reader` + `lib/atspi-text`.
- [ ] Reads every artifact the user's default browser opens. Shown for
      one Claude Docs artifact (the test artifact below, 2026-12-08); other
      artifact types not tried.
- [ ] No login action, except once, or when a very long-lived token
      expires. No mail-based login.
- [ ] The one-time procedure is the normal login flow and nothing else
      (no cookie import, no copying of tokens, no extra steps).
- [x] Documented interfaces only (hard rule, no exceptions).
- [ ] Claude in Chrome is not the route: the user opens it only under
      controlled conditions.

## Level 1 with the side panel hidden (user, 2026-12-08)

Requirement: the browser pane is on screen only when a read or a login
needs it; the user does not give up screen space for it otherwise.

Tested 2026-12-08:
- `navigate` loads the page with the panel hidden, and `get_page_text`
  works there, which is enough to see a "Sign in to view this page".
- With the panel hidden, the page is not in the accessibility tree:
  `atspi-text --list` shows no artifact document.
- `show_pane "preview"`, then `atspi-text` at once: the first attempt reads
  the full text (identical to the earlier read, 10,425 bytes).
- `close_pane "preview"` removes only the browser tab; the empty side panel
  stays on screen. `close_pane "all"` hides the panel (`panes_hidden: true`)
  and keeps the tab, so the next `show_pane "preview"` brings it back.

The procedure is the startup prompt item of `artifact-reader`.

## Level 2 requirements (user, 2026-12-08)

- [ ] Does not depend on claude-desktop's browser pane.
- [ ] Reads artifacts in a separate browser of its own that runs headless,
      with a login that persists across runs.
- [ ] When the login is lost, the browser falls back to a visible window
      ("headful") where the user logs in.
- [ ] Once the login succeeds, the visible window closes on its own and
      reading goes on headless.
- [ ] The Level 1 requirements above still hold (unilateral, documented
      interfaces only, login only once or after a long-lived session
      expires, the one-time procedure is the normal login flow, no Claude in
      Chrome).

### Probe 2026-12-08: headless Chromium is challenged

`scrap/headless-probe.sh`: Chromium 158, `--headless=new`, fresh profile,
artifact link. claude.ai answered with a Cloudflare bot challenge (title
"Cierpliwości...", markers `cf-chl`, `challenge-platform`, `turnstile`),
not its sign-in page. Getting past a bot challenge, by solving it,
disguising the headless browser, or reusing a clearance cookie earned in a
visible window, is not something this tool will do. The headless part of
Level 2 is blocked by that; the user decides the way on.

### Probe 2026-12-08: a visible Chromium is not challenged

`scrap/headful-probe.py`: Chromium 158 in a normal (visible) window, fresh
profile, driven over the DevTools Protocol (`--remote-debugging-port=0`).
claude.ai answered with its sign-in page ("Sign in – Claude"), no
challenge.

### Level 2 design: our own visible browser, kept out of the way

- One Chromium with a persistent profile in
  `$XDG_DATA_HOME/klod/artifact-browser` (login cookies survive restarts),
  started on demand by `lib/artifact-text` and kept running between calls.
  Nothing about what the browser shows to sites is changed: no headless
  mode, no changed user agent or flags.
- Window handling through KWin scripting (as `last-window` does): while
  logged in, the window is minimized and kept off the taskbar, pager and
  window switcher. When a page needs a login (or a challenge), the window
  is restored on the current desktop and activated; once the artifact
  loads, it is minimized and hidden again.
- `lib/artifact-text <link>` opens the link in a tab, waits for the
  artifact, reads the text of the artifact's frame over the DevTools
  Protocol (frames from other origins are separate targets there), prints
  it and closes the tab.

### Test 2026-12-08: Cloudflare stops the artifact browser

First run of `lib/artifact-text` (fresh profile): the artifact page asked
for a login. In the visible window the user clicked "Sign in"; Cloudflare's
checkbox never passed ("grinds for a while and re-shows the checkbox"),
while the tool kept a DevTools session on that tab. The user closed the
window. The tool was changed so that the login tab is never attached
(`login()`: browser-level `Target.createTarget`, watched only through
`Target.getTargets`). Second run: Cloudflare now challenged the artifact
page itself in the tool's attached tab (`/api/challenge_redirect`, title
"Cierpliwości...", Turnstile frame), where the first probe had loaded it
unchallenged. Reading would need a clearance a person earned in the window
to let the attached tab through, which this tool does not do. Level 2 is
stopped here. The user chose to stay on Level 1 with the side panel hidden
(section above) and had `lib/artifact-text` and its profile
`$XDG_DATA_HOME/klod/artifact-browser` deleted, 2026-12-08; the Level 2
sections describe a tool that no longer exists.

## Design: reading artifact text through AT-SPI (2026-12-08)

The artifact page draws its text inside a frame from another origin
(`*.frame.claudeusercontent.com`). The browser pane's text tools, its
network log and the page's own scripts do not reach that frame. AT-SPI
does: Chromium publishes the text of every frame in its accessibility tree.

Documented basis:
- Chromium waits for assistive technology before it enables its
  accessibility APIs; `--force-renderer-accessibility` overrides that
  (chromium.org, "Accessibility", "How Chrome detects the presence of
  Assistive Technology").
- On the Linux desktop an assistive tool announces itself by setting the
  `IsEnabled` property of `org.a11y.Status` (object `/org/a11y/bus` of
  `org.a11y.Bus`) on the session bus.
- The `claude-desktop` launcher passes arguments it does not handle on to
  Electron.

Probe 2026-12-08 (`scrap/a11y-probe.sh`): the switch alone did not put
`claude` on the accessibility bus; with `IsEnabled` = true it appeared
within 2 s.

Parts:
- Provisioner `artifact-reader -- <command> [args...]`, named for what the
  user gets; desktop accessibility is an internal step. It adds a startup
  prompt item that tells the session how to read an artifact. It sets
  `IsEnabled` to true,
  runs `<command> [args...] --force-renderer-accessibility`, and on exit
  restores the value found before the first of the overlapping `agent`
  runs that use it. Runs register in `$XDG_RUNTIME_DIR/klod-a11y/` under a
  lock. `IsEnabled` changes no visual setting; `ScreenReaderEnabled` stays
  untouched.
- Reader `lib/atspi-text --title <text>`: prints the text of the web
  documents of the `claude` application whose name contains `<text>`.

## Routes tried, 2026-12-07

Test artifact: `https://claude.ai/artifact/AD8evK4uqgRBGHeDCLM7m3`
(frame UUID `4a93e3d6-4b20-42db-a6f2-cba461c9c782`), a Claude Docs page
owned by another individual account.

| Route | Result |
|---|---|
| `read_artifact` / `get_artifact`, link ID, full link, frame UUID | not found |
| `read_shared_artifact`, page and `files` modes | not found |
| Claude Code CLI 2.1.337, `Artifact` tool, user approved | refused |
| `list_artifacts` with `by_name` (new after the restart) | empty list |
| `read_artifact`, full link, after the restart | not found |
| Anonymous fetch of the frame URL | JavaScript page; renders a sign-in redirect |
| Built-in browser pane, not signed in | "Sign in to view this page" |
| Built-in browser pane, signed in earlier | sign-in lost on every `claude-desktop` restart (user rechecked, 2026-12-07) |

`claude-desktop` is `claude-desktop-extra` 18.35363.2-1, a third-party
repackage of the official Linux build
(https://github.com/patrickjaja/claude-desktop-extra). Its multi-profile
patch provides the `--profile` option that `agent` uses. Its issue tracker
had no report of this defect on 2026-12-07 (248 issues).

A plain `claude-desktop` launch, without `agent`, loses the pane's login on
restart too (user, 2026-12-07). The launcher `/usr/bin/claude-desktop`
documents one cause of lost sign-ins: no keyring on the session bus (its
line 1662). `claude-desktop --diagnose` shows Secret Service (gnome-keyring)
and kwalletd both answer, with the verdict "no flag added; KDE already
gets a keyring backend". That verdict is the launcher's prediction, not a
measurement. `_pw_store_detect()` reads `XDG_CURRENT_DESKTOP`, assumes
from a comment with no cited source that Chromium maps KDE to kwallet, and
checks that kwalletd answers a `wallets` call. It does not check which
backend the app's Chromium picked, nor whether encryption worked. So the
keyring cause is not ruled out.

App log `~/.config/Claude/logs/main.log`, 2026-12-07, default profile:
- Runs with `CLAUDE_PASSWORD_STORE=kwallet` (launcher passes
  `--password-store=kwallet`; 21:50:36, 21:50:50, 21:52:56) log
  `[safeStorage] isEncryptionAvailable=false on linux at startup
  (backend=kwallet) — session will not persist; app secrets fall back to
  plaintext`, then `[oauth-v2] safeStorage not available, tokens will not
  persist`. The on-screen notice is `[safeStorage] insecure-storage notice
  dispatch: accepted by main view` (21:51:49); its text is not logged.
- Runs without the variable (21:34, 21:36) log no such warning, load the
  app's token cache and stay logged in ("claude.ai account active and
  logged in"). So the app's own login survives a restart without the
  variable; the pane's claude.ai login does not. Output:
`scrap/claude-desktop-diagnose.out`.

Issue filed on `claude-desktop-extra` by the user, 2026-12-07:
https://github.com/patrickjaja/claude-desktop-extra/issues/368 (draft:
`scrap/claude-desktop-extra-issue.md`). The maintainer replied the same day
and plans to look into it on 2026-12-08.

The app's `built-in-browser` skill describes the pane's sign-ins as
persistent. On this machine they do not persist. Nothing in `agent` or
klod touches the app's data directory `~/.config/Claude-<profile>`, which
is a plain directory on disk. Checked 2026-12-07:
- klod's bubblewrap binds `/` unchanged (`--dev-bind / /`); its one
  tmpfs is `/tmp/cc-daemon-<uid>`.
- klod's AppArmor profile denies only project secret files, `~/.aws`,
  `/run/docker.sock`, the profile's `secrets` and writes to `.git`; it
  allows D-Bus, so the desktop keyring is reachable.
- `agent` starts `claude-desktop --profile <profile>` with a fixed name
  and sets no `HOME` or `XDG_*` variable for it. `.agentrc` sets no
  environment variables, only provisioner parameters (user, 2026-12-07). Finding the cause would take reading the
app's internals, which is not allowed.
