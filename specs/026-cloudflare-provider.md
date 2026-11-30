# 026 · Cloudflare provider: quick links and your own domain (self-hosted mode)

Status: Implemented; the account mode is pending a run against a real Cloudflare account · Phase 6 · Depends on: 023, 005, 015, 043

## Goal

A site is shared through Cloudflare in one of two ways, both set up from the site's page:

1. **Quick link**: no account. One click gives a random `https://….trycloudflare.com` link.
2. **Your domain**: the user's own Cloudflare account. The site gets a name such as `shop.example.com` on one of their domains, optionally behind **Cloudflare Access** so only listed people (or everyone at an email domain) can open it after signing in with a one-time code.

All the setup (the tunnel, DNS, ingress, Access) is done by Warren per site. The user's one manual step is creating an API token in the Cloudflare dashboard, which Warren opens pre-filled.

## Non-goals

- The **hosted** mode through the Warren API and a shared Warren domain. That is 025.
- Sharing anything but HTTP(S) sites; TCP services through Cloudflare.
- Cloudflare login methods other than Access's one-time PIN (identity providers are configured by the user in Zero Trust if they want them).
- Buying or adding domains to Cloudflare, or creating a Zero Trust organization for the user.
- Logging in with `cloudflared tunnel login` (cert.pem). Warren uses an API token instead, so it can also manage DNS and Access.

## App surface

- **Share sheet** (023): two cards, *Cloudflare · quick link* ("No account") and *Cloudflare · your domain* ("Your account").
  - Quick link: *Who can open it* says "Anyone with the link"; Share, confirm, done.
  - Your domain, not connected: **Connect Cloudflare…** opens a one-time sheet: the four permissions in words, **Open Cloudflare to create the token** (the dashboard's token form, pre-filled), a secure field to paste the token, **Check token**, an account picker when the token sees several accounts, **Connect**. The token goes to the Keychain.
  - Your domain, connected: a name field and a domain picker (default `<site-id>.<first domain>`), **Protect with Cloudflare Access** with a field for addresses and `@domains`, the connected account and **Disconnect**.
  - Status: *Connecting…*, *Tunnel connected* with the link, Copy and Open, or the plain cause (for example a name that already has a DNS record Warren did not create, or Zero Trust not set up, with the dashboard link).
- **cloudflared** is installed by Warren the first time a site is shared, without a separate step.
- **CLI** (additional): `warren share quick <id> [--yes]`, `warren share domain <id> --host <name> [--access-email a@b]... [--access-domain example.com]... [--yes]`, `warren share stop <id>`, `warren share status [id] [--json]`, `warren share cloudflare connect [--account <id or name>]` (token from standard input or a no-echo prompt), `warren share cloudflare status`, `warren share cloudflare disconnect`. Sharing asks for confirmation unless `--yes`.
- **MCP** (020 to 022, not built): `share_site` (with `kind`, `hostname`, `access`) and `unshare_site` are write tools needing approval every time. `connect_cloudflare` is not offered to agents: the token is pasted by the user.

## Prior art

Surveyed 2026-11-30.

| Option | Verdict |
|---|---|
| **cloudflared** (Apache-2.0, Cloudflare's own connector; signed darwin arm64 and amd64 builds on GitHub releases) | **Used**, pinned at **2026.11.0** (released 2026-11-12) by SHA-256 in `ToolRelease.cloudflared`; both digests were checked against downloads. Installed by `ToolInstaller` on first share. It is the only supported way to run a Cloudflare Tunnel, handles reconnects and QUIC/HTTP2 fallback, and supports quick tunnels, `--token-file` and remotely managed config. About 40 MB on disk, one process per running tunnel. |
| **Quick tunnels** (`cloudflared tunnel --url`, `trycloudflare.com`) | **Used** for the no-account mode. Free, no account, random name; Cloudflare states no uptime guarantee, which suits previews. The URL is read from cloudflared's log (the boxed line); the share is live once the log says "Registered tunnel connection". |
| **Remotely managed named tunnel** (`POST /accounts/{id}/cfd_tunnel` with `config_src: cloudflare`, `GET …/token`, `PUT …/configurations`) | **Used** for your-domain mode: one tunnel per Mac (`warren-<mac name>`), its ingress set by the API, so cloudflared needs only the tunnel token (`tunnel run --token-file`, supported by 2026.11.0). No credentials JSON or cert.pem on disk. |
| Locally managed tunnel (`cloudflared tunnel login`, `config.yml`, `tunnel route dns`) | Rejected: needs a browser login that yields an account-wide cert.pem, cannot manage Access, and keeps config files Warren would have to sync. |
| **Cloudflare DNS API** (proxied CNAME to `<tunnel-id>.cfargotunnel.com`) | **Used.** Records Warren creates carry the comment "Created by Warren for a shared local site". |
| **Cloudflare Access API** (self-hosted application with an inline allow policy: `email` and `email_domain` rules) | **Used** for "Protect with Cloudflare Access". One-time PIN is available on every Zero Trust organization by default. |
| Cloudflare's official SDKs (Go, TypeScript, Python) | Rejected: no Swift SDK; the eleven REST calls Warren makes fit in one small client (`CloudflareAPI`, about 300 lines with errors and paging) over `URLSession`. |
| Other tunnels (ngrok, localtunnel, bore, frp) | Out of scope for this spec (Cloudflare was chosen in the roadmap); Tailscale is 024. |
| **Keychain** (Security framework generic password) for the API token | **Used.** Service `dev.warren.cloudflare`, account `api-token`, accessible after first unlock on this device only. Never in a file, a log or a command line. |
| Pre-filled token link | **Used**: `https://dash.cloudflare.com/?to=/:account/api-tokens&permissionGroupKeys=[…]&name=Warren sharing`, per Cloudflare's "account-owned token template" docs. Short keys `access`/`edit`, `dns`/`edit`, `zone`/`read`. Cloudflare Tunnel has no short key, so it is named by its permission group id `c07321b023e944ff818fec44d8203567` ("Cloudflare Tunnel Write"); that id is from community sources, not Cloudflare's docs, and the dashboard drops unmatched entries silently, so the sheet also lists the four permissions in words. **Not verified against the live dashboard.** |

## Behavior

**Quick link.** `CloudflareQuickShare` runs one launchd job per site, `dev.warren.share.<id>` (plist `run/share-<id>.plist`, log `logs/share-<id>.log`):

```
cloudflared tunnel --config ~/Warren/run/cloudflared.yml --no-autoupdate --metrics 127.0.0.1:0 \
  --url http://127.0.0.1:<sharePort>
```

`cloudflared.yml` is Warren's own (`no-autoupdate: true`), so a `~/.cloudflared/config.yml` the user keeps for other tunnels does not change what Warren runs (cloudflared refuses a quick tunnel when it finds one). Metrics go to a free port so several tunnels can run. Share waits up to 45 seconds for the URL and a registered connection; if cloudflared exits, the last `ERR` line is the cause. The link changes each time sharing starts; Warren says so in the sheet.

**Connecting an account.** `CloudflareConnection`:

1. Verify the token: `GET /user/tokens/verify`; if Cloudflare rejects it there (an account-owned token), `GET /accounts` and `GET /accounts/{id}/tokens/verify`. Anything else is "Cloudflare did not accept the API token".
2. List accounts (`GET /accounts`, paged). One is picked automatically; several ask.
3. Find the tunnel `warren-<this Mac's name>` (`GET /accounts/{id}/cfd_tunnel?name=…&is_deleted=false`) or create it (`POST …/cfd_tunnel`, `config_src: cloudflare`). Connecting again reuses it.
4. Save the token in the Keychain and `config/cloudflare.json` (account id and name, tunnel id and name). Nothing else.

**Sharing on a name.** `CloudflareDomainShare.share`, in order:

1. The name is a lowercase DNS name in a zone of the account (the app builds it from a label and the picked zone; the CLI finds the zone by the longest matching suffix).
2. DNS (`GET /zones/{zone}/dns_records?name=…`): a CNAME already pointing at the tunnel is used as it is (owned by Warren only if Warren created it, by id or comment); **any other record means the name is taken**, and Warren stops with "… already has a DNS record (A 192.0.2.1) that Warren did not create. Pick another name, or remove that record in Cloudflare first." Otherwise Warren creates a proxied CNAME to `<tunnel-id>.cfargotunnel.com`.
3. Ingress (`PUT …/cfd_tunnel/{id}/configurations`): one rule per domain-shared site, `hostname` → `http://127.0.0.1:<sharePort>`, sorted, then `http_status:404`.
4. Access: with people listed, create (or update) a self-hosted application on the name with one allow policy (`email` and `email_domain` rules), session 24 hours. With nobody listed, an application Warren created earlier is deleted. If Access fails (typically Zero Trust is not set up), the cause links to `https://one.dash.cloudflare.com/`.
5. The connector: if `dev.warren.tunnel` is not running, fetch the tunnel token (`GET …/token`), write it to `run/tunnel.token` (mode 0600, run folder 0700), and start `cloudflared tunnel … run --token-file run/tunnel.token`. Wait up to 45 seconds for a registered connection.

If anything after step 2 fails, a DNS record created in step 2 is deleted again. The record's ids (DNS record, Access app) are kept in `config/shares.json`.

**Unsharing a name** puts the ingress without it, deletes the DNS record and Access app Warren created (a 404 counts as done), and when no domain share is left, stops `dev.warren.tunnel` and deletes the token file.

**Disconnecting** stops every domain share (as above), tries to delete the tunnel from the account (Cloudflare refuses while connections linger; then it stays, unused), and removes the Keychain item and `cloudflare.json`. Quick links are unaffected.

**Status** is read from launchd and the job's log only: live when the job runs and the log has a registered connection; failed with the last error when the job has exited; *failed: tunnel not running* when the plist is gone (for example after a restart of the Mac: shares are not started at login, like sites in 015). Sharing again brings it back.

**Security.**

- Sharing is always confirmed with who can reach the site.
- The API token is only in the Keychain; the tunnel token only in a 0600 file while a domain share is on. Neither is logged; cloudflared runs at `info` level, which does not log headers.
- Warren never overwrites or deletes a DNS record it did not create.
- Requests from the tunnel reach only the share port, which serves only that site.

**Footprint.** cloudflared is downloaded on first share (about 20 MB compressed, 40 MB on disk). Each quick link costs one cloudflared process (about 30 MB resident); all domain shares share one. Nothing runs when nothing is shared.

## Acceptance criteria

Checked means verified. How is in each line.

1. [x] `ToolRelease.cloudflared` pins 2026.11.0 for arm64 and amd64 by SHA-256; both digests match GitHub's and a download (`shasum -a 256`), and the integration test installed it through `ToolInstaller`.
2. [x] The quick-link URL, the connected line and the last error are read from cloudflared's log, ignoring `api.trycloudflare.com` (`ShareStateTests`).
3. [x] A quick link works end to end: real launchd job, real cloudflared 2026.11.0, real Caddy share server, page fetched over the internet, then stopped with no job or plist left (`WARREN_INTEGRATION=1 swift test --filter ShareIntegrationTests`, passed 2026-11-30).
4. [x] The API client sends the bearer token, creates remotely managed tunnels, pages zones, ends ingress with `http_status:404`, builds the Access policy, maps Cloudflare errors (including non-JSON answers) to plain messages, and falls back to account-token verification (`CloudflareAPITests`, against a stub `URLProtocol`).
5. [x] Connecting stores the token only in the token store, writes no token to files, and reuses the tunnel on a second connect; disconnecting forgets both (`CloudflareDomainTests.connectingKeepsTheTokenOutOfFilesAndReusesTheTunnel`).
6. [x] Sharing on a name creates the CNAME, the ingress rule and the Access app; sharing again creates nothing new; unsharing removes what Warren created and leaves the catch-all ingress (`CloudflareDomainTests.sharingOnANameCreatesARecordAnAccessAppAndAnIngressRule`).
7. [x] A DNS record Warren did not create is never replaced, and a hand-made CNAME to the tunnel is used but not deleted (`aRecordWarrenDidNotCreateIsNeverReplaced`).
8. [x] The pre-filled token link carries the three short keys and the tunnel group id (`theCreateTokenLinkAsksForTheFourPermissions`). **Not verified** that the live dashboard fills in the tunnel permission.
9. [ ] Against a real Cloudflare account (2026-11-30, the maintainer's account and zone; the maintainer created the token in the dashboard and pasted it at Warren's prompt): **connect** worked with a dashboard *account* token, after two fixes found here (account tokens cannot list accounts, so the account now comes from the zones the token reads; and input that is not shaped like a token is refused with a plain message instead of being sent). The pre-filled *Create token* link filled all four permissions on the real dashboard, including Cloudflare Tunnel by its group id. **`warren share domain mcpmaster --host mcpmaster.<zone> --access-email <address>`** created the tunnel, the proxied CNAME, the ingress rule and the Access app (each call 200/201); cloudflared registered four connections; an anonymous request to the name got a 302 to the account's Access sign-in. **Not yet checked:** signing in with the one-time PIN and seeing the site (the site's own server was not running, so the local end answered 502), and `warren share stop` removing what it created.
10. [ ] The *Connect Cloudflare* sheet and the domain fields in the Share sheet work in the running app. **Not checked** (screen capture was not permitted in this session; see 023).
11. [ ] A Laravel site shared on a name builds `https` links on the public name. The Caddy side is unit-tested (023); **not checked** with a real Laravel site through a tunnel.
12. [x] The CLI verbs parse and fail plainly without an account or without the proxy (run against a scratch `WARREN_HOME`).

## Test plan

- **Unit:** log parsing, the API client against `CloudflareStub` (requests, bodies, errors, paging, verification fallback), the account mode end to end against a stateful stub with a fake launchd, `SiteSharing` with stand-in providers.
- **Integration** (`WARREN_INTEGRATION=1`): the quick-link round trip over the internet.
- **Manual, the user's account:** criteria 9 to 11.

## Rollout

New files `config/shares.json`, `config/cloudflare.json`, `run/cloudflared.yml`, `run/tunnel.token` (while a domain share is on), `logs/share-<id>.log`, `logs/tunnel.log`; a Keychain item `dev.warren.cloudflare`. Updating cloudflared means editing the pin in a reviewed change, like Caddy. The Keychain item is created by whichever binary connects first (the app or `warren`); the other one asks the user once for access, because the two are separate unsigned binaries until 003 signs them.

One PR carries 023 and this spec. The roadmap row for 026 is reworded to say what this spec ships (quick links and the self-hosted account mode; the hosted mode moves with 025).

## Open questions

Recommendations first. Decided with the reviewer when approving.

1. **API token, not `cloudflared tunnel login`**, so Warren can also manage DNS and Access, and nothing account-wide sits on disk.
2. **One tunnel per Mac** for all domain shares, configured remotely; one cloudflared per quick link (each quick tunnel is its own tunnel).
3. **Never replace a DNS record Warren did not create.** The user removes it in Cloudflare, or picks another name.
4. **Shares are not restarted at login**, like sites. A "keep shared" option can come with Settings (035).
