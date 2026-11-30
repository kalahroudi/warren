# 048 · Laravel ecosystem services: S3 storage, search and MongoDB

Status: Implemented, pending the in-app checks · Phase 4 · Depends on: 016, 017 · Amends: 011 (service hints), 017 (MinIO's waiting step becomes S3 storage), 015 (stopping waits for launchd)

## Goal

A Laravel developer gets, locally and with one click, every service a full Laravel development environment offers. Specs 016, 017 and 046 cover the databases, Redis, mail and the processes beside the site (queue and Horizon, scheduler, Vite, Reverb; Laravel Echo is Reverb's JavaScript client). This spec adds the rest:

- **S3-compatible object storage with buckets**, for Laravel's `s3` filesystem disk (`league/flysystem-aws-s3-v3`).
- **Search** for Laravel Scout: **Meilisearch** and **Typesense**.
- **MongoDB**, for `mongodb/laravel-mongodb`.

Each is a pinned, checksum-verified native program run by the service manager from 016, with the same Services page card, popover switch, setup-plan step and `warren service` commands.

## Non-goals

- **MariaDB.** Still no official or maintained relocatable macOS build (the MariaDB Foundation publishes none; there is no MariaDB equivalent of theseus-rs/postgresql-binaries). Projects with `DB_CONNECTION=mariadb` keep getting MySQL 8.4, which Laravel's `mariadb` driver talks to for development purposes. Revisit with containers (019).
- **A second mail catcher.** Mailpit (017) already catches SMTP and shows an inbox; MailHog is unmaintained. Nothing to add.
- **Memcached.** Laravel supports it as a cache store, but there is no maintained relocatable macOS build to pin, and Redis covers the same use. Not offered.
- **Elasticsearch, OpenSearch, Algolia.** Not Scout's bundled local engines; Algolia is a hosted service. Containers (019) can cover Elasticsearch.
- **MongoDB tools** (`mongosh`, `mongodump`). They ship separately; Warren does not install them. Laravel needs only the server and the PHP extension.
- **The PHP `mongodb` extension.** It belongs to the PHP runtime (008). The amendment to 008 builds it into Warren's PHP from 8.2.36, 8.3.37, 8.4.28 and 8.5.13.
- Public buckets, bucket policies, versioning, TLS, users other than the one Warren creates.

## App surface

- **Services page:** S3 storage, Meilisearch, Typesense and MongoDB appear under *Add a service* with their download size and source. Cards are the same as 016's; S3 storage and Meilisearch get **Open** for their web console, and services with a generated key (S3 storage, Meilisearch, Typesense) get **Copy key**. S3 storage's card lists its buckets.
- **Popover:** the existing switch per installed service. Nothing new.
- **Site setup:** the plan's service step for each (below). The "MinIO is not offered by Warren yet" waiting step from 017 is gone: those projects get the S3 storage step.
- **CLI:** `warren service install s3|meilisearch|typesense|mongodb`, `start`, `stop`, `remove`, `logs`; `warren service connection <id>` prints the endpoint, keys and console (and `--json` adds `secret` and `console`); `warren service db create s3 <bucket>` creates a bucket and `warren service db list s3` lists them.
- **Approval:** none beyond the plan's Run, as in 016: installing downloads a pinned, checksum-verified program from the source the step names, and creating a bucket or editing `.env` runs no project code.
- **MCP** (020 to 022): the same tools as 016 cover these services; `create_database` creates a bucket for S3 storage. Nothing is built here.

## Prior art

Surveyed 2026-11-30 against GitHub's release API and the vendors' download servers; every checksum below was checked against a real download.

### S3-compatible storage

| Option | Verdict |
|---|---|
| MinIO | Rejected: stopped publishing binaries in 2025 (017). |
| RustFS (Apache-2.0, very active, 1.0.7 on 2026-11-26) | Rejected for now: macOS builds are **arm64 only** (`rustfs-macos-aarch64`), no x86_64, so it cannot meet the both-architectures rule. Its SHA256SUMS file would make it easy to pin; revisit when it publishes an Intel build. |
| Garage (AGPL-3.0) | Rejected: official builds are Linux only. |
| SeaweedFS (Apache-2.0, weekly releases, darwin arm64 and amd64) | Rejected: publishes MD5 only, is a 43 to 50 MB multi-component system (master, volume, filer, S3) meant for clusters, and is heavier to run than a development store needs. |
| **Versity S3 Gateway** (Apache-2.0, backed by Versity, releases every few weeks: 1.8.0 to 1.11.0 between September and November 2026, darwin arm64 and x86_64 archives with SHA-256 in the release) | **Used**, 1.11.0. Its `posix` back end keeps each bucket as a plain folder and each object as a file, so a site's uploads are visible in Finder and backed up with the data folder. It has a built-in web console (`--webui`). One Go binary, 33 to 35 MB download. |

### Search

| Option | Verdict |
|---|---|
| **Meilisearch** (community edition MIT; the separate `-enterprise` builds are BUSL-1.1 and not used), weekly releases, official macOS `apple-silicon` and `amd64` executables with SHA-256 in the release | **Used**, 1.59.0. A bare executable, not an archive, so the service installer now accepts one (it copies it into place and marks it executable). 333 to 335 MB, the largest download here. In `development` mode it serves its search dashboard at its own address. |
| **Typesense** (GPL-3.0, official macOS arm64 and amd64 archives on dl.typesense.org) | **Used**, 30.2 (the newest release; 30.3 and 31 do not exist yet). Typesense publishes only an MD5 inside the archive, so Warren pins the SHA-256 it measured. GPL-3.0 is fine for a separate program Warren downloads and runs; Warren does not link it. |
| Elasticsearch, OpenSearch | Not offered (non-goals). |

### MongoDB

| Option | Verdict |
|---|---|
| **MongoDB Community Server** macOS archives (SSPL-1.0 for the server; Warren only downloads and runs it on the user's Mac, which the SSPL allows; the SSPL's service-provider clause concerns offering MongoDB as a service to others, which Warren does not do) | **Used**, 9.0.8 (the newest production release in MongoDB's `full.json`), SHA-256 values from MongoDB's own `full.json`. The archive's sharding router (`mongos`, 341 MB) and Compass installer are removed after unpacking. |
| FerretDB (Apache-2.0, MongoDB protocol on PostgreSQL) | Rejected: needs PostgreSQL with the DocumentDB extension, which the PostgreSQL builds Warren uses (016) do not include. |

### Creating buckets

| Option | Verdict |
|---|---|
| **The system's `curl --aws-sigv4`** (macOS ships curl 8.7) | **Used** for `CreateBucket`, `HeadBucket` and `ListBuckets`: no SigV4 code of Warren's own and no extra download. The key is passed through a `curl` config file readable only by the user and deleted after the request, so it never appears in `ps`. |
| Making a folder in the data directory | Rejected: Versity keeps the bucket's owner and ACL in extended attributes it writes in `CreateBucket`; a bare folder lacks them. |
| AWS CLI, MinIO client | Rejected: another download for three requests. |

## Behavior

**Instances, ports and data.** One instance of each, with the usual port when free and the next free one in the range otherwise, kept as in 016:

| Service | Instance | Ports | Started as |
|---|---|---|---|
| S3 storage | `s3` | S3 9000 (9002 to 9049), console 9001 (9050 to 9099) | `versitygw --port 127.0.0.1:N --webui 127.0.0.1:W --webui-gateways http://127.0.0.1:N --region us-east-1 --quiet posix <data>` |
| Meilisearch | `meilisearch` | 7700 (7701 to 7799) | `meilisearch --db-path <data>/data.ms --http-addr 127.0.0.1:N --env development --no-analytics --dump-dir … --snapshot-dir … --max-indexing-memory 1GiB` |
| Typesense | `typesense` | API 8108 (8109 to 8199), peering 8107 (8200 to 8299) | `typesense-server --data-dir <data> --api-address 127.0.0.1 --api-port N --peering-address 127.0.0.1 --peering-port P --enable-cors` |
| MongoDB | `mongodb` | 27017 (27018 to 27099) | `mongod --dbpath <data> --bind_ip 127.0.0.1 --port N --nounixsocket --wiredTigerCacheSizeGB 0.25 --setParameter diagnosticDataCollectionEnabled=false` |

Every port is bound to `127.0.0.1`. MongoDB's cache is capped at 256 MB (its default is half the Mac's memory less 1 GB) and its diagnostic data collection is off, to keep it light.

**Keys.** S3 storage (access key `warren`), Meilisearch (master key) and Typesense (API key) need a key. Warren generates 32 random hexadecimal characters at install, keeps them in the instance's data folder (`data/services/<id>/secret`, mode 0600) and in `services.json`, and hands them to the server through its environment (`ROOT_ACCESS_KEY_ID`/`ROOT_SECRET_ACCESS_KEY`, `MEILI_MASTER_KEY`, `TYPESENSE_API_KEY`), never its arguments, so `ps` does not show them. Removing a service without its data and adding it again keeps the key a site's `.env` already has. MongoDB, like 016's databases, has no authentication: it is reachable only from this Mac.

**Readiness.** The port answering, except Typesense, which opens its port seconds before it serves requests (found in testing: `/health` said `{"ok":false}` and requests got 503). It is ready when `curl -sf http://127.0.0.1:N/health` succeeds.

**Stopping (amends 015).** `launchctl bootout` returns while a server is still shutting down. Starting it again right away then failed with "Bootstrap failed: 5" and, because the old process still held the port, moved the instance to another port (found in testing with Typesense). Stopping now waits, up to the service's stop timeout plus five seconds, until launchd no longer has the job. This applies to every service. Meilisearch, Typesense and MongoDB get the databases' 30-second stop timeout; S3 storage gets 5 seconds.

**When a site wants one (amends 011 and 017).** From the project's `.env` over its example:

| Service | Evidence |
|---|---|
| S3 storage | `MINIO_*` keys; `AWS_ENDPOINT` or `AWS_URL` whose host is `localhost`, `127.0.0.1` or `minio`; or `FILESYSTEM_DISK=s3` while `AWS_ACCESS_KEY_ID` is empty, a placeholder or a well-known example value (`sail`, `minioadmin`). A real key means the cloud, and is left alone. |
| Meilisearch | `SCOUT_DRIVER=meilisearch`, or `MEILISEARCH_HOST` whose host is `localhost`, `127.0.0.1` or `meilisearch` |
| Typesense | `SCOUT_DRIVER=typesense`, or `TYPESENSE_HOST` that is `localhost`, `127.0.0.1` or `typesense` |
| MongoDB | `DB_CONNECTION=mongodb`, a `mongodb://` URL in `MONGODB_URI`, `MONGODB_URL`, `MONGO_URL`, `DB_URI` or `DB_DSN` whose host is local, or a `mongodb://` `DATABASE_URL`. `mongodb+srv://` (Atlas) is not local. |

Hosts are compared exactly after parsing the URL (scheme, user and port removed), so a hosted `https://ms-1.meilisearch.io` does not count. Laravel's untouched example (`FILESYSTEM_DISK=local`, empty `AWS_*`, `SCOUT_DRIVER=collection`) asks for nothing.

**The step.** As in 016: install if missing, start, then:

- S3 storage creates a bucket named after the site (`My_Shop` → `my-shop`; 3 to 63 lower-case letters, digits and hyphens) unless `.env`'s `AWS_BUCKET` names one the user chose; creating is safe to repeat (an existing bucket of this key counts as created). The bucket is recorded on the instance and shown on its card.
- MongoDB records a database named like 016's (`my_shop`), or the one `MONGODB_DATABASE` already names; MongoDB creates it on the site's first write.
- Meilisearch and Typesense need nothing per site; Scout creates its indexes.

The step is done when the instance is running, has the site's bucket or database (S3 storage, MongoDB), and `.env` already points at it.

**Pointing `.env` at it.** The rules of 016 (write only where the value is empty, a placeholder, the example's or a well-known default; never replace a value the user chose), with these values:

| Service | Values | Added when `.env` does not list them |
|---|---|---|
| S3 storage | `AWS_ACCESS_KEY_ID=warren`, `AWS_SECRET_ACCESS_KEY`, `AWS_DEFAULT_REGION=us-east-1`, `AWS_BUCKET`, `AWS_ENDPOINT=http://127.0.0.1:N`, `AWS_USE_PATH_STYLE_ENDPOINT=true` | `AWS_ENDPOINT`, `AWS_USE_PATH_STYLE_ENDPOINT` |
| Meilisearch | `SCOUT_DRIVER=meilisearch`, `MEILISEARCH_HOST`, `MEILISEARCH_KEY` | `MEILISEARCH_HOST`, `MEILISEARCH_KEY` |
| Typesense | `SCOUT_DRIVER=typesense`, `TYPESENSE_HOST`, `TYPESENSE_PORT`, `TYPESENSE_PROTOCOL=http`, `TYPESENSE_API_KEY` | all but `SCOUT_DRIVER` |
| MongoDB | `MONGODB_URI=mongodb://127.0.0.1:N`, `MONGODB_DATABASE` | both |

The new rule is the third column: Laravel's `.env.example` does not list `AWS_ENDPOINT` or the Scout engines' settings, and without them the S3 client talks to Amazon and Scout to nothing, so those few are appended at the end of `.env` when missing. Everything else is still written only where `.env` lists it. `SCOUT_DRIVER` is replaced only from `null`, `collection` or `database`, so a site that wants both engines keeps the first one it was given.

**Weight.** Nothing runs at login or idle. Measured running on an M-series Mac: Meilisearch about 87 MB, Typesense about 79 MB, MongoDB about 100 MB (with the 256 MB cache cap), Versity Gateway about 35 MB. Programs on disk: S3 storage 67 MB, Meilisearch 333 MB, Typesense 125 MB, MongoDB 377 MB (after removing `mongos`).

## Acceptance criteria

Checked means verified; how is in each line. Real runs used the CLI on a scratch `WARREN_HOME` with real launchd jobs (2026-11-30, arm64). The x86_64 pins were checked by downloading those archives and comparing SHA-256 values, not by running them.

1. [x] Every new release is pinned by SHA-256 for both architectures, and the pins match real downloads: `ServiceTests.everyReleaseIsPinnedForBothArchitectures`; all eight archives downloaded and hashed; Meilisearch, MongoDB and Versity values equal the ones their publishers list.
2. [x] S3 storage installs, starts on loopback only (`lsof`: `127.0.0.1:9000` and `127.0.0.1:9001`), creates a bucket (twice, safely), rejects an invalid bucket name, lists buckets, stores and returns an object with a signed request, refuses an unsigned one (403), and its console answers (HTTP 200).
3. [x] Meilisearch installs, starts on `127.0.0.1:7700` only, refuses requests without the key (401), indexes and finds a document with it, serves its dashboard (HTTP 200), and its key is not in `ps`.
4. [x] Typesense installs, starts on `127.0.0.1` only (API and peering ports), is reported ready only when `/health` is ok, refuses requests without the key (401), and creates, indexes and searches a collection with it.
5. [x] MongoDB installs (without `mongos`), starts on `127.0.0.1:27017` only, and answers a `hello` command over the wire protocol (a short script; `mongosh` is not installed).
6. [x] Stopping each leaves no listener (`lsof` empty), and stop then start right away works (Typesense, which first exposed the race).
7. [x] Each detection rule produces its step with its evidence, and cloud settings or Laravel's untouched example produce none (`SetupPlanTests.eachServiceHintProducesItsStepWithEvidence`). A project with MinIO settings gets the S3 storage step instead of waiting (`ServiceTests.minioSettingsGetTheS3StorageStep`).
8. [x] `.env` gets the values above, the missing endpoint settings are appended, a second run changes nothing, and a bucket the user named is kept (`ServiceTests.missingEndpointSettingsAreAddedAndChosenValuesKept`, `pointingASiteAtTheNewServices`).
9. [x] A generated key survives removing the service without its data, and its file is readable only by the user (`ServiceTests.aGeneratedKeySurvivesRemovingTheServiceWithoutItsData`).
10. [x] A real Laravel app stores a file on its `s3` disk and searches with Scout against these servers: a Laravel 12 app made by `warren site new laravel` on the scratch home, with `league/flysystem-aws-s3-v3`, `laravel/scout`, `meilisearch/meilisearch-php` and `typesense/typesense-php` added. With `FILESYSTEM_DISK=s3` and `SCOUT_DRIVER=meilisearch`, `warren site setup` planned and ran *Start S3 storage* (bucket `lara`) and *Start Meilisearch*, and appended `AWS_ENDPOINT`, `AWS_USE_PATH_STYLE_ENDPOINT`, `MEILISEARCH_HOST` and `MEILISEARCH_KEY`. Then `Storage::put`/`get`/`files` worked (the file appeared in the bucket's folder) and `User::search("warren")` found the new user. Switched to `SCOUT_DRIVER=typesense`, the setup ran *Start Typesense*, wrote the `TYPESENSE_*` values, and the same search worked through Typesense. MongoDB from Laravel was checked once 008's amendment added the extension. With PHP 8.5.13 and `mongodb/laravel-mongodb` 5.12.2, the setup ran *Start MongoDB* and wrote `MONGODB_URI` and `MONGODB_DATABASE=lara`. A document was then inserted and found by a query, and the `lara` database appeared on the server.
11. [ ] The Services page shows the new cards with **Open** and **Copy key**. Built; **not seen in the running app** (the maintainer's own Warren must be the only copy running).

## Test plan

Unit tests in `ServiceTests` and `SetupPlanTests`. Real servers through `warren service` on a scratch `WARREN_HOME` (criteria 2 to 6). Manual, in the app: add each service from the Services page, open the S3 console and Meilisearch's dashboard and sign in with **Copy key**, and set up a Laravel site that uses the `s3` disk and Scout.

## Rollout

Nothing to publish: every program comes from its upstream release. A new version is a reviewed change to `ServiceCatalog` (version, URLs and SHA-256 values); `everyReleaseIsPinnedForBothArchitectures` fails while a pin is missing.

## Open questions

- RustFS, once it publishes a macOS x86_64 build, could replace Versity Gateway if it proves lighter; the instance id `s3` and the `.env` values would not change.
