# Laravel with Warren

Everything a Laravel app needs locally, from Warren alone. Specs: [008](../specs/008-php-runtime.md) (PHP), [015](../specs/015-process-manager-and-service-driver.md) (PHP-FPM), [016](../specs/016-postgresql-and-mysql.md) and [017](../specs/017-redis-and-mailpit.md) (services), [046](../specs/046-laravel-stack.md) (processes).

## Add and set up

Add the folder (or create one with *New project → Laravel*, or clone it). The setup plan installs the PHP the project asks for, Composer packages, Node and front-end packages, creates `.env` and the app key, installs and starts the database, Redis and Mailpit the `.env` asks for, points `.env` at them, and runs the migrations. It asks before running anything from the project.

## Run

**Start** serves the app through PHP-FPM at `https://<site>.test` and starts its processes:

| Process | Command | On when |
|---|---|---|
| Vite | `npm run dev -- --host 127.0.0.1` | the project uses Vite |
| Queue worker | `php artisan queue:listen --tries=1` (Horizon if installed) | `QUEUE_CONNECTION` is not `sync` |
| Scheduler | `php artisan schedule:work` | the app defines scheduled tasks |
| Reverb | `php artisan reverb:start` | `laravel/reverb` is installed |

Each has a switch and a log on the site's page. Vite serves over HTTPS with a certificate from Warren's local authority, so hot reload works on the `https://` page in every browser. Reverb is reached at `wss://<site>.test`.

Add your own in `.warren.toml`, or switch a detected one off:

```toml
[processes]
vite = ""                              # off
pulse = "php artisan pulse:check"      # your own
```

## Mail

With Mailpit, mail the app sends lands in its inbox (Services → Mailpit → Open), never with anyone.

## CLI

```sh
warren site setup shop --yes
warren site start shop
warren site processes shop
warren site process shop schedule on
warren site logs shop queue
```
