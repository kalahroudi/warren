# Services

Warren runs PostgreSQL, MySQL, Redis (Valkey), Mailpit, S3 storage (Versity Gateway), Meilisearch, Typesense and MongoDB natively, as launchd jobs it starts when asked. Nothing starts at login and nothing runs while stopped. Specs: [016](../specs/016-postgresql-and-mysql.md), [017](../specs/017-redis-and-mailpit.md), [048](../specs/048-laravel-ecosystem-services.md).

## From the app

- **Services** page: *Add a service* installs a version; the switch starts and stops it; *Open* opens the web console (Mailpit's inbox, the S3 console, Meilisearch's dashboard); *Copy URL* copies the connection string; *Copy key* copies the generated key (S3 secret key, search API key); *More* shows the log or removes it (data is kept unless you tick *Also delete its data*).
- **Site setup**: a project whose `.env` (or example) uses `pgsql`, `mysql`, `mongodb`, a Redis driver, SMTP to a local host, the `s3` disk or a local S3 endpoint, or Scout with Meilisearch or Typesense gets a step that installs and starts the service, creates the site's database or bucket, and points `.env` at it. Values you chose are never replaced.
- **Popover**: one switch per installed service.

## Versions and where they come from

| Service | Versions | Source |
|---|---|---|
| PostgreSQL | 18.7, 17.12, 16.16 | theseus-rs/postgresql-binaries, SHA-256 pinned |
| MySQL | 8.4.10 (LTS, macOS 15 or later) | Oracle's archive, SHA-256 pinned by Warren |
| Redis | Valkey 9.0.8 | built by this repository's `services-build` workflow |
| Mailpit | 1.33.0 | axllent/mailpit releases |
| SpamAssassin (optional, for Mailpit's spam score) | 4.0.2 | Apache's source archive, SHA-256 pinned; runs on macOS's own Perl. See [mail testing](mail.md) |
| S3 storage | Versity Gateway 1.11.0 | versity/versitygw releases |
| Meilisearch | 1.59.0 (community edition) | meilisearch/meilisearch releases |
| Typesense | 30.2 | dl.typesense.org, SHA-256 pinned by Warren |
| MongoDB | 9.0.8 Community Server | fastdl.mongodb.org |

A site can ask for a version in `.warren.toml`:

```toml
[services]
postgres = "17"
```

## Connecting

Everything listens on `127.0.0.1` only. PostgreSQL's user is `postgres` and MySQL's is `root`, both without a password (loopback only); MongoDB has no authentication either. S3 storage's access key is `warren` and its secret key, like Meilisearch's master key and Typesense's API key, is generated at install and kept in the instance's data folder (`secret`, readable only by you), so removing a service without its data and adding it again keeps it. Ports start at the usual one and move to the next free one when it is taken (another PostgreSQL on 5432 sends Warren's to 5433); `warren service connection <id>` shows the real one.

## CLI

```sh
warren service available             # what can be installed
warren service install postgres@18   # download and record
warren service start postgres-18     # creates the data folder on the first start
warren service db create postgres-18 shop
warren service db create s3 shop-media   # an S3 bucket
warren service connection s3             # endpoint, keys and console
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
