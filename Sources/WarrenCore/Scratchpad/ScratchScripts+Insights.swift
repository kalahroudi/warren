// SPDX-License-Identifier: Apache-2.0

import Foundation

extension ScratchScripts {
    /// PHP functions the runner defines for spec 051: a line's short value (`__warren_line`, called by the rewritten
    /// snippet), the value as a tree, and HTML for the preview. `instanceof` with a class that is not installed is
    /// simply false, so they work with or without Laravel.
    static let phpInsightFunctions = #"""
    // A value in one line, for the end of its line in the editor.
    function __warren_short(mixed $value): string
    {
        $cut = static fn (string $text, int $length): string => strlen($text) > $length ? substr($text, 0, $length) . '…' : $text;
        return match (true) {
            $value === null => 'null',
            is_bool($value) => $value ? 'true' : 'false',
            is_int($value), is_float($value) => var_export($value, true),
            is_string($value) => var_export($cut($value, 80), true),
            is_array($value) => (static function () use ($value, $cut): string {
                $json = json_encode($value, JSON_UNESCAPED_UNICODE | JSON_UNESCAPED_SLASHES | JSON_PARTIAL_OUTPUT_ON_ERROR);
                return $json !== false && strlen($json) <= 100 ? $json : 'array(' . count($value) . ')';
            })(),
            $value instanceof \Closure => 'Closure',
            $value instanceof \UnitEnum => get_class($value) . '::' . $value->name,
            $value instanceof \DateTimeInterface => get_class($value) . ' ' . $value->format('Y-m-d H:i:s'),
            $value instanceof \Countable => get_class($value) . ' (' . count($value) . ')',
            is_object($value) => get_class($value),
            default => get_debug_type($value),
        };
    }

    // Called by the rewritten snippet for each earlier top-level expression: keeps the value with its line.
    function __warren_line(int $line, mixed $value): mixed
    {
        if ($value !== null && count($GLOBALS['__warren_lines'] ?? []) < 500) {
            $GLOBALS['__warren_lines'][] = ['line' => $line, 'value' => __warren_short($value)];
        }
        return $value;
    }

    // The value as a tree of entries, for the table and tree views. Eloquent models and collections become arrays.
    function __warren_tree(mixed $value, int $depth, int &$budget): array
    {
        $budget--;
        if ($value === null) return ['kind' => 'null', 'text' => 'null'];
        if (is_bool($value)) return ['kind' => 'bool', 'text' => $value ? 'true' : 'false'];
        if (is_int($value) || is_float($value)) return ['kind' => 'number', 'text' => var_export($value, true)];
        if (is_string($value)) return ['kind' => 'string', 'text' => strlen($value) > 2000 ? substr($value, 0, 2000) . '…' : $value];
        if (!is_array($value) && !is_object($value)) return ['kind' => 'string', 'text' => get_debug_type($value)];
        $label = is_object($value) ? get_class($value) : null;
        $kind = 'object';
        if (is_array($value)) {
            $items = $value;
            $kind = array_is_list($value) ? 'list' : 'map';
        } elseif ($value instanceof \UnitEnum) {
            return ['kind' => 'string', 'label' => $label, 'text' => $label . '::' . $value->name];
        } elseif ($value instanceof \DateTimeInterface) {
            return ['kind' => 'string', 'label' => $label, 'text' => $value->format('Y-m-d H:i:s T')];
        } elseif ($value instanceof \Closure) {
            return ['kind' => 'string', 'label' => 'Closure', 'text' => 'Closure'];
        } elseif ($value instanceof \Illuminate\Database\Eloquent\Model) {
            $items = $value->toArray();
        } elseif ($value instanceof \Illuminate\Support\Collection) {
            $items = $value->all();
            $kind = array_is_list($items) ? 'list' : 'map';
        } elseif ($value instanceof \Illuminate\Contracts\Support\Arrayable) {
            $items = $value->toArray();
        } elseif ($value instanceof \JsonSerializable) {
            $items = $value->jsonSerialize();
            if (!is_array($items)) {
                return __warren_tree($items, $depth, $budget);
            }
        } else {
            $items = get_object_vars($value);
        }
        $node = ['kind' => $kind, 'label' => $label, 'count' => count($items)];
        if ($depth >= 4 || $budget <= 0) return $node;
        $node['entries'] = [];
        foreach ($items as $key => $item) {
            if (count($node['entries']) >= 100) break;
            $node['entries'][] = ['key' => (string) $key, 'value' => __warren_tree($item, $depth + 1, $budget)];
        }
        return $node;
    }

    // HTML for a mail, a view, a response or an HTML string, for the preview.
    function __warren_html(mixed $value): ?string
    {
        try {
            $html = match (true) {
                $value instanceof \Illuminate\Mail\Mailable => $value->render(),
                $value instanceof \Illuminate\Notifications\Messages\MailMessage => (string) $value->render(),
                $value instanceof \Illuminate\Contracts\View\View => $value->render(),
                $value instanceof \Symfony\Component\HttpFoundation\Response
                    && str_contains((string) $value->headers->get('Content-Type', 'text/html'), 'html') => (string) $value->getContent(),
                $value instanceof \Illuminate\Contracts\Support\Htmlable => $value->toHtml(),
                is_string($value) && preg_match('/^\s*<(!doctype html|html[\s>])/i', $value) === 1 => $value,
                default => null,
            };
        } catch (\Throwable $error) {
            return null;
        }
        return is_string($html) && strlen($html) <= 2000000 ? $html : null;
    }


    """#
}
