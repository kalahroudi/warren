# 021 · MCP write tools and approvals

Status: Implemented, pending the in-app click-through · Phase 5 · Depends on: 012, 015, 016, 020, 023, 026, 047

## Goal

An agent can do what the user does in the app (start and stop sites and services, run a site's setup, create a project, install a service or a runtime, share a site, run a snippet) while the user stays in charge: each group of tools is **Auto**, **Ask first** or **Off**, a request that asks shows a panel in Warren with the exact commands or code, and the agent's call waits for the answer. Project code still needs the per-command consent from 012, whatever the policy.

## Non-goals

- Domain sharing through a Cloudflare account (needs the account connected in the app; `share_site` makes quick links only).
- Removing sites, services or data. Destructive removal stays in the app and CLI.
- Answering approvals from the agent's own UI (MCP elicitation). See Open questions.

## App surface

- **Approval panel:** a floating panel ("An agent asks") with the agent's name, a one-line title ("Start shop"), what happens, the exact commands or snippet, **Trust this project** when project commands are involved, a countdown, and **Deny**, **Allow**, **Always allow** (when the group may be Auto). It does not take keyboard focus and Allow is enabled after one second, so a key or click meant for another app never approves anything. More waiting requests are answered oldest first.
- **Agents page:** "What agents may do" with one picker per group, a "Waiting for you" card with Allow and Deny while requests wait, and **Activity**: each write call with time, agent, tool and target, and the outcome (`done`, `approved · done`, `denied`, `no answer`, `off`, `failed`).
- **CLI:** `warren mcp tools`, `warren mcp policy <group> auto|ask|off`, `warren mcp activity`.

## Prior art

| Option | Verdict |
|---|---|
| The 012 approval and trust records (`PlanApproval`, the site's trusted commands) | **Used.** A request that involves project commands carries them, and Trust writes the same record the app's sheet writes. |
| MCP elicitation (the server asks the client to ask the user) | Not used for approvals: the answer would come through the agent's own client, and Warren could not tell a person's answer from one the client gave by itself. |
| A local socket or XPC service between server and app | Not used: needs a listener in the app. A folder watched with a file-system event source costs nothing while idle and survives either side restarting. |
| `UNUserNotificationCenter` actionable notifications | Not used: they need a signed bundle with notification permission and can be missed in Focus modes. Considered for later as an extra cue. |

## Behavior

- **Groups and policies** (`AgentTool.all`, `AgentPolicies` in `config/agents.json`):

  | Group | Tools | Choices | Default |
  |---|---|---|---|
  | inspect | the 020 reads | Auto | Auto |
  | lifecycle | `start_site`, `stop_site`, `restart_site`, `start_service`, `stop_service`, `stop_share` | Auto, Ask, Off | Auto |
  | create | `setup_site`, `create_site`, `install_service` | Auto, Ask, Off | Ask |
  | runtime | `install_runtime` | Auto, Ask, Off | Ask |
  | share | `share_site` | Ask, Off | Ask |
  | code | `run_snippet` | Ask, Off | Ask |

  A value the group does not allow (hand-edited to `auto` for share) reads as the default. Policies are read on every call, so a change applies to connected agents at once.
- **Gate.** Off refuses with a sentence naming the page and group. Ask, and share and code always, sends an approval request and waits. Auto runs, except that **core code still asks for project commands**: `start_site` on an untrusted start command, `setup_site` and `create_site` steps that run project or template code, and a snippet inside a site. When the call was already approved, that approval covers the commands it showed.
- **Approval queue** (`AgentApprovals`): the server writes `run/agents/approvals/<id>.json` (client, tool, title, detail, commands, canTrust, created, expires, its pid) and polls every 250 ms for `<id>.answer.json` (`approved`, `trust`) until it expires after 120 s. Both files are removed when the call ends, also on cancel. The app watches the folder with a `DispatchSource` (no polling), shows the panel when a new request appears, and drops requests that expired or whose server process is gone. If the app is not running, the server runs `open -g -b dev.warren.app`; if that fails the call ends at once.
- **Results the agent can act on:** "The user declined …. Nothing was done." / "Nobody answered … within 2 minutes … Ask the user to look at Warren, then try again." / "… needs the user's approval in the Warren app, which could not be opened."
- **Writes** (tool → core): `start_site`/`restart_site` → `SiteProcesses.start` (launchd jobs, so sites outlive the server); `stop_site`; `start_service`/`stop_service` → `ServiceManager`; `setup_site` → `PlanRunner` with values filled as the app offers them (the site's address, generated secrets; others left empty) and a report of each step and the last 30 output lines; `create_site {name, template|blank}` → `ProjectCreator` in the default folder, then the template's plan and the setup plan; `install_service {kind, line?}` (the approval names the version, size and source); `install_runtime {runtime, version?}`; `share_site` → a Cloudflare quick link; `stop_share`; `run_snippet {code, language?, site?, timeout?}` → `ScratchRunner`, returning 047's JSON result. The approval shows the snippet (first 80 lines).
- **Activity log** (`AgentActivityLog`, `logs/agents.jsonl`): one line per write call with time, client, tool, the main argument (never a snippet's code), outcome and whether it was approved; trimmed to 500 lines when it passes 256 KB. Reads are not logged.
- **Footprint.** Idle: one file-system event source in the app. While a request waits: one 250 ms poll in the server.

## Acceptance criteria

- [x] 1. Auto runs without asking and logs `done` with the client's name (`ApprovalGateTests.autoGroupsRunWithoutAsking`).
- [x] 2. Ask waits for the user; a denial changes nothing and is logged `denied` (`askGroupsWaitForTheUserAndADenialChangesNothing`), an approval runs and is logged as approved (`approvedCallsRunAndAreLoggedAsApproved`).
- [x] 3. Off refuses without asking (`offGroupsAreRefusedWithAReason`).
- [x] 4. Share and code always ask, even when the file says Auto (`sharingAndSnippetsAlwaysAskEvenIfTheFileSaysAuto`, `AgentPolicyTests.aGroupCannotBeSetToAPolicyItDoesNotAllow`).
- [x] 5. Starting an untrusted site shows its command and offers Trust; a snippet's approval shows its code and the log never holds it (`startingAnUntrustedSiteShowsItsCommandAndCanTrustIt`, `aSnippetApprovalShowsTheCode`).
- [x] 6. Time-out and no-app results tell the agent what to do (`noAnswerAndNoAppTellTheAgentWhatToDo`).
- [x] 7. The queue: the app sees a request, its answer reaches the server, both files go; denial; time-out; no app withdraws at once; expired requests and those of a dead server are dropped (`AgentApprovalTests`).
- [x] 8. The activity log returns newest first and trims (`AgentActivityLogTests`).
- [x] 9. In the running app (debug build, isolated `WARREN_HOME`, 2026-12-01): a real `warren mcp` process called `start_site` with lifecycle on Ask; the request appeared in the approvals folder and the panel's **Always allow** approved it, switched lifecycle to Auto, and the site started; with Ask again, a denial came back to the agent as "The user declined "Start shop" in Warren. Nothing was done." and the site stayed stopped. That run found a hazard, fixed here: the panel activated the app and made Allow the Return-key default, so a Return typed in another app could approve. It now never takes focus, Allow has no shortcut and is enabled after one second.
- [ ] 10. **Not verified:** the panel after that fix was not seen on screen (the approvals were answered through the folder), nor the Agents page's pickers and Waiting card. A real `create_site`, `install_runtime`, `install_service`, `share_site` and `run_snippet` through MCP were not run (they reuse the CLI's code paths, which their own specs verified).

## Test plan

- **Unit:** `ApprovalGateTests` (a fake approver), `AgentApprovalTests`, `AgentPolicyTests`, `AgentActivityLogTests`.
- **Manual:** set lifecycle to Ask; from an agent, start a site; check the panel (no focus taken, Allow disabled for a second, countdown), Allow, Deny, Always allow, Trust; quit Warren and call a write tool (it opens Warren); let a request time out.

## Rollout

New files under Warren's folder: `config/agents.json` (only once a policy changes), `run/agents/approvals/` (empty when nothing waits), `logs/agents.jsonl`. Nothing migrates.

## Open questions

None. Decided: approvals in the app only, not through elicitation; 120 s time-out; lifecycle defaults to Auto because project commands still ask until trusted.
