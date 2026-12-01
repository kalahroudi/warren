# 017 · Redis and Mailpit

Status: Implemented, pending the in-app checks · Phase 4 · Depends on: 015, 016 · Amends: 011 (when Redis counts as wanted)

Delivered in one PR with 016; it reuses 016's service manager, catalog, Services page, plan step and CLI unchanged.

## Goal

A project that uses Redis for its cache, queue or sessions, or sends mail through SMTP during development, gets a local Redis and a mail catcher with the same one click as a database. Mail the site sends lands in Mailpit's inbox in the browser instead of reaching anyone.

## Non-goals

- **MinIO.** Its project stopped publishing binaries in 2025, so there is no maintained archive to pin. A site that wants it keeps a waiting step ("MinIO is not offered by Warren yet"). An S3-compatible store can come back through the catalog (018) or containers (019).
- Redis modules, clustering, TLS. Persistence uses Redis's defaults.
- Sending real mail.

## App surface

Same as 016: Services page cards (Mailpit's card has **Open** for its inbox), Add a service, the popover switch, the plan step, the CLI (`warren service install redis|mailpit`). Nothing new.

## Prior art

Surveyed 2026-11-30.

| Option | Verdict |
|---|---|
| Redis's own binaries | None for macOS. Redis 8 is also under AGPL/RSAL/SSPL. |
| **Valkey** (BSD-3-Clause, the Linux Foundation's Redis fork, protocol-compatible, used by phpredis, Predis and every Redis client unchanged) | **Used**, built from the release tarball (SHA-256 pinned) by `.github/workflows/services-build.yml` on GitHub's macOS runners for arm64 and x86_64, with no TLS and the system allocator so it links only to system libraries, smoke-tested (`PING`), and published as a pre-release of this repository like PHP (008). The app pins the archives' SHA-256. |
| Homebrew bottles, conda packages | Rejected: tied to their prefix or a package manager. |
| Building on the user's Mac | Rejected: needs a compiler, which breaks "no manual steps". |
| **Mailpit** (MIT, active, official darwin arm64 and amd64 archives, SHA-256 in the GitHub release) | **Used**, 1.33.0, 11 MB download. |
| MailHog | Rejected: unmaintained since 2020. |

## Behavior

**Redis.** Instance `redis`, port 6379 or the next free one in 6380 to 6399, `valkey-server --bind 127.0.0.1 --port N --dir <data> --protected-mode yes`, ready when the port answers. `.env`: `REDIS_HOST`, `REDIS_PORT`, `REDIS_URL` under 016's rules.

**When Redis is wanted (amends 011).** Laravel's example file lists `REDIS_HOST` even when nothing uses Redis, so `REDIS_HOST` alone no longer counts. A driver set to `redis` (`CACHE_STORE`, `CACHE_DRIVER`, `QUEUE_CONNECTION`, `SESSION_DRIVER`, `BROADCAST_DRIVER`) or a `REDIS_URL` does. The project's `.env` is read over its example, so changing a driver to `redis` adds the step.

**Mailpit.** Instance `mailpit`, SMTP on 1025 (or 1026 to 1099) and the inbox on 8025 (or 8026 to 8099), both on loopback, messages kept in `data/services/mailpit/data/mailpit.db`. Ready when the inbox answers. `.env`: `MAIL_MAILER=smtp`, `MAIL_HOST`, `MAIL_PORT`, `MAIL_SCHEME` under 016's rules (`log` and `array` mailers count as defaults, so a site already set to `smtp` with a real host is left alone; and the step only exists when `MAIL_HOST` is local).

**Weight.** Idle: nothing. Running: Valkey a few MB, Mailpit about 20 MB. Programs: about 2 MB and 26 MB.

## Acceptance criteria

1. [x] Redis installs from the pinned release and runs on loopback: the `services-build` workflow built and smoke-tested both architectures and published `valkey-9.0.8` (approved by the maintainer); `warren service install redis` verified the pinned SHA-256, started it on `127.0.0.1:6379` (`lsof`), and `valkey-cli ping` answered `PONG`. A Laravel queue job on it was **not** run.
2. [x] Mailpit installs, starts, and its inbox answers on `127.0.0.1:8025` (HTTP 200); SMTP and the inbox listen on loopback only (`lsof`).
3. [x] A Laravel site with `QUEUE_CONNECTION=redis` and `MAIL_MAILER=smtp` gets Redis and Mailpit steps; Mailpit's step started it and set `MAIL_PORT` and `MAIL_SCHEME` in `.env` (`warren site setup`, real run). Mail actually arriving in the inbox from Laravel was **not** tried.
4. [x] A Laravel example that only lists `REDIS_HOST` does not ask for Redis (`ServiceTests.redisIsWantedOnlyWhenADriverUsesIt`).
5. [x] A site that wants MinIO gets a waiting step that says why (`ServiceTests.aServiceWarrenDoesNotOfferWaits`).

## Test plan

Unit tests in `ServiceTests` and `SetupPlanTests`. The Valkey workflow builds and smoke-tests both architectures on GitHub. Manual: install Redis from the Services page once published, run a Laravel queue job against it, send a mail and see it in Mailpit.

## Rollout

The release `valkey-9.0.8` was published by this PR's `publish` run and its SHA-256 values are pinned in `ServiceCatalog`. A new Valkey version means bumping `VALKEY_VERSION` and its source checksum in the workflow, running it (`workflow_dispatch`), and pinning the new values; `everyReleaseIsPinnedForBothArchitectures` fails while a pin is missing. The workflow never replaces an asset already in the release: a re-run of a labeled pull request once overwrote both archives with a fresh, non-identical build and broke the pinned SHA-256 ("checksum mismatch" on install); the pins were updated to the published archives.

## Open questions

None. Valkey instead of Redis and dropping MinIO are decided above for the reasons given.
