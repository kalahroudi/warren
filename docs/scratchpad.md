# Scratchpad

Run a few lines of PHP, TypeScript or JavaScript and see what they print and the value of the last line, on their own or inside one of your sites. Spec: [`specs/047-scratchpad.md`](../specs/047-scratchpad.md).

## In the app

Open **Scratchpad** from the menu bar (the popover's **Scratchpad ⌘J** button, its gear menu, or the icon's right-click menu), the main window's toolbar, or **Open scratchpad** on a site's page. Pick the language and the context (Standalone or a site), write code, press **⌘↩**. **Stop** (⌘.) ends a run; a run also stops after 30 seconds.

- **Standalone** uses the newest PHP or Node Warren has installed. If there is none, the window offers to install it.
- **In a site** the code runs in the site's folder with the site's runtime version and packages. A Laravel app is booted first, so models, facades, `config()` and the database work. Other Composer projects get `vendor/autoload.php`. TypeScript uses the project's `tsx` when it has one.
- The first run in a site asks first, because it loads the project's code. **Trust this project** on that sheet stops it asking for that site.

## The editor

- **Colours** for PHP, TypeScript and JavaScript, and for the value a run shows.
- **Font and theme:** the "Aa" button (top right) picks the font, the size and a theme. *Automatic* follows the system's light or dark mode. The preview shows the change, and it applies at once.
- **Format** (⌥⇧F) tidies the code with the site's own formatter when it has one (Prettier, Pint or PHP-CS-Fixer), else with Prettier or Pint, which Warren installs the first time. A site's own formatter is the site's code, so it asks first, like running. If the formatter cannot parse the code, nothing changes and its message shows. ⌘Z undoes a format. *Format before each run* is in the same panel.
- **Suggestions** (spec [049](../specs/049-scratchpad-completion.md)): as you type (after a letter, `->`, `::`, `.`, `\` or `$`) or with ⌃Space, a list shows functions, methods, properties and classes. ↑↓ move, Return or Tab inserts, Esc closes. They come from phpactor (PHP) and TypeScript's own language server, installed once into Warren's cache. In a site they know its code and packages without running any of it. In a Laravel app they know `DB::`, `Cache::` and the other aliases, and after your first approved run also each model's columns and relations (**Snippets → Refresh Laravel suggestions** reads them again). Turn off "Suggest completions as you type" in the "Aa" panel to use ⌃Space only.
- **Assistant** (spec [050](../specs/050-scratchpad-assistant.md)): with a model server of your own (any server with the OpenAI-compatible API, such as one on this Mac at `http://127.0.0.1:8000/v1`), the brain button turns on grey suggestions while typing (Tab takes them, ⌥→ one word, Esc drops them), **Write** (⌘K) to write or rewrite code from a sentence, and **Explain and fix** under an error. It is off until you turn it on, the API key goes in the Keychain, and only a server on this Mac is used unless you allow another. A small coder model makes suggestions while typing faster.
- **Results** (spec [051](../specs/051-scratchpad-results.md)): after a run, each top-level line's value shows at the end of the line (`⇢ 5`) until you edit. Above the output, **Table** and **Tree** show the last value as rows or an outline, **Queries** and **Logs** show the SQL and log messages of a run in a Laravel site, and **Preview** renders a mail, a view or an HTML page.
- **Tabs and commands:** each context keeps several snippets as tabs (⌘T for a new one). ⌘⇧P opens a command palette for running, formatting, switching language, site or tab, opening saved snippets and more.
- **Language:** paste PHP into a TypeScript editor and it switches to PHP ("Recognised as PHP"). Pick a language yourself to override it; it stays until you paste new code or clear the editor. Turn it off in the panel.

Each run is a new process: variables do not carry over between runs. The value shown is the last statement's, when it is an expression (`null` and `undefined` are not shown). A promise shows what it resolves to.

Your code is kept per context (with its language) in `~/Warren/config/scratchpad/last/`; **Snippets → Save as…** keeps a named copy in `~/Warren/config/scratchpad/saved/`.

## From the command line

```sh
echo 'array_sum([1, 2, 3])' | warren scratch run --lang php
warren scratch run notes.ts
warren scratch run --site shop --yes - <<'EOF'
App\Models\User::count()
EOF
warren scratch run --json --lang js - <<< 'new Map([["a", 1]])'
warren scratch format --site shop app/snippet.php
printf 'str_rep' | warren scratch complete --lang php --at 1:8 -
warren scratch complete --refresh-laravel --site shop --yes
warren scratch models
warren scratch write "users who signed up this week" --site shop --lang php
```

Output streams to standard output, then `=> value`. The error and a summary (time, memory, runtime) go to standard error, and the exit status is 1 on an error or time-out. `--timeout <seconds>` changes the limit; `--yes` approves loading a site's code.

## TypeScript notes

Node 22.18 and newer run TypeScript directly by removing the types. That covers type annotations, interfaces and type aliases, not `enum` or `namespace`: for those, add `tsx` to the project (`npm i -D tsx`) and run in the site. Older Node versions need `tsx` in the project.

## Troubleshooting

- *"No PHP is installed yet"*: press **Install**, or `warren runtime install php`.
- *"vendor/ is missing"*: the site's Composer packages are not installed. Run its setup.
- *"Pint could not format the code"*: usually a syntax error; the message has the line (counted from the `<?php` Warren adds when the snippet has none, so two more than in the editor).
- A script in a site writes its snippet to `<site>/.warren-scratch/` while it runs (git ignores it) and removes it afterwards.
