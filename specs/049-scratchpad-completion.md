# 049 · Scratchpad completion: suggestions as you type, from language servers

Status: Implemented · Phase 4 · Depends on: 047 · Amends: 047 (completion was a non-goal)

## Goal

While writing a snippet, the Scratchpad suggests what can come next: PHP functions, classes, methods and properties; TypeScript and JavaScript globals, members and the exports of imported packages. Inside a site the suggestions know the site's own code and packages, and in a Laravel app they also know its facades and each model's database columns and relations. Suggestions appear as you type or with ⌃Space, and Tab or Return inserts one. Nothing in the project runs to produce them.

## Non-goals

- Diagnostics (red underlines), hover documentation, go to definition, rename. The language servers can do them; the scratchpad is for short snippets and shows none of it yet.
- Suggestions written by a model. That is spec 050.
- Completion for languages the scratchpad does not run.
- An MCP tool. Completion only helps someone typing in the window; an agent writes its snippet whole. Nothing here changes what an agent can do.

## App surface

- **In the editor:** after a letter, `$`, `->`, `::`, `.` or `\`, a list of suggestions appears under the cursor once typing pauses (0.15 s). Each row shows a kind badge (function, method, property, class, variable, keyword, …), the name, and a short detail such as a type or signature. ↑ and ↓ move, Return or Tab inserts, Esc closes. Typing more narrows the list; typing something that matches nothing closes it. ⌃Space opens it on demand. Clicking a row inserts it.
- **First use:** the first suggestion in a language installs its language server once (`Installing PHP completion…` in the status line), as formatting does.
- **Settings:** the appearance panel ("Aa") has **Suggest completions as you type** (on by default). With it off, ⌃Space still works.
- **Laravel:** after the first run in a Laravel site that the user approved (047's approval sheet), Warren reads the app's facades and models in the background and suggestions include them. **Snippets → Refresh Laravel suggestions** reads them again (after a migration, say). It needs the same approval as running.
- **CLI** (additional, also how the feature is tested end to end): `warren scratch complete [--site <id>] [--lang php|ts|js] --at <line>:<column> [--json] [<file> | -]` prints the suggestions at a position (1-based line and column). `warren scratch complete --refresh-laravel --site <id> [--yes]` regenerates the Laravel suggestions.

## Prior art

Surveyed 2026-12-01.

| Option | Verdict |
|---|---|
| **phpactor** (MIT, PHP, language server and reflection, release 2026.11.22.0) | **Used for PHP.** The release's `phpactor.phar` (4.8 MB, includes the PHP built-in stubs) is downloaded once from GitHub and checked against a pinned SHA-256. It runs on Warren's newest PHP (8.1 or newer). Measured: about 0.1 s to start, completion in 20 to 100 ms once the project is indexed. |
| Intelephense | Not used: proprietary licence (free tier with paid features). |
| **TypeScript 7's own language server** (`tsc --lsp --stdio`, Apache-2.0, the native compiler) | **Used for TypeScript and JavaScript.** Installed once with Warren's npm (`typescript@7.0.2`, an exact pin, 32 MB with its native binary); the native binary is started directly, so no Node process stays up. Completion measured at 20 ms. |
| typescript-language-server (Apache-2.0) | Not needed: it wraps `tsserver`, which TypeScript 7 replaced with a built-in LSP server. |
| **ChimeHQ LanguageServerProtocol / LanguageClient** (BSD-3, Swift) | Considered. **Not used:** completion needs five messages (`initialize`, `initialized`, `didOpen`, `didChange`, `completion`) and a Content-Length frame. The client in Warren is about 200 lines; the packages add three dependencies and a typed model of the whole protocol that this feature does not use. If 050 or later specs need more of LSP, switching is local to `LanguageServerConnection`. |
| **NSTextView's built-in completion** (`complete(_:)`) | Not used: it is synchronous, shows plain strings with no kinds or details, and previews each choice in the text as you move through the list. A small panel with a table view is used instead. |
| **barryvdh/laravel-ide-helper** (MIT) | Not used as a dependency: it is installed into the project (`composer require --dev`), which changes the user's `composer.json`. **What we take from it:** the idea of a stub file with facade methods and model `@property` lines read from the booted app and the database schema. Warren's generator is a short PHP script run like a snippet. |

## Behavior

**Servers.** One language server per language and workspace runs while the Scratchpad window is open: the site's folder in a site, `cache/scratchpad/completion/standalone/` otherwise. It starts on the first request, is stopped when the context or language changes away from it, after 10 minutes without a request, and when the window closes. It reads files; it is never asked to run anything.

**The document.** The snippet is sent to the server as an unsaved document (`didOpen`, then the full text on each change), named `<workspace>/.warren-scratch/snippet.php` or `snippet.mts` / `snippet.mjs`, so imports and classes resolve from the site. The file is not written. A PHP snippet without `<?php` gets one on a line of its own for the server only; positions are shifted back.

**PHP.**

- phpactor is configured by Warren, never by the project: its config and cache folders (`XDG_CONFIG_HOME`, `XDG_CACHE_HOME`) point under `cache/scratchpad/completion/phpactor/<workspace>/`, and the config turns off writing `.phpactor.json` into the project (`language_server_configuration.auto_config`) and diagnostics.
- phpactor normally `require`s the project's `vendor/autoload.php` to find classes. That runs package code (Composer's `files` autoloads), so Warren gives it a class loader of its own instead: a generated `autoload.php` that registers the PSR-4, PSR-0 and class map entries read from the project's `composer.json` and `vendor/composer/installed.json` (JSON, read by Warren). Nothing from the project is executed. phpactor's index covers the rest.
- The index is built in the background on first use (about 300 MB for a large Laravel app with many packages; it is cache and can be deleted).

**Laravel suggestions.** In a Laravel site, once running in it has been approved, Warren runs a PHP script in the booted app (the same runner and approval as a snippet) that writes `cache/scratchpad/completion/stubs/<site>.php`:

- each facade alias's root class's public methods, as static methods on the facade class;
- each Eloquent model under the app's PSR-4 folder: its table's columns as `@property` lines with types from the schema, and methods whose return type is a relation as `@property-read`;
- static query methods (`where`, `find`, `first`, …) on each model.

phpactor reads the file as additive stubs, which add to the real classes rather than replacing them.

**Global aliases.** Snippets use `DB::`, `Cache::`, `Str::` without `use`; those names exist only at run time (`class_alias`). For a site with `vendor/laravel/framework`, Warren writes `cache/scratchpad/completion/aliases/<site>/aliases.php` with a stub class per Laravel default alias whose target the project has (`class DB extends \Illuminate\Support\Facades\DB {}`), with no app boot; after an approved run the app's own aliases replace them. phpactor indexes the folder as stubs. A known limit: phpactor lists a model's static methods but does not take a variable's type from a static call's return type (`$user = User::find(1); $user->` suggests nothing; `User::where(…)->first()->` and `new User` do).

**Positions.** LSP positions are UTF-16 line and column, the same units as the editor's text. An item's text edit range is used when given; otherwise the identifier before the cursor (letters, digits, `_`, and a leading `$` in PHP) is replaced. Snippet placeholders in an item (`${1:name}`, `$0`) are reduced to their plain text; the cursor goes to the first one with its text selected, so typing replaces it.

**Filtering.** Items are matched against what was typed: prefix first, then words starting with it (`gA` matches `getAttribute`), then any letters in order, and by the server's sort order within each group. Magic methods (`__construct`) go last unless the typed text starts with `_`. The server is asked again when its list was incomplete or a trigger character is typed; otherwise the last list is narrowed locally.

**Failures.** A server that fails to install, start or answer within 5 s shows its message in the status line and is tried again on the next request; completion never blocks typing or running.

**Footprint.** Nothing runs until the first suggestion. While the window is open: phpactor about 60 MB, TypeScript's server about 80 MB. Disk: phpactor 4.8 MB, TypeScript 32 MB, plus phpactor's index per workspace.

## Acceptance criteria

Checked means verified. How is in each line.

- [x] 1. The LSP connection frames, sends and receives messages, answers server requests, reports shown messages, and fails pending requests on an error response, an exit or a time-out (`LanguageServerConnectionTests`, with `/bin/sh` and `cat` as a stand-in server).
- [x] 2. Completion items are parsed from both result shapes, with text edits, snippet placeholders (and the first one's selection), details and kinds (`ScratchCompletionTests`).
- [x] 3. Positions: UTF-16 offsets to LSP positions and back, the PHP opening-tag shift, the identifier range before the cursor, 1-based CLI positions (`ScratchCompletionTests`).
- [x] 4. phpactor's config turns off auto-config, diagnostics and the file watcher and points at Warren's loader and stubs; the generated loader holds the root and installed packages' PSR-4 and PSR-0 entries and nothing that loads project code; alias stubs only for classes the project's Laravel has (`CompletionServerTests`).
- [x] 5. Filtering and ordering, magic methods last (`CompletionFilterTests`).
- [x] 6. Real servers, standalone: `str_rep` suggests `str_replace`, `DateTime` methods, `Map` members, and an import's export (`ScratchCompletionIntegrationTests.standalone`, 43 s with downloads).
- [x] 7. Laravel: in a new Laravel app, after reading it, `Cache::reme` suggests `remember`, `User::whe` suggests `where`, and `(new User)->ema` suggests the `email` column (`ScratchCompletionIntegrationTests.insideALaravelSite`, 89 s). By hand in an existing Laravel 8 project with many packages (CLI, read-only): model methods through `Model`, `Cache::reme`, `DB::sel` and `Str::of()->upp` through the alias stubs; indexing took 25 s the first time and under 1 s after.
- [x] 8. No file is written in the project by completion: the integration test compares the project folder before and after. (The spike found phpactor writes `.phpactor.json` by default; the config turns that off.)
- [x] 9. The window (2026-12-01, the real app): ⌃Space opened the list under `$d->` with `DateTime`'s methods; typing `fo` narrowed it to `format`; Return inserted `format($format)` with the cursor in the parentheses; typing `$d->getT` showed `getTimestamp` and `getTimezone` without ⌃Space; Esc closed it. **Not verified in the window:** TypeScript (verified through the CLI and tests), clicking a row, the setting's toggle, Refresh Laravel suggestions from the menu (the generator itself is covered by 7).
- [x] 10. `scripts/check.sh` passes.

## Test plan

- **Unit:** the five test files above.
- **Integration** (`WARREN_INTEGRATION=1 swift test --filter ScratchCompletionIntegrationTests`): installs phpactor and TypeScript into a temporary Warren folder, with PHP and Node from it; the Laravel case creates a project through 013.
- **Manual:** in the app, standalone PHP and TypeScript, a Laravel site after approving a run, ⌃Space, the setting.

## Rollout

New, created on first use: `cache/scratchpad/tools/phpactor-2026.11.22.0/`, `cache/scratchpad/tools/typescript-7.0.2/`, `cache/scratchpad/completion/`. `editor.json` gains `completeAsYouType` (missing reads as on). Nothing migrates; deleting the cache folder is safe.

## Open questions

None.
