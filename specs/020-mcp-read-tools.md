# 020 · MCP server: read tools

Status: Implemented · Phase 5 · Depends on: 004, 010, 011, 015, 016, 023

## Goal

An agent (Claude Code, Cursor, Codex, any MCP client) can see the user's local stack through Warren: the sites with their address, framework and state, their logs and setup plans, the services and how to connect to them, the installed runtimes, the starters Warren can create, what is shared, and whether setup is done. It reads the same state the app shows, through the same core code.

## Non-goals

- Changing anything (021) and setting up clients (022).
- An HTTP or always-running server. See Behavior: the server is a process the client starts.
- MCP resources and prompts. Tools are what every client supports; resources can come later if a client needs them.
- Storage tools (033) and database tools (042).

## App surface

The **Agents** page shows the server's command (`~/Warren/bin/warren mcp`) with a copy button and whether the link exists, and an **Activity** card (writes only, see 021). The page is live data now; the demo data shows only with `WARREN_DEMO=1`. Agent parity is the point of this spec: every page that shows state has a read tool.

## Prior art

Surveyed 2026-12-01.

| Option | Verdict |
|---|---|
| **Official MCP Swift SDK** (`modelcontextprotocol/swift-sdk`, MIT, maintained by the MCP project) | **Used, 0.12.1, pinned exactly.** It does JSON-RPC, the lifecycle (initialize, capabilities, protocol version negotiation) and the stdio transport. Its `MCP` library needs `swift-log` and, on Apple platforms, `eventsource`; swift-nio is resolved (the package lists it) but not linked into Warren. 0.9.0 was tried first and does not compile with Swift 6.4's stricter region checks (`NetworkTransport.swift`); 0.12.1 does. |
| Writing JSON-RPC by hand | Not done: the protocol has a version negotiation and capability rules the SDK already keeps current. |
| A local HTTP server (Streamable HTTP) inside the app | Not used. It would need the app running, a port, and a way to stop other local programs calling it. stdio is what every client supports first, and the process exists only while a client uses it. |

## Behavior

- **Process.** `warren mcp` serves MCP over standard input and output until the client closes it. Clients start it through `~/Warren/bin/warren`, a symlink the app points at the `warren` CLI it ships in `Warren.app/Contents/Helpers/` (022). It reads Warren's folder the usual way (`WARREN_HOME`, else `~/Warren`).
- **Protecting the protocol.** At start the server keeps the original input and output for the protocol and points file descriptors 0 and 1 at `/dev/null` and standard error. Anything Warren runs (git, mise, a site's scripts) inherits those, so a child process can never read a request or write into the protocol.
- **Tools** (all annotated `readOnlyHint: true`, `idempotentHint: true`), each answering JSON text:
  - `list_sites` — id, address, domains, folder, framework, state (`stopped`, `starting`, `running`, `crashed` with the exit code), port, share link.
  - `get_site {site}` — the above plus the resolved `.warren.toml` settings, the start line, the package manager, detection notes, and the processes beside the server (queue, scheduler, Vite) with their state.
  - `site_logs {site, process?, lines?}` — the last lines (default 60, at most 500) of the server's log or one process's.
  - `site_plan {site}` — the 011 setup plan for a site, or for an absolute folder path that is not a site yet (a registered folder given by path is found by path).
  - `list_services`, `service_connection {service}`, `service_logs {service, lines?}` — as `warren service list`, `connection --json` and `logs`. The connection includes the service's local password or key, as the CLI does: the agent needs it to write a `.env`, and every service listens on 127.0.0.1 only.
  - `list_runtimes`, `list_templates` (templates and blank kinds), `share_status`, `setup_status`.
- **Errors** are tool results with `isError: true` and a sentence the agent can act on ("No site 'x'. list_sites shows the registered sites."), never protocol errors. An empty list is a sentence saying how to get one ("No services are installed. install_service adds one.").
- **The client's name** from `initialize` (`clientInfo.name`) is kept for approvals and the activity log (021).
- **Footprint.** Nothing runs while no agent is connected. A connected server is one idle process (about 10 MB resident) reading standard input. The app grows by the CLI binary (about 11 MB, release build).

## Acceptance criteria

- [x] 1. The SDK's own client, connected over two pipes as a client is over stdio, initializes, lists all 23 tools with read-only hints on the reads, and calls `list_sites` (`MCPServerTests.aClientListsToolsAndCallsAReadToolOverStdio`).
- [x] 2. Every read tool answers without asking and without writing to the activity log (`MCPServerTests.readToolsAnswerWithoutAsking`).
- [x] 3. Unknown sites, services, tools and missing arguments are error results with a next step (`MCPServerTests.unknownSitesAndToolsAreErrorsTheAgentCanAct_on`).
- [x] 4. The built `warren mcp` answers `initialize` and `tools/call setup_status` over real standard input and output (by hand, 2026-12-01, a temporary `WARREN_HOME`).
- [ ] 5. Used from a real agent app (Claude Code, Cursor). **Not verified in this PR**: no client was pointed at this build.

## Test plan

- **Unit:** `MCPServerTests` (end to end over pipes with the SDK client), `AgentPolicyTests.everyToolHasAGroupAndAUniqueName`.
- **Manual:** `printf` an `initialize` and a `tools/call` into `warren mcp`; set up Claude Code (022) and ask it to list the sites.

## Rollout

New dependency (swift-sdk 0.12.1 and what it needs). New CLI command `warren mcp`. The app bundle gains `Contents/Helpers/warren`. Nothing migrates.

## Open questions

None. Decided: stdio only, tools only, the SDK pinned exactly (it has broken its API between minor versions; 0.9 to 0.12 changed `Tool.Content`).
