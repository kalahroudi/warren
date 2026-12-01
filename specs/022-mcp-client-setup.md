# 022 · MCP client auto-setup

Status: Implemented, pending a run against each real client · Phase 5 · Depends on: 020

## Goal

One click on the Agents page adds Warren to the agent apps on this Mac (Claude Code, Claude Desktop, Cursor, VS Code, Codex CLI), with a command path that keeps working after Warren updates, and without disturbing anything else in their settings.

## Non-goals

- Clients Warren does not know. The page shows the command to copy for them.
- Project-scoped entries (`.mcp.json`, `.cursor/mcp.json` in a repo). Warren is per user.
- Starting or restarting the client.

## App surface

**Agents → MCP server → Agent apps:** each client with its settings location and a state: *not installed*, **Set up**, a **Set up** menu with **Update** and **Remove from …** when it is set up, or *settings unreadable* (with a tooltip to add it by hand). After a change, a line says to restart the client. CLI: `warren mcp clients`, `warren mcp setup <client>`, `warren mcp remove <client>`.

## Prior art

| Option | Verdict |
|---|---|
| The clients' own commands: `claude mcp add --scope user`, `codex mcp add` | **Used** when present: they own their file formats (Claude Code's `~/.claude.json` holds much more than servers; Codex's is TOML). |
| `code --add-mcp` (VS Code) | Not used: it needs the `code` shell command, which is often not installed; the user `mcp.json` is documented. |
| Editing JSON files directly (Claude Desktop, Cursor, VS Code) | **Used**, with `JSONSerialization`: only the servers object changes, other keys are kept, a first-time backup is written, and a file that is not plain JSON is never rewritten. |
| Tools that install MCP servers into many clients (for example `install-mcp`, `add-mcp`) | Not used: they need Node at setup time, and their client lists and paths change with their releases; five known locations are less to depend on. |

## Behavior

- **Command.** Every client gets `~/Warren/bin/warren` with the argument `mcp`. The app links that path to its bundled CLI at every launch (and the CLI's `mcp setup` links it to itself when no app has), so app moves and updates need no client change. With a non-default `WARREN_HOME`, the entry also sets `WARREN_HOME`.
- **Per client** (`AgentClients`):

  | Client | Installed when | Set up through | Set up when |
  |---|---|---|---|
  | Claude Code | `claude` found | `claude mcp add --scope user warren -- <cmd> mcp` (after a `remove`, so it updates) | `~/.claude.json` `mcpServers.warren` |
  | Claude Desktop | `/Applications/Claude.app` or its support folder | `~/Library/Application Support/Claude/claude_desktop_config.json`, `mcpServers` | that entry |
  | Cursor | `/Applications/Cursor.app` or `~/.cursor` | `~/.cursor/mcp.json`, `mcpServers` | that entry |
  | VS Code | `/Applications/Visual Studio Code.app` or its user folder | `~/Library/Application Support/Code/User/mcp.json`, `servers`, with `"type": "stdio"` | that entry |
  | Codex CLI | `codex` found | `codex mcp add warren -- <cmd> mcp` | `[mcp_servers.warren]` in `~/.codex/config.toml` |

  `claude` and `codex` are looked for on `PATH` and in `~/.local/bin`, `~/.claude/local`, `~/.npm-global/bin`, `~/.bun/bin`, `/opt/homebrew/bin`, `/usr/local/bin` (an app started from the Dock has a short `PATH`).
- **Removing** takes out only the `warren` entry.
- **Status** reads files only (no client command runs), off the main thread.

## Acceptance criteria

- [x] 1. Cursor: set up edits only `mcpServers.warren`, keeps other keys, writes a backup, and remove takes it out (`AgentClientTests.cursorIsSetUpByEditingOnlyItsServersAndKeepingABackup`).
- [x] 2. VS Code uses `servers` and `type: stdio`; a custom `WARREN_HOME` is passed on (`vsCodeUsesItsOwnKeyAndACustomFolderIsPassedOn`).
- [x] 3. A file with comments is reported unreadable and never rewritten (`aFileWithCommentsIsNeverOverwritten`).
- [x] 4. Claude Code is set up through its own command with these arguments, and read as set up from `~/.claude.json` (`claudeCodeIsSetUpThroughItsOwnCommand`, a stand-in `claude`); Codex is read as set up from its TOML (`codexIsSetUpWhenItsConfigHasTheServerTable`).
- [x] 5. The command link points at the bundled CLI and survives being made twice (`theCommandLinkPointsAtTheBundledBinary`); the debug app made `~/Warren/bin/warren` at launch (by hand, isolated `WARREN_HOME`); `scripts/build-app.sh` puts the CLI in `Contents/Helpers/warren`.
- [ ] 6. **Not verified:** setting up the real Claude Code, Claude Desktop, Cursor, VS Code and Codex on this Mac and seeing each load the server (that would change the user's own settings). `warren mcp clients` read their states correctly on this Mac.

## Test plan

- **Unit:** `AgentClientTests` with a temporary home and applications folder.
- **Manual:** for each installed client: Set up, restart it, ask it to list Warren's sites, Remove; check the backup file.

## Rollout

The app creates `~/Warren/bin/warren` (a symlink) at launch. Client files change only when the user clicks Set up or Remove. Nothing migrates.

## Open questions

None. Decided: user scope only; JSON edits keep a one-time backup; a file that is not plain JSON is left alone.
