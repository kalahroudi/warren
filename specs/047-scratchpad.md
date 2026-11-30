# 047 · Scratchpad: run PHP and TypeScript snippets, alone or inside a site

Status: Implemented, pending the in-window run check · Phase 4 · Depends on: 007, 008, 012, 015

## Goal

A Scratchpad window where you type a few lines of PHP, TypeScript or JavaScript, press ⌘↩, and see what the code printed and the value of its last line, like an interactive shell. It runs either on its own (a plain PHP or Node environment from Warren's runtimes) or inside a registered site, where the site's runtime version, its packages and, for a Laravel app, the booted application (models, facades, config, the database) are available. The code is kept between launches. The editor colours the code, uses the font and colour theme the user picks, formats the code with a proper formatter on demand, and recognises which of the three languages a pasted snippet is.

## Non-goals

- A long-lived REPL session. Each run is a fresh process; variables do not carry over between runs.
- A full code editor: no completion, no linting, no grammar-aware highlighting (colouring is lexical, see Prior art).
- Debugging (breakpoints, step through).
- Python and other languages. The design leaves room for them (a language is a runner and a value dumper).
- The MCP tool itself (020 to 022). See App surface.

## App surface

- **Opening it:** a **Scratchpad** button in the main window's toolbar, and **Open scratchpad** on a site's page, which switches the window to that site (and to PHP for a PHP project, TypeScript when it has a `tsconfig.json`, otherwise JavaScript). `WARREN_OPEN=scratchpad` opens it at launch. There is one Scratchpad window. The popover is unchanged.
- **Window:** a toolbar with the language (PHP / TypeScript / JavaScript), the context (Standalone or one of the registered sites), a chip with the runtime that will run the code (`PHP 8.5.11 · Laravel app booted`, `Node 26.13.1 · tsx`), **Snippets** (Save as…, the saved list, Delete), **Clear**, **Stop** (while running, ⌘.) and **Run** (⌘↩, also from inside the editor). Left: a monospaced plain-text editor with no smart quotes or autocorrect, and Tab inserting spaces. Right: what the code printed, then a **Value** box, an error box with the type and the snippet line, and a footer with the outcome, run time, peak memory and runtime.
- **Editor:** syntax colouring for PHP, TypeScript and JavaScript (comments, strings, numbers, keywords, PHP variables, type-like names, called functions, PHP tags), also applied to the **Value** box. An **appearance** button (the "textformat" icon) opens a small panel: font family (the system's monospaced font or any monospaced family installed), size (9 to 28 pt), theme (**Automatic**, which follows the system's light or dark appearance, then Daylight, Midnight, Paper, Dusk, High contrast), "Format before each run", "Recognise the language from the code", **Reset**, and a live preview in the chosen font and theme. Changes apply to the editor at once and are kept.
- **Formatting:** a **Format** button and ⌥⇧F (also from inside the editor). The project's own formatter is used when the site has one, else Warren's copy (Prettier for TypeScript and JavaScript, Pint for PHP), installed once on first use. If the formatter fails (for example on a syntax error) the code is left exactly as it was and its message is shown. ⌘Z undoes a format.
- **Language recognition:** typing or pasting code that clearly is another language switches the language and shows "Recognised as PHP". Picking a language by hand overrides it and keeps the code; recognition waits until new code is pasted or the editor is cleared. It can be turned off in the appearance panel.
- **Missing runtime:** when nothing fits (no PHP installed, or the site asks for a version that is not installed), a bar says so with an **Install** button, as the site page does. TypeScript on a Node older than 22.18 says to install a newer Node or add `tsx` to the project.
- **Consent:** the first run in a site context shows the 012 approval sheet: "Run snippets with <site>'s code loaded", with what gets loaded (`php bootstrap/app.php <snippet>`, `php vendor/autoload.php <snippet>`, `node <snippet>`). Approval holds while the window is open; **Trust this project** remembers it for the site in the same trust record as setup and start commands. Standalone runs never ask: the user wrote all the code.
- **CLI** (additional): `warren scratch format [--site <id>] [--lang php|ts|js] [<file> | -]` prints the formatted code with the same formatter the window uses. Without `--lang` and a file extension, both commands recognise the language from the code. `warren scratch run [--site <id>] [--lang php|ts|js] [--timeout <s>] [--yes] [--json] [<file> | -]` prints the output and `=> value`, the error and a summary line on standard error, and exits 1 on an error or time-out. `--json` prints `{output, value, error, durationMs, memoryBytes, runtime, exitCode, timedOut, stopped}`. In a site it asks `[y/N]` unless `--yes` (or the site trusts it).
- **MCP** (020 to 022, not built): a `run_snippet` tool would be a write tool that **always asks**, because a snippet is arbitrary code, even standalone. The CLI's `--json` output is the shape it would return.

## Prior art

Surveyed 2026-11-30.

| Option | Verdict |
|---|---|
| **PsySH** (the REPL behind `laravel/tinker`), `php artisan tinker --execute` | **Not used as the runner.** `--execute` only exists in projects that require `laravel/tinker`, needs Laravel, and prints values only through PsySH's interactive presenter, so the value, the output and the error with its line cannot be told apart. Standalone PHP and non-Laravel projects have no PsySH at all, and shipping its phar would add a download for what PHP's own `eval` and a dumper do. **What we take from it:** the boot sequence. Warren's runner boots Laravel exactly as tinker does (`vendor/autoload.php`, `bootstrap/app.php`, the console kernel's `bootstrap()`). |
| **Symfony VarDumper** (`CliDumper`) | **Used when the project has it** (every Laravel app does): the value is dumped with it, colours off, as `dump()` would show it. Without it, `var_export` for scalars and `print_r` for arrays and objects. |
| **Node's built-in type stripping** (no flag from 22.18 and 23.6; erasable syntax only; `--experimental-transform-types` is gone in Node 26) | **Used** for TypeScript. Verified on Node 26.13.1: `.mts` files run directly; enums and namespaces are rejected ("not supported in strip-only mode"). Node refuses to strip types for files under `node_modules` (`ERR_UNSUPPORTED_NODE_MODULES_TYPE_STRIPPING`), which decided where a site's snippet file goes (Behavior). |
| **tsx** (esbuild-based) | **Used when the site has `node_modules/.bin/tsx`**: it follows the project's `tsconfig.json` (path aliases, enums, decorators). Not downloaded for standalone runs: Node's own stripping covers them. |
| **Bun** | **Used for a site whose package manager is Bun** (it runs TypeScript itself). Not exercised in this PR (Bun was not installed in the test folder). |
| **Node's `repl` module**, `node -p` | Not used. The REPL prints every expression and has no TypeScript; `-p` takes one expression, not a script with imports and top-level `await`. |
| **Finding the last statement** (Node's REPL uses its own copy of acorn, PsySH uses nikic/php-parser) | Neither parser is reusable without shipping it and a JavaScript or PHP host to run it. **Own small scanner** (`SnippetScanner`, about 300 lines): it skips strings, comments, template literals, heredocs and regular expressions and tracks brackets, which is all it takes to find where the last top-level statement starts. When it guesses wrong the rewritten code fails to parse and the original runs instead, so the cost of a wrong guess is a missing value, never a wrong result or a double run. |
| **Syntax highlighting: tree-sitter** through SwiftTreeSitter and Neon (BSD-3/MIT, maintained, used by real editors), with the PHP, TypeScript and JavaScript grammars | Considered and **not used for now**. It is the right tool for grammar-aware highlighting, but it means three C grammar packages (generated parsers of several MB of C each, the TypeScript one among the largest), a longer clean build, and an integration layer for NSTextView, for colouring snippets of a few dozen lines. The highlighter is behind one function (`SyntaxHighlighter.tokens`), so tree-sitter can replace it later without touching the editor. |
| **Highlightr** (highlight.js run in JavaScriptCore, MIT) | Not used: it runs a 1 MB JavaScript bundle on every change, is slow on large text, and has had few releases in recent years. |
| **Own lexical highlighter** | **Used.** One linear pass (comments, strings, numbers, keywords, PHP variables, type-like and called names) in about 200 lines, no dependency, fast enough to run on every keystroke; text over 200,000 characters is not coloured. It shares nothing with the statement scanner on purpose: colouring must never fail on half-typed code. |
| **Formatting TypeScript and JavaScript: Prettier** (MIT, the de-facto standard), Biome, dprint | **Prettier.** The site's own `node_modules/.bin/prettier` first (it reads the project's config); else Warren installs Prettier 3.10.1 (an exact pin) once with Warren's Node and npm into `cache/scratchpad/tools/prettier-3.10.1` (pure JavaScript, about 8 MB, no native parts). Biome and dprint ship native binaries per platform and are less common in projects. |
| **Formatting PHP: Laravel Pint** (MIT, PHP-CS-Fixer with a preset), PHP-CS-Fixer (MIT), PHP_CodeSniffer | **The project's Pint**, else **the project's PHP-CS-Fixer**, else **Pint** installed once with Warren's Composer (`laravel/pint:1.32.3`, an exact pin) into `cache/scratchpad/tools/pint-1.32.3`. Composer verifies the download; no phar is pinned by hand. Pint's default preset is what most PHP projects Warren sees (Laravel) use. |
| **Language recognition**: GitHub Linguist (Ruby, file-level), guesslang (a TensorFlow model), highlight.js auto-detection | Not used: each brings a runtime or a model for a three-way choice. **Own weighted patterns** (`ScratchLanguage.guess`) with a clear-winner rule, so unclear code keeps the current language. |
| **`ProcessGroupExecutor`** (012) | **Used** for every run: a new process group, stdin closed, output line by line; Stop and the time limit end the group. |

## Behavior

**Resolving the runtime** (`ScratchResolver`), before every run so a runtime installed a moment ago is used at once:

- *Standalone:* the newest installed PHP, or Node, from Warren's own runtimes. The working folder is `~/Warren/cache/scratchpad/`. The environment is the runtime's (007, 008: its `bin` first on `PATH`, Warren's `php.ini`, the shared package caches).
- *Site:* the site's own runtime from its version files (the same resolution as setup and start). A version Warren only proposed (the project names none) falls back to the newest installed; a version the project asks for that is not installed is offered for install. The working folder is the site folder; the environment is the site's (`siteEnvironment`, with `node_modules/.bin` first on `PATH`), plus the chosen runtime in front.
- *PHP in a site:* with `vendor/autoload.php`, a Laravel app (detected as Laravel by 010, with `bootstrap/app.php`) is booted; any other Composer project gets its autoloader. A `composer.json` with no `vendor/` runs plain PHP with a note to run setup.
- *Scripts in a site:* Bun when the site uses Bun, else Node; TypeScript through the project's `tsx` when it has one.

**Running** (`ScratchRunner`). Each run is a new process in its own process group, with a 30-second limit (CLI `--timeout`); Stop and the limit send SIGTERM to the group, then SIGKILL after five seconds. Output (standard output and errors, in order) streams to the window as it arrives, up to 5,000 lines. Temporary files are removed when the run ends. Nothing runs between runs.

- *PHP:* Warren writes `runner.php` to its scratch folder and runs `php runner.php` with the snippet in a file next to it. The runner loads the project (per above), then `eval`s the snippet with a leading `<?php` blanked out (so line numbers stay). The snippet's scope holds nothing of Warren's.
- *TypeScript and JavaScript:* the snippet is written as an ES module (`.mts`, `.mjs`), so `import` and top-level `await` work. Standalone it goes in Warren's scratch folder. In a site it goes in `<site>/.warren-scratch/` (a `.gitignore` of `*` inside, removed after the run) so its imports resolve from the site's `node_modules`; it cannot go under `node_modules` because Node will not strip types there. Its first line imports Warren's `prelude.mjs` (on the same line, so line numbers stay), which records the first uncaught error and writes the result on exit.

**The value of the last statement.** `SnippetSource` finds the last top-level statement. When it is an expression it is rewritten in place: PHP `return (<expr>);`, scripts `globalThis.__warrenValue = await (<expr>);` (so a promise shows its result). A PHP `return` is used as written. Declarations, control flow, `echo` and the like show no value, and neither do `null` and `undefined`. In JavaScript a line break ends a statement unless the line ends with an operator or the next starts with one (or with `(`, `[` or a template, as JavaScript itself joins them). PHP values are dumped with VarDumper when present, else `var_export`/`print_r`; script values with `util.inspect` (depth 4).

**Errors.** An uncaught exception shows its type, message and snippet line; when it was thrown in project code, the snippet line that called it and the project file and line. A PHP parse error and fatal errors (memory) are reported the same way. A script that does not parse fails before Warren's prelude runs: the type, message and line are read from the runtime's output, and the runtime's internal stack frames are dropped. File names in output are shown as `snippet.php`, `snippet.ts`, and PHP's "runner.php(12) : eval()'d code" as "snippet".

**Run time and memory.** The time is the snippet's own (from just before it runs to when it ends, not starting the runtime or booting the app). Memory is the peak: `memory_get_peak_usage(true)` for PHP, the process's maximum resident size for Node.

**Highlighting.** `SyntaxHighlighter.tokens` returns token ranges in UTF-16 units; the editor colours its text storage with the theme after each edit, and the Value box uses the same palette. Comments are italic. Themes are fixed palettes in the app; **Automatic** picks Daylight or Midnight from the system appearance and follows it when it changes.

**Formatting** (`ScratchFormatter`). The code is written to a temporary file (for a project Prettier, in `<site>/.warren-scratch/` so Prettier finds the project's config; otherwise in Warren's scratch folder), the formatter rewrites the file, and the result is read back. A PHP snippet without `<?php` gets one for formatting only, and it is taken off again. A non-zero exit or an unreadable file is an error that leaves the code untouched; the message shows the formatter's last lines with the temporary file named "snippet". If the user typed while the formatter ran, the result is dropped. A site's own formatter is the site's code: its first use in a window session asks through the same site approval as running (CLI: `[y/N]` or `--yes`). With "Format before each run" on, a failed format shows its message and the code runs as it is.

**Language recognition** (`ScratchLanguage.guess`). `<?php` means PHP. Otherwise weighted patterns are counted for PHP (`$name =`, `->call(`, `use App\…;`, `echo`, `fn (…) =>`, PHP functions), scripts (`import … from`, `console.`, `const x =`, `require(`) and TypeScript (`interface`, `type X =`, annotations, `as const`, `enum`). The language changes only on a clear winner; snippets like `1 + 1` change nothing. It runs 0.4 s after typing stops.

**Storage** (`ScratchStore`), plain files under `~/Warren/config/scratchpad/`: `last/<context>.<ext>` holds the last code in each context, named for its language (`standalone.php`, `site-shop.ts`; one file per context, since the language belongs to the code), saved as you type (after a pause), on run and when the window closes; `saved/<name>.<ext>` holds named snippets; `selection.json` the last language and context; `editor.json` the font, size, theme and the two options. The first time, each language starts with a short example.

**Footprint.** Nothing runs or polls until Run. The window costs what a text view costs; a run costs its runtime's process while it runs. Disk: the snippets and two small scripts; Prettier (about 8 MB) and Pint (about 15 MB with its dependencies) only once someone formats without a project formatter. Highlighting is one pass over the text per edit.

## Acceptance criteria

Checked means verified. How is in each line.

- [x] 1. PHP standalone: output, the last value, an exception's line, a parse error's line, a warning shown as "in snippet on line 2" (`ScratchpadIntegrationTests.phpStandalone` with a real PHP 8.5.11, and by hand with `warren scratch run`).
- [x] 2. TypeScript and JavaScript standalone with Node's type stripping: output, an awaited value, a thrown error's line, a syntax error's line, a `Map` inspected (`ScratchpadIntegrationTests.scriptsStandalone`, real Node 26.13.1).
- [x] 3. A rewrite that does not parse runs the original once, with no value (`ScratchRunnerTests.aRewriteThatDoesNotParseRunsTheOriginal`; the integration test with a `label: 1` statement).
- [x] 4. The time limit ends an endless loop, and Stop (cancelling the run) ends it as stopped (`ScratchRunnerTests`; `ScratchpadIntegrationTests.theTimeLimitEndsALoop` with real Node: about 1 s; CLI `--timeout 2` stopped after 2.1 s).
- [x] 5. Inside a new Laravel project: the app is booted, `config('app.name')` prints, an Eloquent query's SQL and a `DB::select` on the SQLite database return values, and an unknown class reports the snippet line (`ScratchpadIntegrationTests.insideALaravelSite`, a real `laravel/laravel` through 013 and 012, in a temporary Warren folder).
- [x] 6. TypeScript in a site imports with the site as its folder and leaves nothing in the project afterwards (by hand: `warren scratch run --site lara --lang ts` read the site's `package.json`, and no `.warren-scratch` remained; `ScratchRunnerTests.aScriptInASiteRunsFromAHiddenFolderThatIsRemovedAfterwards`).
- [x] 7. Runtime choice: newest installed standalone; the site's version in a site; a proposed version falls back; a missing required version offers that install; nothing installed offers the latest; TypeScript on old Node asks for 22.18 or `tsx`; the project's `tsx` and a Bun site are used (`ScratchResolverTests`).
- [x] 8. Last-statement detection for PHP and scripts, with strings, heredocs, closures, templates, regular expressions, comments, continued lines and declarations, keeping line numbers (`SnippetSourceTests`).
- [x] 9. Code is kept per context with its language, the last selection is restored, and named snippets save, list, load and delete (`ScratchStoreTests`).
- [x] 10. Standalone runs never ask; a site run asks until trusted, declining runs nothing, and Trust is remembered (`ScratchConsentTests`; CLI without `--yes` and no terminal refuses).
- [x] 11. `warren scratch run` prints output and `=> value`, `--json` the fields above, and exits 1 on an error (by hand, all cases in 1, 2, 4, 5, 6).
- [x] 14. Syntax colouring: PHP and script tokens, keywords used as property names, UTF-16 ranges (`SyntaxHighlighterTests`). The colours on screen were not seen (see 12).
- [x] 15. Language recognition: PHP, TypeScript and JavaScript snippets are recognised, unclear ones change nothing (`LanguageGuessTests`). The switch in the window and the hand override were not exercised in the window (see 12).
- [x] 16. Formatter choice prefers the project's Pint, then PHP-CS-Fixer, then Warren's Pint; the project's Prettier, then Warren's (`ScratchFormatterTests`). Real runs: Warren's Pint installed with Warren's Composer and formatted PHP, a PHP syntax error threw and left the code alone, Warren's Prettier installed with Warren's npm and formatted TypeScript, and a Laravel project's own Pint applied its preset (imports a class) (`ScratchpadIntegrationTests`, and by hand with `warren scratch format`).
- [x] 17. Editor settings are kept, and a file from an older version still reads with the missing fields at their defaults (`EditorSettingsTests`). The app wrote `editor.json` with the defaults at launch. The appearance panel, its live preview, ⌥⇧F and Format were not seen (see 12).
- [ ] 12. The window: opened with `WARREN_OPEN=scratchpad` in the running app (isolated `WARREN_HOME`), the window "Scratchpad" appeared and the last selection was written; the app was quit right after. **Not verified:** pressing Run in the window, the output pane, the approval sheet, Install, Snippets, ⌘↩ and ⌥⇧F in the editor, the colours, the appearance panel and language switching. This session had no screen recording permission, and the accessibility scripts could read the window's title but not its contents, so nothing inside the window was seen. The model behind it is the same core code the CLI and tests use.
- [x] 13. `./scripts/check.sh` passes (340 tests). Integration tests are opt-in (`WARREN_INTEGRATION=1`) and passed: 4 tests, about 31 s with downloads (PHP, Node, Laravel's packages, Pint, Prettier).

## Test plan

- **Unit:** `SyntaxHighlighterTests`, `LanguageGuessTests`, `ScratchFormatterTests` (choice, wrapping, messages, a failing formatter), `EditorSettingsTests`, `SnippetSourceTests` (rewriting), `ScratchResolverTests` (runtime choice, approval text), `ScratchStoreTests`, `ScratchRunnerTests` (a fake executor that writes the result file: command shape, files written and removed, output cleaning, the retry, time limit, stop), `ScratchConsentTests`.
- **Integration** (`WARREN_INTEGRATION=1 swift test --filter ScratchpadIntegrationTests`): installs PHP and Node into a temporary Warren folder and runs real snippets; creates a Laravel project and runs snippets in it.
- **Manual in the running app:** open the window from the toolbar and from a site, run each language, Stop a loop, approve and trust a site, install a missing runtime, save and reopen a snippet, quit and reopen (code restored); change font, size and theme and watch the preview and editor; switch the system to dark with Automatic; Format and ⌥⇧F with a project formatter and without; paste PHP into a TypeScript editor and see it switch, then override it.

## Rollout

New: `config/scratchpad/` (snippets, `editor.json`) and `cache/scratchpad/` (run files, `tools/prettier-<version>`, `tools/pint-<version>`) under Warren's folder, created on first use. A site's trust list may gain one entry per kind of scratch run (`["php", "bootstrap/app.php", "<snippet>"]`), additive like 012's. While a script snippet runs in a site, `<site>/.warren-scratch/` exists with a `.gitignore` of `*`. Nothing migrates.

## Open questions

Recommendations first. Decided with the reviewer when approving.

1. **Own runner, not tinker/PsySH** (see Prior art). The boot sequence is tinker's.
2. **Node's type stripping, then the project's `tsx`**, no `tsx` download for standalone runs. Enums and namespaces need `tsx` in the project.
3. **Snippet file for scripts in a site** in `<site>/.warren-scratch/`, removed after each run. The alternative, a loader hook that resolves imports from the site, is more code for the same result.
4. **Lexical colouring now, tree-sitter later if needed.** Tree-sitter is the upgrade path when grammar-aware colouring or folding is wanted.
5. **Approval per window session** with Trust to remember it; no approval for standalone runs.
6. **Formatters and consent.** Warren's own Prettier and Pint are installed on first use without a question, like runtimes; they run no project code. A project's own formatter is project code, so formatting in a site asks through the same site approval as running (once per window session, or never once trusted).
