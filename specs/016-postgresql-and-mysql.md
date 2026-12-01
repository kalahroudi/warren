# 016 · PostgreSQL and MySQL

Status: Implemented, pending the in-app checks · Phase 4 · Depends on: 004, 011, 012, 014, 015 · Amends: 011 (the service step of a plan becomes real)

Delivered in one PR with 017 (Redis and Mailpit): both use the same service manager, catalog table and Services page.

## Goal

A project that needs PostgreSQL or MySQL gets one with a click. Warren downloads the server, creates a database for the site, starts it, points the site's `.env` at it, and the site's migration step runs against it. From the Services page a user can also install, start, stop and remove a database server without any project, and copy its connection details. Nothing runs until asked, and nothing starts at login.

## Non-goals

- Redis and Mailpit are in 017; MinIO is not offered (see 017). The catalog as data is 018: the facts live in one Swift table (`ServiceCatalog`) that 018 can move to data without changing the driver.
- Containers (019).
- MariaDB. It has no official macOS binaries.
- A database browser (037 onward).
- Backups and snapshots (041). Data lives in one folder per instance, which is what 041 will copy.
- Extensions beyond what the build contains (PostGIS, pgvector).
- Upgrading a server's data in place across major versions. Majors install side by side instead.

## App surface

- **Services page** (no longer a preview): a card per installed instance with its version, state (*Stopped*, *Starting*, *Running*, *Stopped unexpectedly*), port, memory while running and the databases created for sites; a switch to start and stop it; **Copy URL**; **More → Show log, Remove…**. **Add a service** lists every offered version not installed yet with its download size. **Remove…** stops it and deletes the program; the data is kept unless the user ticks "Also delete its data", which names the folder and size and warns that it cannot be undone.
- **Site page / Add site:** the plan's "Start PostgreSQL 18" step (011 left it waiting) now does the work: installs the server if missing, starts it, creates the site's database, and points `.env` at it. Its detail says what it downloads, from where, and how big. The migration step then runs against it.
- **Popover:** a start/stop switch per installed service, shown only when one is installed. No install or setup notices.
- **Approval:** none beyond the plan's Run. Installing downloads a pinned, checksum-verified program from the source the step names, like a runtime (007); creating a database and editing `.env` run no project code.
- **CLI** (additional): `warren service list|available|install|start|stop|remove|logs|connection` and `warren service db list|create|drop`, with `--json` on `list`, `available` and `connection`.
- **MCP** (020 to 022): `list_services` and `get_service_connection` are read tools; `start_service`, `stop_service`, `install_service` and `create_database` are write tools that ask first; `remove_service` with data deletion needs the name typed back. Nothing is built here.

## Prior art

Surveyed 2026-11-30.

| Option | Verdict |
|---|---|
| **theseus-rs/postgresql-binaries** (PostgreSQL license, active: releases for every minor within days, arm64 and x86_64 macOS, SHA-256 and SLSA provenance published per archive). Measured: 89 MB download, 252 MB unpacked, the full tool set (`initdb`, `postgres`, `pg_ctl`, `pg_isready`, `psql`, `createdb`, `pg_dump`), every library linked with `@loader_path`, so it runs from any folder; `initdb`, start, `CREATE DATABASE`, stop all worked from a scratch folder. | **Used for PostgreSQL** 16.16, 17.12 and 18.7, pinned by SHA-256. |
| zonkyio/embedded-postgres-binaries (Apache-2.0, Maven Central) | Rejected after measuring: the archive has only `initdb`, `pg_ctl` and `postgres`, no `psql`, `pg_isready` or `pg_dump`, so Warren could not create databases or check readiness without its own protocol code. |
| Postgres.app, EnterpriseDB installers | Rejected: a GUI app or a system-wide installer, not an archive. |
| Homebrew bottles | Rejected: tied to Homebrew's prefix. |
| **MySQL Community Server tar archive from Oracle** (GPLv2), 8.4 LTS. Measured: 168 MB download, 639 MB unpacked, of which a debug server, MeCab dictionaries, a static client library, headers and manuals are not needed (removed after unpacking: 275 MB left). Libraries are linked with `@loader_path`. `--initialize-insecure`, start, `CREATE DATABASE`, `mysqladmin shutdown` worked from a scratch folder. Oracle publishes MD5 only, so Warren pins its own SHA-256. | **Used for MySQL 8.4.10.** The current archives are built for macOS 15 or later; on macOS 14 Warren says so instead of installing. |
| MariaDB | Not used: no official macOS binaries. |
| **`initdb`, `mysqld --initialize-insecure`, `pg_isready`, `mysqladmin ping`, `createdb`, `mysql -e`** | **Used** for creating, checking readiness and creating databases. No custom database protocol code. |
| **launchd through `NativeDriver`** (015) | **Used** for supervision. |

## Behavior

**Installing.** Download the pinned archive, verify its SHA-256 (a wrong checksum deletes the download and fails with the expected and actual prefix), unpack into a temporary folder next to the destination, remove what a development server never uses, and rename it to `~/.warren/bin/services/<kind>/<version>/` last, so a failed or cancelled install leaves nothing that looks installed. The program folder is disposable: a start fetches it again if it is missing. The instance is recorded in `config/services.json` with its ports.

**Instances.** One per kind and major line: `postgres-16`, `postgres-17`, `postgres-18`, `mysql-8.4`. Data and generated settings live in `~/.warren/data/services/<id>/`. A site can ask for a line in `.warren.toml` (`[services] postgres = "17"`); otherwise the step uses the newest installed instance of that kind, else installs the newest offered one.

**Starting.** `NativeDriver` runs the job from 015, with a 30-second stop timeout for databases so a flush is not cut off:

- PostgreSQL: `initdb -U postgres --auth=trust -E UTF8 --no-locale` on the first start, then `postgres -D <data> -c listen_addresses=127.0.0.1 -c port=N -c unix_socket_directories=` (TCP only: a Unix socket path under a long Warren folder exceeds macOS's 104-byte limit, which was found in testing). Ready when `pg_isready` succeeds.
- MySQL: a generated `my.cnf` (loopback only, `mysqlx = OFF`, no binary log, 128 MB buffer pool, no performance schema), `mysqld --initialize-insecure` on the first start, then `mysqld --defaults-file=<my.cnf>`. Ready when `mysqladmin ping` succeeds. User `root` with no password, reachable only from this Mac. The socket is in Warren's run folder, or in `/tmp` when that path would be too long.

**Ports.** The default (5432, 3306) when free; otherwise the next free port in 5433 to 5499 or 3307 to 3399, kept for the instance. Two instances never share a port. A kept port that another program took is replaced at the next start, and the step's output says so.

**Stopping.** `bootout` as in 015. A crash is reported, not restarted.

**Which server a site wants.** `DB_CONNECTION=pgsql` or `mysql` (or a `postgres` or `mysql` URL) asks for that server. A Laravel project can name its own connection instead, such as `central` in a multi-tenant app; then the plan reads that connection's `driver` from `config/database.php` as text (never running it) and asks for the server the driver names. A name the project does not define asks for nothing.

**Databases for sites.** The service step creates a database named after the site (`my-shop` → `my_shop`) unless `.env` already names one the user chose (a value other than the example's or a well-known default such as `laravel`). Creating is safe to repeat. The name is recorded on the instance and shown on its card. Removing a site does not drop its database.

**Pointing `.env` at it.** The step writes `DB_HOST`, `DB_PORT`, `DB_DATABASE`, `DB_USERNAME`, `DB_PASSWORD` and `DATABASE_URL`, but only variables `.env` already lists, and only where the value is empty, a placeholder, the example file's value or a well-known default (`3306`, `root`, `laravel`, …). A value the user chose is never replaced. When it changes a `DB_` variable, the migration step counts as not run, because the new database has no tables.

**Step state.** The step is done when the instance is running, has the site's database, and `.env` already has its port. Migrations wait for the database step (not for Redis or mail).

**Weight.** Nothing runs at login or idle. Measured: PostgreSQL 18 holds about 22 MB (postmaster), MySQL 8.4 with Warren's settings about 256 MB. Programs: 252 MB (PostgreSQL), 275 MB (MySQL).

## Acceptance criteria

Checked means verified. How is in each line.

1. [x] The Services page lists installed services with real state in place of the preview: seen in the running app (2026-11-30): cards for PostgreSQL 18, MySQL 8.4, Redis and Mailpit with version, state, port, memory and the site's database; flipping Redis's switch started it (Running, 4 MB). `LiveProviderTests` checks Services is no longer a preview section. The Remove sheet was not opened (a menu the test tools could not open).
2. [x] Installing downloads the pinned archive and verifies its checksum; a wrong checksum is refused and leaves nothing installed (`ServiceTests.aWrongChecksumIsRefusedAndNothingIsInstalled`). Real installs of PostgreSQL 18.7.0 and MySQL 8.4.10 verified their pins.
3. [x] A first start creates the data folder and reaches *Running*; the second start reuses it (CLI on a scratch `WARREN_HOME`, real launchd; `ServiceTests.aDataFolderIsCreatedOnlyOnTheFirstStart`).
4. [x] Stop shuts the server down and leaves no listener (`lsof` empty after `warren service stop` for both). A killed server shows *Stopped unexpectedly*: covered by `ServiceDriverTests.aServiceThatDiesIsReported`; not reproduced with a real server.
5. [x] PostgreSQL and MySQL ran side by side on different ports (5433 and 3306, plus Mailpit, all at once).
6. [x] A busy default port moves the instance: this Mac already had a PostgreSQL on 5432, so Warren's took 5433 and `.env` and the connection URL show 5433 (`ServiceTests.aBusyDefaultPortMovesTheInstanceToTheNextFreeOne`).
7. [x] A Laravel site whose `.env` says `pgsql` got PostgreSQL installed, started, a database `lara` created, `.env` pointed at it, and `php artisan migrate` succeeded against it (`warren site setup lara --yes`, the same plan runner the Setup card uses). **Not run from the Setup card in the app.** MySQL was exercised through the CLI, not with a Laravel migration.
8. [x] `.env` values are written only where unset or default and never replace a chosen value (`ServiceTests.pointingEnvKeepsValuesTheUserChose`; the real run left `DB_CONNECTION` and `DB_HOST` alone and changed `DB_PORT`, `DB_USERNAME`, `DB_DATABASE`). No secrets are involved: the servers have no password on loopback.
9. [ ] Remove keeps the data by default; deleting data names the folder and size and asks to confirm. Built; **not exercised** (the sheet needs the running app, and `warren service remove` was not run on real data).
10. [x] Servers listen on loopback only (`lsof`: `127.0.0.1:5433`, `127.0.0.1:3306`, `127.0.0.1:1025`, `127.0.0.1:8025`; `ServiceTests.everyServerListensOnLoopbackOnly`).
11. [ ] Nothing from this spec starts at login: plists are bootstrapped from `run/`, as in 015. **Not checked** with a real log-out.
12. [x] The CLI commands work and `--json` output is stable (`list`, `available`, `install`, `start`, `stop`, `connection`, `db create|list` run on real servers).
13. [x] `./scripts/check.sh` passes (310 tests), with the Valkey release pinned.
14. [x] A project whose `DB_CONNECTION` is a name of its own gets the database step: `ServiceTests.aConnectionNamedByTheProjectIsReadFromItsConfig` and `aTenancyAppWithItsOwnConnectionNameGetsItsDatabase`; on a real multi-tenant Laravel app (`DB_CONNECTION=central`, a `mysql` connection), `warren site plan` now shows *Start MySQL 8.4*, where before it offered no database and `migrate` failed with *Unknown database*. The step itself was not re-run on that site, which already had its database created by hand.

## Test plan

Unit tests (`ServiceTests`, with a fake launchd and a fake download) for the catalog pins, checksum refusal, port choice, recipes, database names, `.env` rules, the plan step and its version from `.warren.toml`. Real servers were exercised through the CLI on a scratch `WARREN_HOME`. Manual in the app (pending screen recording): the Services page, Add, the switch, Remove, the popover switch.

## Rollout

The service step of 011's plan becomes real for PostgreSQL and MySQL (and Redis and Mailpit, 017); MinIO still waits. New state: `config/services.json`, `bin/services/`, `data/services/`. Nothing migrates; nothing is installed until asked. `ManagedJob` gains a per-job exit timeout. `docs/services.md` is added; `AGENTS.md` gets the CLI lines. `WARREN_OPEN=services` opens the Services page.

## Open questions

Decided when the user asked for the PHP stack to be delivered, taking the recommendations:

1. PostgreSQL from theseus-rs builds (Zonky lacks the client tools).
2. Passwordless on loopback.
3. PostgreSQL 16, 17, 18 and MySQL 8.4 LTS.
4. MySQL with a small configuration.
5. One database per site, named after the site, unless `.env` names one the user chose.
6. `.env` is pointed at the service as part of the step (the user pressed Run on a step that says so), never replacing a chosen value. This replaces "offer with one button": it was one more click with nothing to decide.
