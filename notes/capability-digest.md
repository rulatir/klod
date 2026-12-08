# Capability digest and re-injection after compaction

Problem (user, 2026-12-07): with MCP tool search on, the context holds
only the names of deferred tools. A tool's description reaches the context
only after the session loads the tool by name, so the session finds a
capability only when it already suspects the capability exists. Case:
`mcp__claude-artifacts__read_shared_artifact` was listed by name for the
whole session and never read.

## Acceptance criteria

- [x] The design rests only on documented behaviour (hard rule, no
      exceptions): the MCP server stores of `.claude.json` named in the
      Claude Code MCP docs, the MCP `tools/list` request, and the hook
      input and output fields of the Claude Code hooks docs. Transcripts
      are never read: their format is not documented.
- [x] Tool search stays on. Full schemas still load on demand.
- [x] At session start the context holds a one-line purpose for every tool
      of the `http` and `sse` servers in `.claude.json` (`agent-github`,
      `agent-changelist`, phpstorm), from their own `tools/list`.
      Built: `~/.claude/hooks/capability_digest.py`, registered as three
      `SessionStart` parts in `~/.claude/settings.json`. A dry run on
      2026-12-07 gave 116 tools in 2 parts. Shown at a real session start on
      2026-12-08 (source resume): 116 tools of 3 servers in 2 parts. At a
      later resume the same day phpstorm was not answering; the digest
      listed the 28 tools of the other 2 servers and named the failure.
- [ ] Everything a hook injects at session start is injected again after
      compaction. `sandbox_check.sh`, `memory_recall.py` and
      `capability_digest.py` run on every `SessionStart` source. Open until
      a real compaction shows it.
- [x] Every triggered recall injected before a compaction is injected again
      after it: `memory_recall.py` moves the main conversation's record to
      `pending` on `SessionStart` `compact` and injects it (hubs in full);
      what does not fit goes out on the next events. Tests in
      `test_memory_recall.py`.

## Not covered

No documented interface gives a hook the tools of these servers, so the
digest does not list them:

- servers the host app adds: `claude-artifacts`, `ccd_*`, the browser
  pane, `computer-use`, `mcp-registry`, the docs connector;
- plugin servers, such as sideshow (stdio, `node`);
- stdio servers in `.claude.json`.

`mcp__claude-artifacts__read_shared_artifact`, the case in the problem
statement, is a host-app tool and stays outside the digest.
