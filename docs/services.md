# Services

Warren runs PostgreSQL, MySQL, Redis (Valkey) and Mailpit natively, as launchd jobs it starts when asked. Nothing starts at login and nothing runs while stopped. Specs: [016](../specs/016-postgresql-and-mysql.md), [017](../specs/017-redis-and-mailpit.md).

## From the app

- **Services** page: *Add a service* installs a version; the switch starts and stops it; *Copy URL* copies the connection string; *More* shows the log or removes it (data is kept unless you tick *Also delete its data*).
- **Site setup**: a project whose `.env` (or example) uses `pgsql`, `mysql`, a Redis driver, or SMTP to a local host gets a step that installs and starts the service, creates the site's database, and points `.env` at it. Values you chose are never replaced.
- **Popover**: one switch per installed service.

## Versions and where they come from

| Service | Versions | Source |
|---|---|---|
| PostgreSQL | 18.7, 17.12, 16.16 | theseus-rs/postgresql-binaries, SHA-256 pinned |
| MySQL | 8.4.10 (LTS, macOS 15 or later) | Oracle's archive, SHA-256 pinned by Warren |
| Redis | Valkey 9.0.8 | built by this repository's `services-build` workflow |
| Mailpit | 1.33.0 | axllent/mailpit releases |

A site can ask for a version in `.warren.toml`:

```toml
[services]
postgres = "17"
```

## Connecting

Everything listens on `127.0.0.1` only. PostgreSQL's user is `postgres` and MySQL's is `root`, both without a password (loopback only). Ports start at the usual one and move to the next free one when it is taken (another PostgreSQL on 5432 sends Warren's to 5433); `warren service connection <id>` shows the real one.

## CLI

```sh
warren service available             # what can be installed
warren service install postgres@18   # download and record
warren service start postgres-18     # creates the data folder on the first start
warren service db create postgres-18 shop
warren service connection postgres-18
warren service list --json
warren service stop postgres-18
warren service remove postgres-18 [--delete-data]
```

## Files

- Programs: `~/Warren/bin/services/<kind>/<version>/` (disposable; downloaded again when missing).
- Data and generated settings: `~/Warren/data/services/<id>/`.
- Instances and ports: `~/Warren/config/services.json`.
- Logs: `~/Warren/logs/service-<id>.log`.
