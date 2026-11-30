# 046 · The Laravel stack: queue, scheduler, Vite and Reverb beside the site

Status: Implemented, pending the in-app checks · Phase 4 · Depends on: 008, 012, 015, 016, 017 · Amends: 011 (front-end packages for PHP apps), 015 (a site starts its companions; long socket paths)

## Goal

A Laravel project runs locally the way it does in production, from Warren alone: PHP through FPM (015), its database, Redis and mail (016, 017), and the processes that run beside the web server. The queue worker, the scheduler, Vite's hot reload and Reverb's WebSockets start and stop with the site, each with a switch and a log, and Vite and Reverb work over the site's trusted `https://<site>.test` address with no project changes.

## Non-goals

- Octane, Sail, Herd or Valet configuration. Warren replaces what they would do locally; it does not drive them.
- Horizon's and Pulse's own dashboards beyond starting Horizon.
- Process supervision with restarts. A companion that exits shows as stopped unexpectedly, like the site (015).
- Hot reload through a shared link (023/026): Vite runs on the Mac's loopback.

## App surface

- **Site page → Processes card** (only when the site has any): one row per process with its name, what it does, the exact command, a state dot, **Log** and a switch. Switched-on processes start with the site and stop with it; switching one on while the site runs starts it now, off stops it.
- **Approval:** each command runs project code, so the first start asks once for all new commands through the 012 sheet; **Trust** remembers them for the site, as for the start command (015).
- **Setup plan:** a PHP app with a `package.json` that lists packages gets Node and an *Install front-end packages* step (`npm install`, or the lockfile's manager).
- **Popover:** unchanged; its Start/Stop starts and stops the companions with the site.
- **CLI** (additional): `warren site processes <id> [--json]`, `warren site process <id> <name> on|off [--yes]`, `warren site logs <id> <name>`.
- **MCP** (020 to 022): `list_site_processes` (read), `set_site_process` (write, approval like a start). Nothing built here.

## Prior art

Surveyed 2026-11-30.

| Option | Verdict |
|---|---|
| Laravel's own `composer dev` / `php artisan dev` (runs `artisan serve`, `queue:listen`, `pail` and Vite with a process multiplexer in a terminal) | Not run as is: it needs a terminal, starts PHP's single-process server instead of FPM, and stops when the terminal closes. Warren runs the **same commands** (`queue:listen --tries=1`, `npm run dev`) as separate launchd jobs, which is what the multiplexer approximates. |
| foreman, overmind, honcho, pm2, process-compose | Rejected for the reason in 015: launchd already supervises sites. |
| `[processes]` in `.warren.toml` vs a Procfile | A table in the file Warren already reads; a Procfile would be a second config file. |
| **Laravel's Vite plugin** (`laravel-vite-plugin` 3): serves HTTPS when `VITE_DEV_SERVER_KEY` and `VITE_DEV_SERVER_CERT` are set, using `APP_URL`'s host, and allows `*.test` origins for CORS by default | **Used**, with no change to `vite.config.js`. Warren passes those variables and `APP_URL`, and `--host 127.0.0.1` so Vite listens on loopback without depending on local DNS. |
| Caddy's internal certificates for Vite | Rejected: they last hours and renew inside Caddy, and a dev server reads its certificate once. |
| **`openssl`** (in macOS) signing a 30-day certificate with Warren's local CA | **Used**: one certificate per site for its names and `127.0.0.1`, replaced a week before it ends. |
| Reverb through Caddy | **Used**: the proxy sends the site's `/app/*` and `/apps/*` paths to Reverb's loopback port, so browsers use `wss://<site>.test` with the trusted certificate and no extra port or certificate for Reverb. |

## Behavior

**Detection** (`Companions.detect`), Laravel only, then `.warren.toml`:

| Name | Command | On by default when |
|---|---|---|
| `vite` | `npm run dev -- --host 127.0.0.1` (or `pnpm`/`yarn`/`bun` from the lockfile) | `vite` is a dependency and there is a `dev` script |
| `queue` | `php artisan queue:listen --tries=1`, or `php artisan horizon` with `laravel/horizon` | `QUEUE_CONNECTION` is not `sync` or `null` (Horizon: `redis`) |
| `schedule` | `php artisan schedule:work` | the app defines tasks (`Schedule::` in `routes/console.php`, `withSchedule(` in `bootstrap/app.php`, `$schedule->` in the console kernel) |
| `reverb` | `php artisan reverb:start --host=127.0.0.1 --port={port}` | `laravel/reverb` is installed |

`[processes]` in `.warren.toml` adds `name = "command"` (names: lowercase letters, digits, hyphens) for any project, and `name = ""` switches a detected one off. The user's switches are kept in `state/companions.json`.

**Running.** Each companion is a launchd job `dev.warren.proc.<site>.<name>` from `run/proc-<site>-<name>.plist`, in the site's folder, with the site's runtime environment (PHP and Node first on `PATH`), logging to `logs/site-<site>-<name>.log`. It starts after the site's server is ready; a failing companion does not fail the site's start. Stopping the site stops every companion job, including ones no longer detected. `{port}` is replaced by a port kept for `<site>.<name>` from the site range (015).

**Vite.** Gets `VITE_DEV_SERVER_KEY` and `VITE_DEV_SERVER_CERT` (the site certificate below), `APP_URL=https://<site>.test` (with the HTTPS port when it is not 443) and the allowed-hosts variable from 015. The plugin writes `public/hot` with `https://127.0.0.1:5173` (or the next free port), which the certificate covers, so the page and its scripts are both trusted HTTPS and hot reload works in every browser.

**Site certificate.** `run/tls-<site>.crt` and `.key` (0600): a P-256 key (named curve: the macOS `openssl` otherwise writes explicit parameters, which Node and browsers reject, found in testing), signed by Warren's local CA for the site's names and `127.0.0.1`, valid 30 days, replaced after 23 days or when the names change. Without a CA yet (the proxy never ran) Vite runs with the plugin's defaults.

**Reverb.** Listens on `127.0.0.1:<port>`; `run/realtime-<site>.port` tells the proxy to route the site's `/app/*` and `/apps/*` there (WebSocket upgrades pass through). `.env` is pointed at it under 016's rules: the server side (`REVERB_HOST/PORT/SCHEME`) goes straight to the loopback port over HTTP, so PHP needs no certificate trust; the browser side (`VITE_REVERB_HOST/PORT/SCHEME`) goes to `<site>.test:443` over HTTPS. A `${REVERB_*}` reference from the example counts as a default.

**Front-end packages (amends 011).** A PHP project whose `package.json` lists packages also needs Node (`lts` unless the project names a version) and gets an *Install front-end packages* step, done once `node_modules` is newer than the lockfile.

**Long folders (amends 015).** The FPM socket moves to `/tmp/warren-<uid>-php-<site>.sock` when its path in the run folder would pass macOS's 104-byte limit, instead of failing the start.

**Weight.** Nothing runs while the site is stopped. Running: a queue worker or scheduler is one PHP process (about 30 MB); Vite one Node process (100 to 200 MB).

## Acceptance criteria

1. [x] A Laravel project lists Vite, the queue worker and the scheduler with the right defaults; Horizon and Reverb replace or join them when installed; `.warren.toml` adds and removes processes (`CompanionTests`, 8 tests).
2. [x] Starting the site starts the switched-on companions after one approval; trusted commands do not ask again; a declined one does not start; stopping the site stops them all and leaves no plist (`CompanionTests` with a fake launchd; real launchd: `warren site start lara --yes` started FPM, Vite and the queue worker, `site stop` left no process).
3. [x] Vite serves the page's assets over trusted HTTPS: real run, `public/hot` was `https://127.0.0.1:5173`, and a Node client trusting only Warren's CA fetched `/@vite/client` with status 200, a verified certificate, and `Access-Control-Allow-Origin: https://lara.test`. **Not seen in a browser.** The CA in that run was a stand-in in a scratch home, because the real proxy was not running.
4. [x] The site certificate names the site and `127.0.0.1`, uses P-256 with a named curve, has a 0600 key, and is reused while fresh and replaced near its end (`CompanionTests.aDevServerCertificateIsSignedForTheSiteAndLoopback`).
5. [x] Switching a companion on while the site runs starts it, off stops it (real: the scheduler switched on and logged; `CompanionTests`).
6. [ ] Reverb: the proxy routes `/app/*` and `/apps/*` to its port (`CompanionTests.reverbGetsTheSitesWebSocketPathsInTheProxy`). **Not run** with a real Reverb and a browser.
7. [x] A Laravel front end gets Node and an *Install front-end packages* step (`CompanionTests.aLaravelFrontEndGetsNodeAndItsPackages`; real run installed 97 packages).
8. [x] A long Warren folder moves the FPM socket instead of failing (`CompanionTests.aLongWarrenFolderMovesThePHPSocket`; the real run used a long scratch folder).
9. [x] The Processes card in the running app (2026-11-30, scratch home): it listed Vite, the queue worker and the scheduler with their commands and switches; **Start** showed one approval sheet with all three commands; after approving, all three were running with **Log** buttons; switching the scheduler off stopped it while the others kept running (`warren site processes` agreed).
10. [x] `./scripts/check.sh` passes (325 tests).

## Test plan

`CompanionTests` (detection, settings, approval and start/stop with a fake launchd, certificate with a throwaway CA, proxy route, plan step, socket path). Real runs on a scratch `WARREN_HOME` with a real Laravel 13 project: setup, start, Vite over HTTPS, queue worker, scheduler, stop. Manual in the app: the Processes card; a browser page with hot reload; a Reverb broadcast received in the browser.

## Rollout

New: `state/companions.json`, `run/proc-*.plist`, `run/tls-*`, `run/realtime-*.port`, `logs/site-<site>-<name>.log`. Existing Laravel sites get their companions at the next start (one approval). `ProjectConfig` reads `[processes]`. `docs/laravel.md` is added.

## Open questions

None. The defaults (queue on unless `sync`, scheduler on only when tasks exist) follow what a Laravel developer would start by hand.
