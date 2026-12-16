# Agent guide

Warren is a native macOS menu bar app for running local web projects. This file is for AI agents working in this repo. Humans: see [`README.md`](README.md) and [`CONTRIBUTING.md`](CONTRIBUTING.md).

## Orientation

- **Stack:** Swift 6, SwiftUI + AppKit, Swift Package Manager, macOS 14+. Updates via Sparkle (spec 003).
- **Layout:** `Sources/WarrenApp` (menu bar app), `Sources/WarrenCore` (library), `Sources/WarrenDaemon` (`warrend` helper), `Sources/WarrenCLI` (`warren`), `Tests/`, `scripts/`, `specs/`, `design/`.
- **Design:** `design/mockup/*.dc.html` are the approved UI mockups. `node design/render.mjs` re-renders the README screenshots (needs Google Chrome).
- **Status:** pre-release scaffold. Most features exist only as specs.

## Workflow rules

1. **One spec is one PR.** Find the spec in `specs/`. If behavior is not covered, write or amend a spec in the same PR and say so. Read `specs/000-process.md`.
2. **Reuse before build.** Do not write what already exists and is stable. Check `docs/prior-art.md`, survey current options, and record the choice in the spec's Prior art section before writing code.
3. **Branch and PR. Never commit to the default branch directly.** Do not merge until a human approves.
4. **Run `just check` before pushing.** It runs SwiftFormat (lint mode), SwiftLint (strict), the SPDX header check, the fixture-provider check, `swift build` and `swift test`.
5. **Sign off every commit:** `git commit -s`. CI rejects unsigned commits.
6. **SPDX header** on every `.swift` and `.sh` file: `// SPDX-License-Identifier: Apache-2.0` (or `#` for shell). The Relay server under `services/relay/` will be AGPL-3.0.
7. **Tick acceptance criteria honestly.** Only check a criterion off if you verified it, and link or describe how. If you could not run something, say so in the spec and the PR.

## Design principles to respect

Light idle footprint, native-first (containers optional), no manual steps on update, regenerable dependencies are disposable, agent parity (anything in the UI has an MCP story and approvals for risky actions), and consent before running code from repos the user did not write.

## Using Warren from an agent

Warren has an MCP server (specs 020 to 022, see [`docs/agents.md`](docs/agents.md)): `warren mcp` over stdio, set up from the app's Agents page or `warren mcp setup <client>`. Reads are open; writes follow the user's per-group policy and ask in the app first where set. Storage (033) and database (042) tools do not exist yet.

## Common commands

```sh
just setup   # verify/install toolchain
just check   # the single gate
just dev     # build and launch a dev Warren.app
just warren site list --json   # build and run the CLI; see docs/warren-toml.md
just warren proxy status       # local HTTPS proxy; see docs/proxy.md
just warren dns status         # local DNS for your domains; see docs/dns.md
just warren setup status       # which setup steps are done; see docs/setup.md
just warren runtime list       # Node, Bun, PHP and Python versions; see docs/runtimes.md
just warren site detect .      # what a folder is and how it starts; see docs/frameworks.md
just warren site plan .        # what it takes to run a folder; see docs/setup-plan.md
just warren site setup <id>    # run a site's plan, asking before project code
just warren site start <id>    # start a site; see docs/running-sites.md
just warren site new --blank node demo   # new project; see docs/new-projects.md
just warren site clone acme/shop         # import a repo; see docs/github-import.md
just warren share status                 # shared sites and their links; see docs/sharing.md
just warren share quick <id>             # public trycloudflare.com link, no account
just warren share domain <id> --host <name>.example.com [--access-email a@b.c]   # needs: warren share cloudflare connect
just warren share stop <id>
just warren service list                 # PostgreSQL, MySQL, Redis, Mailpit; see docs/services.md
just warren site processes <id>          # queue, scheduler, Vite, Reverb; see docs/laravel.md
just warren scratch run --lang php -     # run a snippet; --site <id> runs it inside a site; see docs/scratchpad.md
just warren mcp clients                  # agent apps and the MCP server; see docs/agents.md
just warren mail list --site <id>        # caught mail per site, checks, release, POP3, sharing; see docs/mail.md
```

The app shows real state. `WARREN_DEMO=1` shows demo data instead (screenshots, design work), and `WARREN_HOME` points it at another state folder, `WARREN_SITES` at another default folder for new projects, and `WARREN_OPEN=main|services|agents|add|setup|scratchpad|popover` opens a window (or the popover) at launch.

`just check` is the single gate and needs a matching Xcode toolchain (accept the Xcode license first: `sudo xcodebuild -license accept`). `just dev` builds with SwiftPM and launches the app.
