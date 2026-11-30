# Sharing a site

A shared site gets a public `https` link that reaches the site running on your Mac: for webhooks, testing on a phone, or showing work. Sharing is on the site's page: **Share…** in the Share card. Warren always asks before a site becomes reachable from the internet, and says who can open it.

Two ways, both through Cloudflare:

| | Quick link | Your domain |
|---|---|---|
| Link | `https://<random words>.trycloudflare.com`, new each time | `https://<name>.<your domain>`, stays the same |
| Needs | Nothing | A Cloudflare account with the domain on it, and an API token |
| Who can open it | Anyone with the link | Anyone with the link, or only people you list (Cloudflare Access) |

Warren downloads `cloudflared` (Cloudflare's tunnel connector, pinned by checksum) the first time you share.

## Quick link

Pick **Cloudflare · quick link**, **Share**, confirm. The link appears with Copy and Open. It changes when you share again. Cloudflare gives quick links no uptime guarantee; use your domain for anything longer-lived.

## Your domain

One-time setup, from the Share sheet's **Connect Cloudflare…**:

1. **Open Cloudflare to create the token.** The dashboard's token form opens with the permissions filled in. Check that the token has all four:
   - Account › Cloudflare Tunnel › Edit
   - Account › Access: Apps and Policies › Edit
   - Zone › DNS › Edit
   - Zone › Zone › Read
2. Paste the token, **Check token**, pick the account if there are several, **Connect**.

The token is kept in your login Keychain (`dev.warren.cloudflare`), never in a file. Warren creates one tunnel for this Mac in the account, named `warren-<this Mac>`.

Then, per site: type a name, pick the domain (the default is `<site id>.<first domain>`), and optionally tick **Protect with Cloudflare Access** and list addresses (`ana@example.com`) or whole email domains (`@example.com`). Listed people sign in with a one-time code sent to their email. Access needs Cloudflare Zero Trust to be set up on the account once (free plan; choose a team name at `one.dash.cloudflare.com`); Warren says so if it is not.

What Warren creates for a shared name, and removes again when you stop sharing it:

- a proxied CNAME record `<name>` → `<tunnel id>.cfargotunnel.com` (comment: "Created by Warren for a shared local site");
- a rule in the tunnel's routes sending the name to the site;
- with Access, a self-hosted Access application on the name with one allow policy.

Warren never replaces or deletes a DNS record it did not create. If the name already has one, pick another name or remove the record in Cloudflare.

**Disconnect** (next to the account name in the Share sheet) stops every domain share, removes the tunnel from the account when Cloudflare allows it, and deletes the token from the Keychain.

## From a terminal

```sh
warren share status [<site>] [--json]
warren share quick <site> [--yes]
warren share cloudflare connect [--account <id or name>]   # reads the token from stdin, or asks without echo
warren share domain <site> --host <name>.example.com [--access-email ana@example.com]... [--access-domain example.com]... [--yes]
warren share stop <site>
warren share cloudflare status
warren share cloudflare disconnect
```

For example, with the token in your clipboard: `pbpaste | warren share cloudflare connect`.

## How it works

- Warren's proxy (see [proxy.md](proxy.md)) listens for each shared site on its own loopback port between 5100 and 5199, plain HTTP, and routes it like the site's `.test` address. The tunnel connects to that port only.
- A dev server sees the site's `.test` name as `Host` (so Vite and similar host checks pass) with the public name in `X-Forwarded-Host`; `X-Forwarded-Proto` is `https`. PHP sees the public name and `HTTPS=on`, so Laravel and Symfony build `https` links.
- A quick link is a launchd job `dev.warren.share.<site>`; all domain shares go through one job, `dev.warren.tunnel`. Both run from `~/Warren/run/` and are never started at login. Logs: `~/Warren/logs/share-<site>.log` and `~/Warren/logs/tunnel.log`.
- State: `~/Warren/config/shares.json` (what is shared, ports, the ids of what Warren created) and `~/Warren/config/cloudflare.json` (account and tunnel ids). Neither holds a token.
- Sharing needs Warren's proxy running. A stopped site stays shared and the link shows Warren's not-running page. After the Mac restarts, shares show as not running; share again.
- Quitting Warren does not stop sharing. **Stop sharing** does.

## Agents

The MCP server (specs 020 to 022) is not built yet. When it is, sharing and unsharing are write tools that always ask you first.
