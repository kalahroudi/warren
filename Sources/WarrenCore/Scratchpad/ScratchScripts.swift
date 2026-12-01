// SPDX-License-Identifier: Apache-2.0

import Foundation

/// The two small programs Warren writes next to a run: a PHP runner that evaluates the snippet, and a module Node and
/// Bun load before the snippet. Both write the same result file: the value of the last statement, the error, the run
/// time and the peak memory. Output is left alone, so what the snippet prints reaches the output pane as it is.
enum ScratchScripts {
    /// Evaluates `WARREN_SCRATCH_CODE` after loading the project's autoloader (`autoload`) or booting its Laravel app
    /// the way `artisan tinker` does (`laravel`). A parse error in the rewritten code runs `WARREN_SCRATCH_FALLBACK`
    /// instead. The snippet's scope holds only `$__code`.
    static let phpRunner = #"""
    <?php
    // Written by Warren for its scratchpad. Runs one snippet and writes its result as JSON.

    function __warren_evaluate(string $__code)
    {
        return eval($__code);
    }

    """# + phpInsightFunctions + #"""
    (static function (): void {
        $state = (object) [
            'hasValue' => false, 'value' => null, 'error' => null, 'started' => hrtime(true), 'ended' => null,
            'structured' => null, 'html' => null,
        ];
        $GLOBALS['__warren_lines'] = [];
        $GLOBALS['__warren_queries'] = [];
        $GLOBALS['__warren_logs'] = [];
        $resultFile = (string) getenv('WARREN_SCRATCH_RESULT');
        $snippetLine = static function (Throwable $error): ?int {
            if (str_contains($error->getFile(), "eval()'d code")) {
                return $error->getLine();
            }
            foreach ($error->getTrace() as $frame) {
                if (isset($frame['file'], $frame['line']) && str_contains($frame['file'], "eval()'d code")) {
                    return $frame['line'];
                }
            }
            return null;
        };
        $describe = static function (Throwable $error) use ($snippetLine): array {
            $line = $snippetLine($error);
            $location = null;
            if (!str_contains($error->getFile(), "eval()'d code")) {
                $file = $error->getFile();
                $folder = getcwd() . '/';
                $location = (str_starts_with($file, $folder) ? substr($file, strlen($folder)) : $file) . ':' . $error->getLine();
            }
            return ['type' => get_class($error), 'message' => $error->getMessage(), 'line' => $line, 'location' => $location];
        };
        $dump = static function (mixed $value): string {
            if (class_exists(\Symfony\Component\VarDumper\Cloner\VarCloner::class)
                && class_exists(\Symfony\Component\VarDumper\Dumper\CliDumper::class)) {
                $dumper = new \Symfony\Component\VarDumper\Dumper\CliDumper();
                $dumper->setColors(false);
                return rtrim((string) $dumper->dump((new \Symfony\Component\VarDumper\Cloner\VarCloner())->cloneVar($value), true));
            }
            if (is_scalar($value) || $value === null) {
                return var_export($value, true);
            }
            return rtrim(print_r($value, true));
        };

        register_shutdown_function(static function () use ($state, $resultFile): void {
            $ended = $state->ended ?? hrtime(true);
            $last = error_get_last();
            if ($state->error === null && $last !== null
                && in_array($last['type'], [E_ERROR, E_PARSE, E_CORE_ERROR, E_COMPILE_ERROR, E_USER_ERROR], true)) {
                $inSnippet = str_contains($last['file'], "eval()'d code");
                $state->error = [
                    'type' => 'Fatal error', 'message' => $last['message'],
                    'line' => $inSnippet ? $last['line'] : null, 'location' => $inSnippet ? null : $last['file'] . ':' . $last['line'],
                ];
            }
            file_put_contents($resultFile, json_encode([
                'hasValue' => $state->hasValue,
                'value' => $state->value,
                'error' => $state->error,
                'durationMs' => ($ended - $state->started) / 1e6,
                'memoryBytes' => memory_get_peak_usage(true),
                'lines' => $GLOBALS['__warren_lines'] ?? [],
                'structured' => $state->structured,
                'queries' => $GLOBALS['__warren_queries'] ?? [],
                'logs' => $GLOBALS['__warren_logs'] ?? [],
                'html' => $state->html,
            ], JSON_INVALID_UTF8_SUBSTITUTE | JSON_PARTIAL_OUTPUT_ON_ERROR));
        });

        $boot = getenv('WARREN_SCRATCH_BOOT') ?: 'none';
        try {
            if ($boot === 'autoload' || $boot === 'laravel') {
                require getcwd() . '/vendor/autoload.php';
            }
            if ($boot === 'laravel') {
                $app = require getcwd() . '/bootstrap/app.php';
                $app->make(\Illuminate\Contracts\Console\Kernel::class)->bootstrap();
                // The snippet's queries and log messages, for their tabs (spec 051).
                $app['events']->listen(\Illuminate\Database\Events\QueryExecuted::class, static function ($query): void {
                    if (count($GLOBALS['__warren_queries']) >= 500) return;
                    $GLOBALS['__warren_queries'][] = [
                        'sql' => $query->sql,
                        'bindings' => array_map(static fn ($binding) => match (true) {
                            $binding instanceof \DateTimeInterface => $binding->format('Y-m-d H:i:s'),
                            is_scalar($binding) || $binding === null => var_export($binding, true),
                            default => get_debug_type($binding),
                        }, $query->bindings),
                        'timeMs' => (float) $query->time,
                        'connection' => $query->connectionName,
                    ];
                });
                $app['events']->listen(\Illuminate\Log\Events\MessageLogged::class, static function ($event): void {
                    if (count($GLOBALS['__warren_logs']) >= 500) return;
                    $GLOBALS['__warren_logs'][] = [
                        'level' => (string) $event->level,
                        'message' => (string) $event->message,
                        'context' => $event->context === [] ? null
                            : json_encode($event->context, JSON_UNESCAPED_SLASHES | JSON_PARTIAL_OUTPUT_ON_ERROR),
                    ];
                });
            }
        } catch (Throwable $error) {
            $state->error = ['type' => get_class($error), 'message' => 'Loading the project failed: ' . $error->getMessage(),
                'line' => null, 'location' => $error->getFile() . ':' . $error->getLine()];
            exit(1);
        }

        $code = (string) file_get_contents((string) getenv('WARREN_SCRATCH_CODE'));
        $fallback = getenv('WARREN_SCRATCH_FALLBACK');
        $captures = getenv('WARREN_SCRATCH_CAPTURES') === '1';
        $state->started = hrtime(true);
        try {
            try {
                $value = __warren_evaluate($code);
            } catch (ParseError $error) {
                if ($fallback === false || $fallback === '') {
                    throw $error;
                }
                $captures = false;
                $value = __warren_evaluate((string) file_get_contents($fallback));
            }
            $state->ended = hrtime(true);
            if ($captures && $value !== null) {
                $state->hasValue = true;
                $state->value = $dump($value);
                $budget = 2000;
                $state->structured = __warren_tree($value, 0, $budget);
                $state->html = __warren_html($value);
            }
        } catch (Throwable $error) {
            $state->ended = hrtime(true);
            $state->error = $describe($error);
            exit(1);
        }
    })();

    """#

    /// Loaded before the snippet (the snippet's first line imports it). Records the first uncaught error, and on exit
    /// writes the value the rewritten last statement left in `globalThis.__warrenValue`.
    static let scriptPrelude = #"""
    // Written by Warren for its scratchpad. Loaded before one snippet; writes its result as JSON.
    import { inspect } from "node:util";
    import { writeFileSync } from "node:fs";

    const resultFile = process.env.WARREN_SCRATCH_RESULT;
    const snippetFile = process.env.WARREN_SCRATCH_FILE ?? "";
    const started = performance.now();
    let error = null;
    const lines = [];

    // A value in one line, for the end of its line in the editor.
    const short = (value) => {
      const text = inspect(value, { depth: 1, colors: false, breakLength: Infinity, maxArrayLength: 20, maxStringLength: 80 });
      return text.length > 120 ? text.slice(0, 119) + "…" : text;
    };
    // Called by the rewritten snippet for each earlier top-level expression.
    globalThis.__warrenLine = (line, value) => {
      if (value !== undefined && lines.length < 500) lines.push({ line, value: short(value) });
      return value;
    };

    // The value as a tree of entries, for the table and tree views.
    let budget = 2000;
    const tree = (value, depth) => {
      budget--;
      if (value === null) return { kind: "null", text: "null" };
      if (value === undefined) return { kind: "null", text: "undefined" };
      const type = typeof value;
      if (type === "string") return { kind: "string", text: value.length > 2000 ? value.slice(0, 2000) + "…" : value };
      if (type === "number" || type === "bigint") return { kind: "number", text: String(value) };
      if (type === "boolean") return { kind: "bool", text: String(value) };
      if (type === "function") return { kind: "string", label: "function", text: `[Function ${value.name || "anonymous"}]` };
      if (type !== "object") return { kind: "string", text: String(value) };
      if (value instanceof Date) return { kind: "string", label: "Date", text: isNaN(value) ? "Invalid Date" : value.toISOString() };
      const name = value.constructor?.name;
      const label = name && name !== "Object" && name !== "Array" ? name : null;
      let items;
      let kind = "object";
      if (Array.isArray(value)) {
        items = value.map((item, index) => [String(index), item]);
        kind = "list";
      } else if (value instanceof Map) {
        items = [...value.entries()].map(([key, item]) => [typeof key === "string" ? key : inspect(key), item]);
        kind = "map";
      } else if (value instanceof Set) {
        items = [...value].map((item, index) => [String(index), item]);
        kind = "list";
      } else {
        items = Object.entries(value);
      }
      const node = { kind, label, count: items.length };
      if (depth >= 4 || budget <= 0) return node;
      node.entries = items.slice(0, 100).map(([key, item]) => ({ key, value: tree(item, depth + 1) }));
      return node;
    };

    const snippetLine = (stack) => {
      for (const line of String(stack ?? "").split("\n")) {
        const at = line.indexOf(snippetFile + ":");
        if (snippetFile && at >= 0) {
          const match = line.slice(at + snippetFile.length + 1).match(/^(\d+)/);
          if (match) return Number(match[1]);
        }
      }
      return null;
    };

    process.on("uncaughtException", (thrown) => {
      if (error === null) {
        const isError = thrown instanceof Error;
        error = {
          type: isError ? thrown.name : typeof thrown,
          message: isError ? thrown.message : inspect(thrown),
          line: isError ? snippetLine(thrown.stack) : null,
          location: null,
        };
      }
      process.exitCode = 1;
    });

    process.on("exit", () => {
      const hasValue = Object.hasOwn(globalThis, "__warrenValue") && globalThis.__warrenValue !== undefined;
      let memoryBytes = null;
      try {
        memoryBytes = process.resourceUsage().maxRSS * 1024;
      } catch {}
      let structured = null;
      let html = null;
      if (hasValue) {
        try {
          structured = tree(globalThis.__warrenValue, 0);
        } catch {}
        const value = globalThis.__warrenValue;
        if (typeof value === "string" && /^\s*<(!doctype html|html[\s>])/i.test(value) && value.length <= 2000000) {
          html = value;
        }
      }
      writeFileSync(resultFile, JSON.stringify({
        lines,
        structured,
        html,
        hasValue,
        value: hasValue ? inspect(globalThis.__warrenValue, { depth: 4, colors: false, maxArrayLength: 200, breakLength: 100 }) : null,
        error,
        durationMs: performance.now() - started,
        memoryBytes,
      }));
    });

    """#
}
