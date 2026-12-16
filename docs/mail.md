# Mail testing

Mailpit (see [services](services.md)) catches the mail your sites send. Warren turns on what makes it a complete mail-testing tool, and adds the parts Mailpit lacks. Spec: [052](../specs/052-mail-testing.md).

Everything listens on `127.0.0.1`. Nothing leaves your Mac unless you release or share a message yourself.

## An inbox per site

When a site's setup wires `.env` to Mailpit it also sets `MAIL_USERNAME` to the site's id and leaves `MAIL_PASSWORD` empty. Mailpit accepts any login on loopback and files each message under its login name as a tag, so `warren mail list --site shop` (or Sugar's inbox switcher) shows one site's mail. Mail sent without a login stays in **All**. A `.env` that points at a real mail service is never touched; a site wired before this existed gets its setup step again.

## Checks

```sh
warren mail list [--site <id>] [--query <text>] [--json]
warren mail show <message> [--html|--text|--source|--headers]   # `latest` is the newest
warren mail links <message> [--follow]      # opens each link, reports the ones that fail (local addresses too)
warren mail html-check <message>            # how well mail clients support the HTML and CSS
warren mail spam <message>                  # the spam score and the rules that matched
```

These are Mailpit's own link checker, HTML check and SpamAssassin integration. Custom `X-*` headers are kept and shown; Sugar's Laravel helper adds `X-Sugar-View` (the view that made the message) and `X-Sugar-Mailable` (the mailable class) so the message can be traced back to its source. Screenshots and device sizes come from showing the message's HTML view (`http://127.0.0.1:8025/view/<id>.html`) in a frame of the size wanted.

## Spam score

```sh
warren mail spam on      # installs SpamAssassin 4.0.2 once (7 MB), then it starts with Mailpit
warren mail spam off
```

Off until you turn it on. Runs only while Mailpit runs (memory not measured yet). Local rules only: no DNS lookups and no learning, so the score is the rules' own and nothing about your mail leaves the Mac. It needs the Perl and modules macOS ships (`/usr/bin/perl`); if they are missing the command says which.

## Release to a real address

```sh
warren mail relay set --host smtp.example.com --user me --allow '@example\.com$'   # password: prompt or --password-stdin
warren mail release <message> --to ana@example.com
```

Release sends one message to the addresses you name through the relay. `--allow` limits who can ever be released to (a Go regular expression); `--allow-any` says you mean any address. The relay's password is stored in the Keychain; Warren writes it to a file only the user can read for the seconds Mailpit takes to start, then removes it. There is no "release all".

## POP3 for mail clients

```sh
warren mail pop3 enable      # prints the password once; it stays in the Keychain
warren mail pop3 rotate      # a new password, shown once
warren mail pop3 disable
```

Mailpit's POP3 server, on `127.0.0.1:1110` (or the next free port), no encryption, for any client on this Mac. It serves the newest 100 messages of the whole inbox.

## Share a message or an inbox

```sh
warren mail share <message>... [--expires 24h]
warren mail share --site shop
warren mail shares
warren mail stop-share <share> | --all
```

Makes a read-only link on a Cloudflare quick tunnel (the same consent as sharing a site; no account). The link serves only the chosen messages, or one site's inbox, until it expires (30 minutes to 30 days, 24 hours by default) or you stop it. It cannot delete, mark, send or release anything: only `GET` is answered, and only for those messages. Anyone with the link can read what it covers, so treat it like a password.

## In the app

The **Services** page has a **Mail testing** panel under Mailpit's cards: spam scoring on or off, the relay (host, port, login, password, who it may send to), POP3 with a one-time password sheet, and the shared links with **Copy link** and **Stop**.

## For agents

Reads are always open: `mail_status`, `mail_list`, `mail_show`, `mail_links`, `mail_html_check`, `mail_spam`. `mail_release` and `mail_pop3` are in their own group and `mail_share` in the share group; all always ask in the app first. `mail_stop_share` is a plain stop. No tool returns a password.
