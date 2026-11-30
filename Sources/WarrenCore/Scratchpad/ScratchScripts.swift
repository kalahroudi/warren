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

    (static function (): void {
        $state = (object) [
            'hasValue' => false, 'value' => null, 'error' => null, 'started' => hrtime(true), 'ended' => null,
        ];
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
      writeFileSync(resultFile, JSON.stringify({
        hasValue,
        value: hasValue ? inspect(globalThis.__warrenValue, { depth: 4, colors: false, maxArrayLength: 200, breakLength: 100 }) : null,
        error,
        durationMs: performance.now() - started,
        memoryBytes,
      }));
    });

    """#
}
