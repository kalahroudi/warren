# 023 · `ShareProvider` interface and Share UI

Status: Implemented, pending a look at the Share card and sheet in the running app · Phase 6 · Depends on: 005, 015, 043 · Amends: 005 (see Rollout)

## Goal

A local site can be **shared**: someone outside this Mac opens a public `https` link and reaches the site running on it. From the site's page the user picks how (a provider), who may open it, confirms, and sees the link with Copy and Open. Stopping sharing takes the link down. One small interface, `ShareProvider`, lets each way of sharing plug in: Cloudflare (026) ships with this spec; Tailscale (024) and Relay (025) implement the same interface later.

## Non-goals

- The providers themselves. The two Cloudflare ones are spec 026, built in the same PR.
- Tailscale (024), the Relay server, accounts and the hosted mode (025), limits (027), billing (028).
- The "shared from a dev machine" interstitial the mockup mentions. It needs a server in front of the tunnel that Warren does not run yet (025 can add it). Password protection ("Password" in the mockup) is likewise left to 025; 026 offers Cloudflare Access sign-in instead.
- Sharing services (databases). Only sites.

## App surface

- **Site page, Share card** (replaces the placeholder): *Not shared* with **Share…**; *Connecting…*; *Live* with the link, **Copy**, **Open**, a line saying which way and who can open it, **Change…** and **Stop sharing**; or the plain cause when the share has failed. When the site is stopped, the card says visitors see the not-running page.
- **Share sheet** ("Share acme.test"), laid out after the approved mockup (`design/mockup/Share.dc.html`): a card per available provider, *Who can open it* on the left, *Status* on the right, a footer with Stop sharing, Cancel and **Share**. Only providers that work today are shown (Cloudflare quick link and Cloudflare your domain); Tailscale appears with 024. Disabled placeholders are not shown.
- **Confirmation**: Share asks "Make acme.test reachable from the internet?" and says plainly who can reach it (anyone with the link, or only the listed people after signing in). Nothing is exposed without that answer.
- **Popover**: only a small *Shared* chip on the row of a live shared site. No sharing setup in the popover.
- **CLI** (additional, same core code): `warren share status [id] [--json]`, `warren share stop <id>`; the provider verbs are in 026.
- **MCP** (020 to 022, not built): `share_site` and `unshare_site` are write tools that always need the user's approval, because sharing makes a local site public; the approval shows the same sentence as the confirmation. `share_status` is a read tool.

## Prior art

Surveyed 2026-11-30.

| Option | Verdict |
|---|---|
| **Caddy** (already the proxy, 005) as the local end of every share | **Used.** Each shared site gets one more Caddy server on its own loopback port, reusing the site's handlers. Every provider then only has to carry one plain loopback port, and the site's own port, PHP-FPM socket or files never need to be exposed. No new local component. |
| A provider talking to the site's port directly | Rejected: PHP and static sites have no port (015), and a stopped site would give a connection error instead of Warren's not-running page. |
| Provider SDKs or a plug-in system | Rejected: each provider drives its own tool (cloudflared, the `tailscale` CLI, the Relay client). A Swift protocol with three methods is enough. |
| launchd jobs (015) to run each provider's connector | **Used.** Same `JobHost`/`ManagedJob` as sites: survives the app quitting, never started at login. |

## Behavior

**The interface.**

```swift
public protocol ShareProvider: Sendable {
    var kind: ShareKind { get }
    func share(_ record: ShareRecord) async throws -> ShareRecord   // make it live; fill in what was created
    func unshare(_ record: ShareRecord) async throws                // remove what share created; safe twice
    func status(of record: ShareRecord) -> ShareStatus              // from files and launchd only, cheap
}
```

`ShareStatus` is `off`, `connecting`, `live(url)` or `failed(cause)`. `ShareRecord` holds the site id, the kind, the share port, the public name, the access list, and the ids of anything the provider created remotely, so unsharing removes exactly those.

**State.** `config/shares.json` (version 1): the shared sites by id, and the share port kept for every site ever shared. Never a secret. `SiteSharing` is the one entry point for the app and the CLI.

**Share ports.** Each shared site gets a loopback port in **5100 to 5199**, clear of the sites' own 4100 to 4999. A site keeps its share port while it is free, like 015's ports.

**Proxy.** For each shared site the proxy config gains a server `share-<id>` listening on `127.0.0.1:<sharePort>`, plain HTTP, with automatic HTTPS off for it and loopback as a trusted proxy (so `X-Forwarded-For` and `X-Forwarded-Proto: https` from the connector reach the site). It routes every host name to the same target as the site's `.test` route:

- a dev server gets the site's `.test` name as `Host`, because servers such as Vite refuse names they were not told about; the public name is in `X-Forwarded-Host`;
- PHP keeps the public `Host` and is told the request was HTTPS (`HTTPS=on`, `SERVER_PORT=443`, `REQUEST_SCHEME=https`), so Laravel and Symfony build `https` links on the public name;
- static files are served as they are;
- a stopped site answers with Warren's 503 not-running page.

Sharing needs the proxy running (otherwise: "Warren's local proxy is not running…"). Every share change reloads the running proxy through 043's `applyRegistryChange`.

**Sharing.** `share` refuses without the proxy, picks the share port, writes the record, reloads the proxy, then asks the provider. On failure the provider is asked to clean up, the record is removed, and the proxy is reloaded, so a failed share leaves nothing behind. Sharing a site again with another kind or name takes the old share down first.

**Stopping a site** does not unshare it; the link then shows the not-running page. **Removing a site** (`warren site remove`) stops its share and forgets its port.

**Footprint.** Nothing runs while nothing is shared. Each share adds one Caddy server (a listening socket) and whatever the provider runs (026: one cloudflared per quick link, one for all domain shares). The app reads share status every 2 seconds only while a site page is open.

## Acceptance criteria

Checked means verified. How is in each line.

1. [x] `ShareProvider` exists in WarrenCore with the three methods; both Cloudflare providers implement it, and `SiteSharing` drives a stand-in provider in tests (`SiteSharingTests`).
2. [x] Sharing writes a record and reloads the proxy; switching kind unshares first; stop removes the record; a failed share leaves no record; sharing without the proxy is refused with a plain sentence (`SiteSharingTests`).
3. [x] Share ports come from 5100 to 5199, are kept per site and skip taken ports (`ShareStateTests.sharePortsAreFreeKeptPerSiteAndClearOfSitePorts`); records round-trip and hold no token (`recordsAndTheAccountRoundTripWithoutSecrets`).
4. [x] The proxy config gains a loopback share server per shared site with automatic HTTPS off and loopback trusted; dev servers get the local Host, PHP is told HTTPS, a stopped site gets the 503 page, unknown ids are ignored (`ShareCaddyTests`). Real Caddy accepted the config and served the share port for an arbitrary Host (`ShareIntegrationTests`, below).
5. [x] A real share through the real proxy reaches the site from the internet: `WARREN_INTEGRATION=1 swift test --filter ShareIntegrationTests` passed on 2026-11-30 (downloads Caddy 2.11.7 and cloudflared 2026.11.0, runs a stand-in site behind Caddy, shares it through real launchd, fetches the `trycloudflare.com` link with curl, stops it and checks no job or plist is left; 87 s including downloads).
6. [ ] The Share card, the Share sheet and the confirmation render and work in the running app. **Not checked:** the app was built (`scripts/build-app.sh`) and launched with a scratch `WARREN_HOME` and `WARREN_OPEN=main` and ran without errors, but screen capture was not permitted in this session, so I did not see the window. The views compile and use the same model as the CLI.
7. [ ] The popover shows the *Shared* chip on a live shared site. **Not checked**, same reason.
8. [x] `warren share status [id] [--json]` and `warren share stop <id>` work (run against a scratch `WARREN_HOME`: status lists `off`, stop on an unshared site says so, sharing without the proxy prints the plain cause).
9. [x] `./scripts/check.sh` passes (322 tests). `WARREN_DEMO=1` keeps its demo share link (the fixture field was renamed, not removed); the demo app was not opened.

## Test plan

- **Unit:** share-port allocation, record and account round trip, Caddy share servers (server, PHP, stopped, none), `SiteSharing` with a stand-in provider.
- **Integration** (`WARREN_INTEGRATION=1`): the quick-link round trip through real Caddy, launchd and Cloudflare.
- **Manual in the running app:** Share card states, the sheet, the confirmation, Copy and Open, the popover chip.

## Rollout

New file `config/shares.json`; nothing to migrate. The `Site.relayURL` field the demo data used becomes `shareURL`, and the demo link is a `trycloudflare.com` example, since Warren has no domain of its own yet. 005's proxy config gains the share servers (an addition; nothing existing changes). One PR carries this spec and 026.

## Open questions

Recommendations first. Decided with the reviewer when approving.

1. **Share through Caddy on a per-site loopback port**, not straight to the site's port.
2. **Rewrite Host to the `.test` name for dev servers** so Vite-style host checks pass, with the public name in `X-Forwarded-Host`. The alternative is to restart the dev server with the public name allowed, which a quick link cannot know in advance.
3. **Hide providers that do not work yet** (Tailscale until 024) rather than showing them disabled.
