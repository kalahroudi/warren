# 051 · Scratchpad results: line values, tables, queries, logs, previews, tabs and a command palette

Status: Implemented, pending the in-window check · Phase 4 · Depends on: 047 · Amends: 047 (one snippet per context)

## Goal

A run shows more than printed output and the last value:
- each top-level line's value, at the end of its line;
- the last value as a table when it is a list of records, and as an expandable tree;
- in a Laravel app, the SQL the snippet ran, with bindings and timings, and what it logged;
- a rendered preview when the value is a mail, a view, a response or an HTML page.

Each context keeps several snippets in tabs, and a command palette (⌘⇧P) reaches everything by typing.

## Non-goals

- Running a snippet on another machine (SSH, containers, serverless platforms). Warren runs local sites.
- Drivers for other frameworks (WordPress, Symfony, Statamic, Magento). The runner's boot step is where one would go; none is added here.
- A log viewer for the site's log files. The Logs tab shows what this run logged, which is what a snippet author wants to see.
- MCP changes. A run's JSON (`warren scratch run --json`) gains the new fields, so an agent tool built on 047's shape (021) gets them too.

## App surface

- **Line values:** after a run, each top-level expression's value appears after its line in a quiet colour (`⇢ 5`, `⇢ [1,2,3]`, `⇢ Illuminate\Support\Collection (3)`). They disappear as soon as the code changes. Turn them off with **Show each line's value after a run** in the "Aa" panel.
- **Result views:** when a run has more than printed output, a segmented control above the output offers what applies:
  - **Output**: as before.
  - **Table**: a list of records or models, one column per key.
  - **Tree**: lists, maps and objects that open to their entries.
  - **Queries (n)**: each SQL statement with its bindings, time and connection, plus the total.
  - **Logs (n)**: level, message and context.
  - **Preview**: the HTML rendered, with scripts off and links blocked.
- **Tabs:** a tab bar above the editor. **+** (⌘T) adds a snippet, clicking switches, × closes. Tabs belong to a context, and each keeps its own code and language.
- **Command palette (⌘⇧P):** Run, Stop, Format, Clear, new, close and switch tabs, switch language, run standalone or in each site, open each saved snippet, write code and explain an error (050), Refresh Laravel suggestions (049), and the two editor toggles. Typing filters by words, ↑↓ move, Return runs, Esc closes.
- **CLI:** `warren scratch run --json` includes `lines`, `structured`, `queries`, `logs` and `html`.

## Prior art

Surveyed 2026-12-01.

| Option | Verdict |
|---|---|
| **Laravel's own events**: `Illuminate\Database\Events\QueryExecuted` (what `DB::listen` registers) and `Illuminate\Log\Events\MessageLogged` | **Used** for queries and logs. Listening on the app's event dispatcher after boot catches exactly this run's queries and messages, with no package installed and no log file read. |
| Laravel Telescope, Debugbar, Clockwork | Not used: each is a package installed into the project (changing its `composer.json`) and stores entries in the database or files. The two events give what a snippet needs. |
| **Eloquent's `toArray()`**, Collection's `all()`, `Arrayable` and `JsonSerializable` | **Used** to turn the last value into the tree, so models show their attributes (hidden ones stay hidden) and collections their items. Plain objects show public properties. |
| **`Mailable::render()`, `View::render()`, Symfony `Response::getContent()`, `Htmlable::toHtml()`** | **Used** for the preview. Rendering is the snippet's own code running in the approved run. |
| **WKWebView** with `allowsContentJavaScript = false`, a non-persistent data store and link navigation cancelled | **Used** for the preview. |
| A grid component library for the table | Not used: SwiftUI's `Grid` in a two-way scroll view shows 500 rows of text, which is the limit the runner sends. |
| **Per-line values by rewriting statements** | **Own code**, on 047's statement scanner. Each earlier top-level expression is wrapped where it stands, so line numbers stay. For example, `$a = 5;` becomes `__warren_line(1, ($a = 5));`, and `b + 1;` becomes `globalThis.__warrenLine(3, (b + 1));`. A wrap that does not parse falls back to the original code, as 047's rewrite of the last statement does, so the cost is a missing value, never a wrong result. |

## Behavior

**Line values.**
- **Which lines:** every top-level expression statement except the last, numbered by its first line. The last one keeps 047's value box.
- **What is shown:** values are short: scalars as written, arrays as compact JSON up to 100 characters, objects by class (with a count when countable), dates as text; script values through `util.inspect` on one line. Null and undefined are not shown.
- **Limits:** at most 500 lines are kept.
- **Display:** values are drawn after the line's text and are not part of it; any edit hides them until the next run.

**The value tree.**
- **Limits:** depth 4, 100 entries per level, 2,000 nodes in all, and strings cut at 2,000 characters.
- **Table:** a list or map whose entries are all records becomes a table: the union of their keys up to 40 columns, the first 500 rows.

**Queries and logs** (Laravel only):
- **Captured from:** the app's event dispatcher, from the end of boot to the end of the run, at most 500 of each.
- **Format:** bindings are shown as PHP literals (dates as `Y-m-d H:i:s`); log context as JSON.

**Preview:** produced for a `Mailable`, a `MailMessage`, a `View`, a `Response` whose content type is HTML, an `Htmlable`, or a string that starts with `<!doctype html` or `<html`; up to 2 MB.

**Tabs.**
- **Where they are kept:** `config/scratchpad/tabs/<context>.json` holds a context's tabs (id, name) and the one open. The first tab's code is the context's file from 047 (`last/<context>.<ext>`), so nothing moves. Other tabs are `last/<context>~<id>.<ext>`.
- **Closing:** removes the tab's file; the last tab cannot be closed.
- **Names:** new tabs are "Snippet n".

**Footprint.** The runner does the extra work only after the snippet ends (the tree and preview) or as it runs (two event listeners in Laravel). The window holds one result.

## Acceptance criteria

Checked means verified. How is in each line.

- [x] 1. The rewrite: earlier expressions in PHP and TypeScript wrapped with their line numbers, declarations and output statements left alone, a multi-line statement numbered from its first line, and the last statement as in 047 (`LineValueRewriteTests`).
- [x] 2. Tables from records with the union of their keys; scalars and mixed lists are not tables; reports with the new fields decode (`ValueNodeTests`).
- [x] 3. Tabs are added, closed and kept per context; the first tab's file is the 047 file; a closed tab's file is removed (`ScratchTabsTests`).
- [x] 4. Real runtimes, standalone (`ScratchInsightsIntegrationTests.standalone`, 34 s):
  - PHP line values;
  - a PHP table;
  - a TypeScript line value with `console.log` left out;
  - a `Map` tree;
  - an HTML string preview;
  - a rewrite that does not parse still runs once.
- [x] 5. A new Laravel app (`ScratchInsightsIntegrationTests.insideALaravelSite`, 29 s):
  - `Log::info` is captured with its context;
  - two queries are captured, with bindings;
  - line values for lines 2 and 3;
  - a Collection becomes a tree and a table;
  - `view('welcome')` renders HTML for the preview.
- [ ] 6. The window: line values drawn after lines, the result views, tabs, and the palette. **Not verified:** the screen was locked when the build was ready (2026-12-01), so the window could not be shown or captured. The app builds and its views compile; the data behind each view is covered by 4 and 5.
- [x] 7. `scripts/check.sh` passes.

## Test plan

- **Unit:** `LineValueRewriteTests`, `ValueNodeTests`, `ScratchTabsTests`.
- **Integration** (`WARREN_INTEGRATION=1 swift test --filter ScratchInsightsIntegrationTests`).
- **Manual:**
  - Run a multi-line PHP snippet and see the values after each line; edit and see them go.
  - Return a collection of models and use Table and Tree.
  - Run queries and a `Log::info` in a Laravel site, and check Queries and Logs.
  - Return `view('welcome')` and open Preview.
  - Add, switch and close tabs (⌘T).
  - ⌘⇧P, type "php", press Return.

## Rollout

New: `config/scratchpad/tabs/` and `editor.json`'s `showLineValues` (missing reads as on). The run report gains optional fields; nothing migrates and older files read as before.

## Open questions

None.
