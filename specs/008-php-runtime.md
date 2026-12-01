# 008 · PHP runtime with FPM and Composer

Status: Implemented, pending the PHP menu and cancel checks · Phase 2 · Depends on: 004, 007

## Goal

A PHP site gets a working PHP without the user installing anything. Warren reads which PHP a project asks for, downloads that version into its own folder, and gives the site everything it needs to run: `php`, `php-fpm` (so Caddy can serve it, spec 015) and Composer. The user sees installed PHP versions on the Runtimes page next to Node and Bun, adds or removes versions, and sees their size. Composer downloads share the Warren package cache from 007.

## Non-goals

- Starting `php-fpm` or wiring it to Caddy (spec 015 supervises processes; this spec answers "which binary, which version, which environment").
- Detecting that a folder is a Laravel, WordPress or Symfony project and choosing its start command (spec 010).
- Per-site `php.ini` editing in the UI and Xdebug (later; the design leaves room, see Behavior).
- Changing the user's shell or touching a Homebrew, MAMP or Valet PHP.
- Building PHP ourselves (see Prior art and open question 1).

## App surface

- **Runtimes page**: a PHP card beside Node and Bun, the same way: installed versions with size and the sites using each, a Remove action that names those sites, and an "Install a version" menu (latest patch of each supported minor first). Progress shows in the card, and the install can be cancelled.
- **Composer** is shown as a line on the PHP card ("Composer 2.10.3") and installed together with the first PHP. It is not a separate runtime to manage.
- **Per-site need** on the site's page and grid row: "PHP 8.3 (installed)" or "PHP 8.3 (not installed). Install", one click, no password.
- **Packages cache** card (from 007) now also counts Composer's cache.
- **Setup wizard and popover** unchanged.
- **CLI** (additional): the `warren runtime` commands from 007 accept `php`: `list`, `available php`, `install php@8.3`, `remove php@8.3.12`, `which php`, `env <site>`; plus `warren runtime composer <site> -- <args>` to run Composer with the site's PHP. All with `--json` where 007 has it.
- **MCP** (specs 020 to 022): the same `list_runtimes` (read) and `install_runtime` / `remove_runtime` (approval) tools; PHP needs no new tools.

## Prior art

Surveyed 2026-10-16.

| Option | Verdict |
|---|---|
| **static-php-cli** (MIT, active: last push the day of this survey). Its public builds at `dl.static-php.dev` were surveyed first: self-contained `php` and `php-fpm` binaries for macOS arm64 and Intel, every maintained minor (8.0 to 8.5), kept at the latest patch. Measured: a `cli` or `fpm` archive is 14 MB to download and 41 MB unpacked (`common` set) or 35 MB and 97 MB (`bulk` set); no dylibs, no Homebrew; `php-fpm -v` and `php composer.phar` ran from a throwaway folder. But neither public set has every extension (below). | **Used as the build tool.** Warren's `php-build` workflow builds its own set and publishes it as releases of this repository (pre-releases, so they never count as the app's latest release); the app downloads those, pinned by SHA-256, like Caddy. |
| mise `php` (builds from source with `php-build`) | Rejected. Needs a compiler, autoconf, bison and many libraries; a first install takes many minutes and fails on missing build dependencies, which breaks "no manual steps". |
| Homebrew `php` and `shivammathur/php` bottles | Rejected. Bottles are not relocatable: they expect `/opt/homebrew` and dozens of dependent formulae, and using Homebrew would make Warren need it. |
| Laravel Herd-style bundled builds, MAMP, XAMPP | Rejected. Not redistributable as a library; or heavy GUI bundles. |
| Docker `php` images | Rejected for the default path: containers are an optional driver (019). |
| Composer's own phar from `getcomposer.org` | **Used**, pinned by SHA-256, run by Warren's PHP. Composer is not reimplemented and updates by a reviewed pin change. |

Facts found that shape the design:

- The static builds publish no checksum files. Warren pins the hash of each archive it offers, so the offered list is a reviewed table, not a live index. That is the same trust model as Caddy and CoreDNS, and it means a compromised download host cannot change what Warren runs.
- A static `php` looks for its ini in `/usr/local/etc/php` and finds none. Warren passes its own ini folder (`PHPRC` and `PHP_INI_SCAN_DIR`) so nothing outside `~/.warren` is read.
- Neither published set has every extension. `common` has `pdo_sqlite`, `pdo_pgsql`, `pgsql`, `gd`, `zip`, `redis`, `mbstring`, `curl` but not `mysqli`, `intl`, `opcache` or `sodium`. `bulk` has `mysqli`, `intl`, `opcache`, `sodium`, `imagick`, `apcu` but not `pdo_sqlite` or `pdo_pgsql`. Laravel's default (SQLite via PDO) and WordPress (`mysqli`) need opposite sets, so neither build alone covers the popular stacks. See open question 1.

## Behavior

**Offered versions.** A table in `PHPRelease.offered` lists, for each supported minor (8.2 to 8.5), the pinned patch version and a SHA-256 for the arm64 and Intel archives. Each archive holds `bin/php` and `bin/php-fpm`. Older lines can be added by a reviewed change. Updating a patch version is a reviewed change that Warren ships in a normal app update; the user does nothing.

**Install.** Installing `php@8.3` downloads the archive, verifies its hash (a wrong hash deletes the download and fails), and unpacks to `data/php/<version>/bin/{php,php-fpm}`. Composer is downloaded once to `data/php/composer/<version>/composer.phar`, hash-verified. Installing a version already present does nothing; a cancelled or failed install leaves nothing listed (the folder is built in a temporary name and renamed last).

**Which version a site wants.** In order, extending 007:

1. `[runtime]` in `.warren.toml` (`php = "8.3"`).
2. `.php-version` and `.tool-versions` (`php 8.3.12`), read by Warren.
3. `composer.json`: `require.php` as a range (`^8.2`, `>=8.1 <8.4`, `8.2.*`), using the `VersionRange` matcher from 007 extended with `.*`; and `config.platform.php` when present (it wins, as Composer treats it as the target). Warren picks the newest installed minor that satisfies it, otherwise offers the newest offered minor that does. When `composer.lock` exists, the `require.php` of every locked package (`packages` and `packages-dev`) narrows that range too, because `composer install` refuses a PHP any of them excludes (for example Laravel Nova 4 locks `inertiajs/inertia-laravel` 1.3.4, which stops at PHP 8.4, while `composer.json` says `^8.2`). The plan step then says which locked packages hold back the newer PHP. Version files and `.warren.toml` are taken as written and are not narrowed.
4. Nothing: no PHP requirement, nothing installed.

**Running a site.** `RuntimeManager.environment(for:)` (007) gains PHP: `PATH` gets the version's `bin` and Composer's wrapper folder first; `PHPRC` and `PHP_INI_SCAN_DIR` point at `config/php/<minor>/`; `COMPOSER_HOME` and `COMPOSER_CACHE_DIR` point under `cache/packages` and `config/composer`, so nothing is written to `~/.composer`. `composer` on that `PATH` is a two-line wrapper script that runs `php composer.phar`.

**ini.** Warren writes a default `php.ini` on first use per minor (sensible development values: `memory_limit=512M`, `display_errors=On`, `error_reporting=E_ALL`, `date.timezone` from the system, `opcache` settings where the build has it, `short_open_tag=Off`) and never overwrites it, so a user edit survives updates. A `conf.d` folder next to it is scanned for additions (the hook for later per-site settings and Xdebug).

*Short open tags.* The static builds compile in PHP's default `short_open_tag = On`, so a template whose first line is `<?xml version="1.0"?>` (a Laravel Blade SAML metadata view, an RSS feed) fails with `syntax error, unexpected identifier "version"`. Warren's defaults turn it off, as `php.ini-development` and `php.ini-production` do. Because `php.ini` is written once, a minor set up by an older Warren gets newer defaults from a Warren-owned `conf.d/00-warren-defaults.ini` holding only the defaults its `php.ini` does not set (commented lines do not count). Warren refreshes that file when PHP is installed and whenever it builds a site's PHP environment (site start, setup, Composer, the scratchpad); it is rewritten only when its text changes and removed when `php.ini` sets everything. The `00-` prefix loads it before the user's own `conf.d` files, so theirs win. No other file is written or changed.

**Removal.** Deleting the version's folder. A version used by a registered site needs confirmation that names those sites. Composer stays until the last PHP is removed.

**Footprint.** Idle: nothing runs. Disk per PHP version: measured 134 MB unpacked (cli plus fpm). Composer is about 3 MB. Nothing downloads until a site needs it or the user asks.

## Acceptance criteria

Checked means verified. How is in each line.

- [x] 1. Installing PHP verifies the archive's SHA-256; a wrong hash deletes the download and fails (`PHPTests`, fake download). The real pinned downloads verify in `PHPIntegrationTests`.
- [x] 2. The needed version resolves from `.warren.toml`, then `.php-version` / `.tool-versions`, then `composer.json` (`config.platform.php` before `require.php`), including Composer's range forms (`PHPTests`). A `composer.json` range is narrowed by the PHP limits of the packages in `composer.lock` (`PHPTests.lockedPackagesNarrowTheComposerRange`; checked on a Laravel 12 + Nova 4 project: Warren now picks the installed PHP 8.2.34 over 8.5.11, or offers 8.4 when neither is installed, and the plan step names `inertiajs/inertia-laravel`).
- [x] 3. `php`, `php-fpm` and `composer` run from the install and a fake `HOME` stays empty (`PHPIntegrationTests` against the real published PHP 8.5.11: `php -m`, `php-fpm -t` with Warren's ini, `composer install`; no `.composer`, `.config/composer` or `.cache/composer` in the fake home).
- [x] 4. A cancelled or failed install lists nothing as installed (`PHPTests`: cancel mid-download, wrong hash, no hidden folder left). Cancelling in the UI was not exercised.
- [x] 5. `environment(for:)` for a PHP site has PHP and Composer first on `PATH` and the ini and Composer variables set (`PHPTests`; also `warren runtime env` on a real site).
- [ ] 6. The Runtimes page shows PHP versions with sizes and using sites; Install, Cancel and Remove work from it. Verified in the running app: the PHP card listed 8.3.35, "used by lara", 134.7 MB. Not exercised: the Install menu items for PHP, Cancel, and Remove (Remove and Cancel share their code with Node and Bun, verified in 007).
- [x] 7. The site's page shows "PHP 8.3, Installed 8.3.35" or "Not installed", and its Install button installs it (running app: removed PHP with the CLI, the card turned to "Not installed", clicked Install, watched "Downloading PHP 8.3.35", the version appeared in `warren runtime list`).
- [x] 8. `composer install` succeeds with Warren's PHP and writes its cache under `cache/packages` (`PHPIntegrationTests`, installing `psr/log`). The fixture has no lockfile, so Composer resolved it fresh.
- [x] 9. A user-edited `php.ini` is not overwritten by a later install (`PHPTests.aUserEditedIniSurvivesAnotherInstall`).
- [x] 10. The extension set covers `pdo_sqlite`, `pdo_mysql`, `pdo_pgsql`, `mysqli`, `intl`, `opcache`, `sodium`, `mbstring` and `gd`, checked with `php -m` in `PHPIntegrationTests`. The workflow also fails a build that lacks any extension in its list.
- [x] 11. Warren's PHP has `short_open_tag` off: a new `php.ini` sets it (`PHPTests.aNewIniTurnsShortOpenTagsOff`); a `php.ini` from an older Warren gets it from `conf.d/00-warren-defaults.ini` without touching the user's `php.ini` or their own `conf.d` files, the file is not rewritten when unchanged, and it goes away once `php.ini` sets the value (`PHPTests.anOlderIniGetsShortOpenTagsOffFromConfD`). On a fresh install of the real PHP 8.5.11, `ini_get('short_open_tag')` is off and `php -l` accepts a file starting with `<?xml` (`PHPIntegrationTests`); the same file fails to parse with that build's compiled defaults (`php -n`).
- [x] 11. `just check` passes (150 tests). `WARREN_DEMO=1` was not run again for this spec.
- [x] 12. The build includes `mongodb` (amendment below). The workflow's published builds of all eight minor and architecture cells passed its extension check, which now lists `mongodb`. `WARREN_INTEGRATION=1 swift test --filter PHPIntegrationTests` passed with a real download of 8.5.13 pinned by SHA-256. `php --ri mongodb` reports extension 2.5.9 with bundled libmongoc 2.5.10. A Laravel app with `mongodb/laravel-mongodb` 5.12.2 inserted and queried a document on Warren's MongoDB service (048). The x86_64 builds were checked in CI, not run on this Mac.

## Test plan

- **Unit**: release table shape and hashes present for both architectures; `composer.json` and `.php-version` resolution; range matching for Composer forms; environment building; ini creation without overwrite; Warren defaults (`short_open_tag`) in a new `php.ini` and in `conf.d` for an older one; install failure paths with a fake downloader.
- **Integration, real downloads** (`WARREN_INTEGRATION=1`, off in CI because of the size): install the newest PHP, run `php -m`, `php-fpm -t` against Warren's ini, run Composer on a fixture project, fake `HOME` stays empty, `short_open_tag` is off and a file starting with `<?xml` parses.
- **Manual in the running app** (6, 7): install from the Sites card and from the Runtimes menu, cancel, remove an in-use version, relaunch.

## Rollout

New state under `data/php`, `data/composer`, `config/php`, `config/composer`. The offered table pins PHP 8.2.36, 8.3.37, 8.4.28 and 8.5.13 (published by the `PHP build` run of 2026-11-30, with `mongodb`); moving to a newer patch means running the `PHP build` workflow and updating the table in a reviewed change. Nothing migrates, nothing needs steps on update: a `php.ini` from before `short_open_tag = Off` gets it from `conf.d/00-warren-defaults.ini` the next time PHP is installed or a site runs, and a user's own `conf.d/short-open-tag.ini` with the same value keeps working. Deleting `~/.warren` removes everything.

## Amendment: the `mongodb` extension (2026-11-30)

Spec 048 runs MongoDB as a Warren service, and Laravel reaches it through `mongodb/laravel-mongodb`, which needs PHP's `mongodb` extension. A static PHP cannot load an extension later (as with Xdebug, open question 4), so it is compiled in: `mongodb` joins the workflow's extension list.

- **Prior art.** static-php-cli 2.8.5, the version the workflow pins, supports `mongodb` on macOS. It builds MongoDB's own driver (mongodb/mongo-php-driver, Apache-2.0, the latest stable release) against the OpenSSL, zlib and ICU already in the build. PECL and `pie` are not options, because a static binary loads no shared extensions.
- **Versions.** The rebuild takes each minor's newest patch: 8.2.36, 8.3.37, 8.4.28 and 8.5.13, all released 19 Nov 2026. These replace the pins in `PHPRelease.offered`. Installed older patches stay installed; a new install gets the new patch.
- **Never replacing a published archive.** Released apps pin each archive's SHA-256, so the workflow's publish step now fails if the asset name is already in its release. A rebuild without a new PHP patch has to wait for one.
- **Weight.** About 1 MB more per download (48 to 50 MB, up from 48).

## Open questions

Decided with the reviewer when approving.

1. **Which extension set?** Warren builds its own with static-php-cli (`.github/workflows/php-build.yml`), so one set covers Laravel's SQLite, WordPress's `mysqli` and `intl`, and (since the amendment above) `mongodb`. imagick is not included.
2. **Which minors?** 8.2 to 8.5. Older lines can be added by a reviewed change.
3. **Composer** installs with the first PHP.
4. **Xdebug** is out of scope. A static build cannot load it; a later spec can add it to the custom build.
