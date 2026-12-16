# 052 · Mail testing

Status: Implemented, pending the in-app checks and a real SpamAssassin run · Phase 4 · Depends on: 015, 017, 021, 023, 026 · Amends: 017 (Mailpit's flags and `.env`), 021 (a mail tool group)

## Goal

Warren is a complete local mail-testing tool. Mail a site sends is caught on this Mac, filed in one inbox per site, and can be read as HTML, text, source, raw and headers, checked for broken links, scored for spam, checked for mail-client support of its HTML and CSS, released to a real address through the user's own SMTP server, read by any mail client over POP3, and shared as a read-only link. Mailpit already does most of this: this spec turns its features on, wires sites to them, and builds the parts it lacks (spam scoring with nothing to set up, relay secrets in the Keychain, read-only shared links). The rich inbox UI is Sugar's; this spec is the engine and the surfaces Warren owns.

## Non-goals

- A mail UI in Warren. Sugar reads Mailpit's JSON API and Warren's CLI; Warren's page only shows and changes what is on.
- Receiving real mail from the internet, or sending anything without an explicit per-message release.
- `--smtp-relay-all`, `--smtp-relay-matching` and `--smtp-forward-config`: they send mail without a per-message action.
- Rspamd (see Prior art), TLS for SMTP or POP3 (loopback only), shared links on the user's own domain (quick links only; the domain provider of 026 serves a site, not a port of its own), a hosted Relay for shared mail.
- Sugar's Laravel helper. It only needs the header names below.

## App surface

The Services page gets a **Mail testing** panel under Mailpit's cards (`design/mockup/MailTesting.dc.html`): inbox per site (always on), spam score (switch), release to a real address (host, port, security, login, password, who it may send to; **Change** and **Remove**), POP3 (switch, **New password**, a sheet that shows the password once), and shared links (**Copy link**, **Stop**). The spam scorer appears as its own card (SpamAssassin) with its own switch; it is not offered in Add a service, because the panel's switch installs it. Everything has a CLI form (`warren mail …`) and, for agents, MCP tools. Opening the inbox is Mailpit's existing **Open**.

## Prior art

Surveyed 2026-12-16.

| Need | Options | Verdict |
|---|---|---|
| Catching mail, inboxes, views, link check, HTML check, release, POP3 | Mailpit 1.33 (already pinned by 017) has all of them. Paid tools (HELO and others) were the feature list, not a source. | **Mailpit, unchanged.** Per-site inboxes use its `--tags-username`; the checks, release and POP3 are its own API and flags. No second engine. |
| Spam score | **Rspamd** (Apache-2.0, fast, actively developed): no macOS binaries; Homebrew builds it from source with LuaJIT, ICU, glib, libevent, OpenSSL and more; shipping it means a new `services-build` job per architecture, a 30 to 50 MB artifact, and a long-running multi-process daemon that wants Redis for most modules. **Apache SpamAssassin 4.0.2** (Apache-2.0, 20 years of rules, maintained, 4.0.2 is the current release): pure Perl with its rule files in the archive, so one 7 MB source archive serves both architectures, and the Apache Software Foundation publishes its SHA-256. It needs only the Perl and modules macOS already ships (`HTML::Parser`, `Net::DNS`, `NetAddr::IP`, `Digest::SHA`, `Archive::Tar`, `IO::Zlib`; all present on the machine this was written on). Mailpit's Postmark option sends the message to a third party: rejected. | **SpamAssassin from the ASF source archive**, run by `/usr/bin/perl`, local rules only. No build, no workflow and no release to publish. Cost: it depends on macOS keeping Perl and those modules. If a macOS release drops them, enabling says exactly what is missing (`MailTesting.spamProblem`), and Rspamd built by `services-build` is the fallback (open question). |
| Release secrets | The macOS Keychain (026 already stores the Cloudflare token there) | Keychain items `dev.warren.mail` (relay-password, pop3-password). Mailpit reads its relay and POP3 logins only from a file or the environment, so Warren writes a `0600` file for the seconds Mailpit takes to start, then removes it. |
| Shared links | cloudflared quick tunnels (026), Mailpit's own web UI behind a tunnel | The quick tunnel of 026. Mailpit's UI cannot be exposed: it can delete, mark and release. A small read-only server in front of Mailpit's read endpoints is the part nobody provides; it uses the system's Network framework, so no new dependency. |

## Behavior

### Mailpit's start

`ServiceRecipe` starts Mailpit with, in addition to 017's `--smtp`, `--listen` and `--database`:

`--tags-username --smtp-auth-accept-any --smtp-auth-allow-insecure --allow-internal-http-requests`

All binds stay `127.0.0.1`. Any SMTP login is accepted and its name becomes the message's tag, so mail sent with the login `shop` is in tag `shop`; mail with no login has no tag and stays in **All**. The link check may open local addresses (`https://shop.test`), because the sites it checks live there; it runs only when asked. Optional flags are added only when on: `--smtp-relay-config <file>` when a relay is set, `--pop3 127.0.0.1:<port> --pop3-auth-file <file>` when POP3 is on, `--enable-spamassassin 127.0.0.1:<port>` when spam scoring is on and the scorer is running. Flags are rebuilt at every start, so an existing install gets the new ones the next time Mailpit starts; its messages (`mailpit.db`) are never touched. Changing a setting restarts Mailpit if it is running (`MailTesting.apply`).

### Per-site inboxes

Where 017 points a site's `.env` at Mailpit it also sets `MAIL_USERNAME=<site id>` (kept to the characters Mailpit keeps in tags) and `MAIL_PASSWORD=` (empty; Mailpit accepts any password and none is a secret). The usual rule holds: only variables the file lists are written, and only where the value is empty, `null`, a placeholder or a well-known default, so a real provider's host, login and password are never touched, and a login the user chose is kept. A site wired before this existed (`MAIL_USERNAME=null`) no longer counts as set up, so its mail step appears again and files its mail from then on.

### Checks

`GET /api/v1/message/<id>/link-check`, `/html-check` and `/sa-check` are Mailpit's. Warren's `MailpitAPI` asks, decodes and reports; there is no engine of ours. Screenshots and device sizes are the message's HTML view (`/view/<id>.html`) shown by Sugar at the size wanted; Mailpit has no server-side screenshot. A spam check with scoring off says so (`MailError.spamOff`) instead of failing obscurely.

### Spam scoring

Service `spam` (SpamAssassin 4.0.2), optional and never installed by anything but turning it on. `warren mail spam on` checks the Perl modules, downloads the pinned archive (SHA-256 `c521be97…a17f`, equal to the one the ASF publishes), starts `spamd` through `/usr/bin/perl` on loopback (7830 or the next free port) with one worker, local tests only (`--local`, `dns_available no`), no Bayes, no learning, `report_safe 0`, and records the choice. It starts with Mailpit (before it, so Mailpit is given its port) and stops with it; a scorer that cannot start never stops mail from being caught, and Mailpit is then started without the flag. Off removes the flag and stops the scorer; the program stays installed. Weight: nothing while off; while on, a Perl process holding the compiled rules (expected to be around 100 MB; **not measured**). Because network tests are off, a score is the rules' own and differs from what a mail server with DNS lists would give; the docs say so.

### Release

`warren mail relay set` stores the relay (host, port, STARTTLS, TLS or none, login, an allowed-recipients regular expression, an optional subject prefix) in `config/mail.json`, and its password in the Keychain. The CLI requires `--allow <regex>` or an explicit `--allow-any`. At Mailpit's start the relay is written to a `0600` YAML file in a `0700` folder under `run/` and removed as soon as Mailpit is ready (or the start fails, or it stops). `warren mail release <id> --to <address>…` sends that one message to those addresses: invalid addresses and addresses outside the allowed pattern are refused before Mailpit is asked, and Mailpit applies the same rule again. The CLI asks first (`--yes` skips it); there is no "release all" and no auto-relay.

### POP3

`warren mail pop3 enable` turns Mailpit's POP3 server on at `127.0.0.1:1110` (or the next free port), user `warren`, with a generated 32-character password printed once and kept in the Keychain; running it again prints no password, and `rotate` makes a new one (shown once). `--json` output never holds a password (a new one goes to standard error). The login file is written like the relay's. POP3 serves the newest 100 messages of the whole inbox, unencrypted, to this Mac.

### Shared links

`warren mail share <id>…` or `--site <id>` creates a link on a Cloudflare quick tunnel, after the same consent sharing a site asks (a prompt, `--yes`; always asked for an agent). Each link is two launchd jobs: `warren mail serve-share` (a read-only HTTP server on a loopback port from 5100 to 5199, the range 023 uses) and the quick tunnel to that port. The link is `https://<host>.trycloudflare.com/<token>/`, with a 256-bit random token. The server:

- answers only `GET` and `HEAD` (everything else is `405`), and only these paths: the list, a message page, its `html`, `text`, `headers`, `source` and `part/<id>`;
- reaches only Mailpit's read endpoints, so there is nothing to delete, mark, send or release, and no route to Mailpit's UI or API;
- serves only the chosen message ids, or messages carrying the site's tag, decided per request (so a message in another inbox is `404` even by id);
- reads `config/mail-shares.json` on every request, so stopping a link ends access at once; an unknown token is `404`, an expired one `410`;
- escapes every mail-controlled string, shows HTML in a sandboxed frame with a content security policy that allows no script, and sends `noindex`, `no-store` and no-referrer headers.

A link lasts 24 hours by default (30 minutes to 30 days). The server ends it by itself at the deadline, stopping the tunnel and removing the record. `warren mail stop-share <id>` (or `--all`) ends it sooner. Anyone holding the link can read what it covers; the docs say to treat it like a password.

### Inspector headers

Mailpit keeps every header. Sugar's Laravel helper adds `X-Sugar-View` (the view name) and `X-Sugar-Mailable` (the mailable class); `warren mail show --headers` and `mail_show` list them (`mail_show` returns every `X-Sugar-*` header as `inspector`). No Warren code reads them for any other purpose.

### Agents (MCP)

Reads, always open: `mail_status`, `mail_list`, `mail_show`, `mail_links`, `mail_html_check`, `mail_spam`. Writes, under the per-group policy of 021: `mail_release` and `mail_pop3` in a new group **Send caught mail or open it to mail clients** (Ask first or Off, never Auto, and each call asks even if the group were Auto), `mail_share` in the existing share group (always asks), `mail_stop_share` in Start and stop. No tool takes, returns or logs a password; `mail_pop3` enable returns the address and says where the user sees the password.

## Acceptance criteria

1. [x] Mailpit starts with the tag, accept-any and insecure-auth flags on loopback only, and optional features only when on (`MailTests.mailpitFilesMailBySiteAndStaysOnLoopback`, `relayPop3AndSpamAreAddedOnlyWhenTheyAreOn`). Real Mailpit 1.33.0 started with those arguments accepted them (`MailIntegrationTests`, run with `WARREN_INTEGRATION=1`).
2. [x] Mail sent with a login arrives tagged with it, and mail without one stays untagged: real Mailpit, three senders (`MailIntegrationTests`). A real Laravel `Mail::raw` from the site `lucky-badger` (PHP 8.2, the site's own Laravel app, run with `warren scratch run --site`, mail settings applied as config so its `.env` stayed untouched) with `MAIL_USERNAME=lucky-badger` and an empty password arrived in Mailpit with tag and username `lucky-badger`.
3. [x] `.env` wiring sets `MAIL_USERNAME` and `MAIL_PASSWORD` where the file lists them as `null` or empty, never over a real provider's, and sites wired before get the step again (`MailTests.aSiteIsFiledUnderItsOwnLoginAndTheUsersOwnMailSettingsAreKept`, `sitesWiredBeforeInboxesGetTheStepAgain`). Not run: a full `warren site setup` of a real site.
4. [x] Link check (one live link answers 200, one dead link 404, local addresses allowed), HTML check (186 client tests, platform table) and headers including `X-Sugar-*` through real Mailpit (`MailIntegrationTests`).
5. [ ] **Spam score.** Verified: Mailpit asks a spamd-protocol server and decodes the score and rules (a stand-in server, in `MailIntegrationTests`); the scorer's catalog pin, command line and settings (`MailTests.spamScoringIsAnOptionalPinnedServiceThatListensOnLoopback`); the archive's SHA-256 equals the ASF's published value (downloaded and compared). **Not verified:** SpamAssassin itself running from the unpacked archive under `/usr/bin/perl` and answering Mailpit. The session that wrote this was not allowed to execute the downloaded Perl code, so the `spamd` options, readiness time and memory are untested. The first real run of `warren mail spam on` decides this item.
6. [x] Release goes through the relay to the addresses named and nowhere else: a local SMTP server received the message for the allowed address; an address outside the pattern was refused by Warren and, called directly, by Mailpit (`MailIntegrationTests`, `MailTests.releaseNeedsARelayAnAddressAndAllowedRecipients`).
7. [x] Passwords: relay and POP3 passwords are not in `mail.json`, status or its JSON, only in the Keychain stores, and the runtime files are `0600` and removed (`MailTests.passwordsLiveInTheKeychain…`). Not exercised: the real Keychain (tests use the in-memory store that 026 also uses; `KeychainTokenStore` is the same code as the Cloudflare token's).
8. [x] POP3 with the generated login lists the inbox (3 messages) and a wrong password is refused (`MailIntegrationTests`).
9. [x] A shared link serves only its messages or its site's tag, escapes mail content, refuses writes, ends when stopped or expired (`MailTests` router and server tests), and works end to end as Warren's own `warren mail serve-share` launchd job in front of real Mailpit, stopped cleanly (`MailIntegrationTests`). **Not run:** the Cloudflare quick tunnel for a mail link (it is the provider 026 verified for sites; the session was not allowed to open another public tunnel).
10. [x] CLI `warren mail …` and the MCP tools exist, reads are open, release, share and POP3 always ask and are `Off`-able, and nothing returns a password (`MailTests.agentsReadFreelyAndAlwaysAskBeforeMailLeavesTheMac`, `MCPServerTests`).
11. [ ] The Services page's Mail testing panel looks and works as the mockup shows. It builds and was not opened in the app in this session.
12. [x] Existing Mailpit installs keep their data and get the new flags on their next start (the flags are rebuilt from settings at every start; `mailpit.db` is never touched).

## Test plan

Unit tests in `MailTests` (flags, `.env`, secrets, release rules, API decoding, share router and server, agent groups) and a gated integration suite, `MailIntegrationTests` (`WARREN_INTEGRATION=1 swift test --filter MailIntegrationTests`, needs network for Mailpit's pinned download), that runs the real Mailpit with Warren's arguments against stand-in relay and spamd servers and a real `warren mail serve-share` job. Manual, still to do: `warren mail spam on` on a clean Mac and a score on a real message; the Services panel in the app; a quick-tunnel mail link opened from a phone; a Laravel site wired by `warren site setup` sending through its `.env`.

## Rollout

No migration. `config/mail.json` and `config/mail-shares.json` are new; absent means everything off. A new service kind `spam` and a new agent group `mail` are added; an `agents.json` without the group gets its default (Ask first). Sites get the new `.env` values the next time their mail step runs. The pinned SpamAssassin moves by changing the version and SHA-256 in `ServiceCatalog` (the archive URL is on `archive.apache.org`, which keeps old releases).

## Open questions

- **Rspamd as a fallback.** If a future macOS drops the system Perl or its modules, add Rspamd built by `services-build` (as Valkey is) behind the same `spam` switch. Not needed now.
- **Real-run numbers for SpamAssassin** (start time, memory, whether `spamd.raw` needs any option adjusted) once it has run on a Mac; this spec's weight figure is an estimate until then.
