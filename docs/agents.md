# Agents (MCP)

Claude Code, Cursor, Codex and other agents can see and run your local stack through Warren's MCP server. Reads are always allowed; anything that changes something follows the policy you set, and risky actions show an approval in the Warren app first. Specs: [`020`](../specs/020-mcp-read-tools.md), [`021`](../specs/021-mcp-write-tools-and-approvals.md), [`022`](../specs/022-mcp-client-setup.md).

## Set up an agent app

Open Warren's main window, then **Agents**. Under **Agent apps**, click **Set up** next to Claude Code, Claude Desktop, Cursor, VS Code or Codex CLI, then restart that app (or start a new session). Warren adds one entry, named `warren`, that runs:

```sh
~/Warren/bin/warren mcp
```

That path is a link Warren keeps pointing at the `warren` command inside the app, so the entry keeps working after updates. For any other MCP client, copy the command from the **MCP server** card and add it as a stdio server.

Where each setting lives: Claude Code and Codex are set up through their own commands (`claude mcp add --scope user`, `codex mcp add`); Claude Desktop, Cursor and VS Code through their JSON files, where Warren changes only its own entry and keeps a copy of the original as `<file>.warren-backup`. A file Warren cannot read as plain JSON (VS Code's `mcp.json` with comments, for example) is never touched; add the entry by hand.

The server runs only while an agent is connected. Nothing of it runs in between.

## What agents can do

| Group | Tools | Default |
|---|---|---|
| Inspect what is running | `list_sites`, `get_site`, `site_logs`, `site_plan`, `list_services`, `service_connection`, `service_logs`, `list_runtimes`, `list_templates`, `share_status`, `setup_status`, `mail_status`, `mail_list`, `mail_show`, `mail_links`, `mail_html_check`, `mail_spam` | Always on |
| Start and stop | `start_site`, `stop_site`, `restart_site`, `start_service`, `stop_service`, `stop_share`, `mail_stop_share` | Auto |
| Create and set up | `setup_site`, `create_site`, `install_service` | Ask first |
| Download a runtime | `install_runtime` | Ask first |
| Share a site on the internet | `share_site`, `mail_share` | Ask first (cannot be Auto) |
| Send caught mail or open it to mail clients | `mail_release`, `mail_pop3` | Ask first (cannot be Auto) |
| Run code | `run_snippet` | Ask first (cannot be Auto) |

Change a group on the Agents page (**Auto**, **Ask first**, **Off**). Whatever the policy, a command that comes from a project (a start command, an install script) asks until you trust the project, exactly as in the app.

## Approvals

When an agent calls a tool that asks first, a small panel appears over your other windows: which agent asks, what will happen, and the exact commands or code. Click **Allow** or **Deny**; the agent's call waits for your answer, up to two minutes. **Always allow** also switches that group to Auto. The panel never takes keyboard focus, and Allow is enabled a second after it appears, so a key pressed elsewhere cannot approve anything. If Warren is not running, the agent's call opens it.

The Agents page lists what agents did (**Activity**); reads are not listed. The log is `~/Warren/logs/agents.jsonl`.

## From the command line

```sh
warren mcp tools                    # each tool and its current policy
warren mcp policy runtime auto      # change a group: inspect, lifecycle, create, runtime, share, code
warren mcp clients                  # agent apps on this Mac and whether they are set up
warren mcp setup cursor             # or claude-code, claude-desktop, vscode, codex
warren mcp remove cursor
warren mcp activity -n 50
```

With `WARREN_HOME` set, setup passes it on to the agent app, so the server uses the same folder as the app.
