// SPDX-License-Identifier: Apache-2.0

import Foundation

public enum LaravelStubsError: Error, Equatable, LocalizedError, Sendable {
    case notLaravel
    case failed(String)

    public var errorDescription: String? {
        switch self {
        case .notLaravel: "Laravel suggestions need a Laravel app with its packages installed."
        case let .failed(message): "Could not read the Laravel app for suggestions: \(message)"
        }
    }
}

/// Reads a Laravel app's facades and models for suggestions: a short PHP script runs in the booted app (with the
/// scratchpad's runner, so with the same approval as a snippet) and writes a stubs file that phpactor adds to the
/// real classes. Each facade gets its root class's public methods as static methods; each Eloquent model its table's
/// columns as `@property` lines, its relations as `@property-read` lines, and the common query methods. See spec 049.
public struct LaravelStubs: Sendable {
    public let paths: WarrenPaths
    private let executor: any CommandExecuting

    public init(paths: WarrenPaths, executor: any CommandExecuting = ProcessGroupExecutor()) {
        self.paths = paths
        self.executor = executor
    }

    public func file(for context: ScratchContext) -> URL {
        ScratchCompleter(paths: paths).stubsFile(for: context)
    }

    /// Writes the stubs file for the setup's site and returns a summary ("12 facades, 8 models").
    @discardableResult
    public func generate(setup: ScratchSetup) async throws -> String {
        guard setup.boot == .laravel else { throw LaravelStubsError.notLaravel }
        let target = file(for: setup.context)
        try FileManager.default.createDirectory(
            at: target.deletingLastPathComponent(),
            withIntermediateDirectories: true
        )
        let partial = target.appendingPathExtension("partial")
        try? FileManager.default.removeItem(at: partial)
        let aliases = ScratchCompleter(paths: paths).aliasesFolder(for: setup.context)
        try FileManager.default.createDirectory(at: aliases, withIntermediateDirectories: true)
        let code = "$__warrenStubs = \(ComposerAutoload.quote(partial.path));\n"
            + "$__warrenAliasFile = \(ComposerAutoload.quote(aliases.appendingPathComponent("aliases.php").path));\n"
            + Self.script
        let result = try await ScratchRunner(paths: paths, executor: executor).run(code, setup: setup, timeout: 120)
        if let error = result.error {
            throw LaravelStubsError.failed(error.message)
        }
        guard FileManager.default.fileExists(atPath: partial.path) else {
            throw LaravelStubsError
                .failed(result.output.suffix(3).joined(separator: " ").ifEmpty("nothing was written"))
        }
        try? FileManager.default.removeItem(at: target)
        try FileManager.default.moveItem(at: partial, to: target)
        return result.value.map { $0.trimmingCharacters(in: CharacterSet(charactersIn: "\"'")) } ?? "done"
    }

    /// Runs as a snippet in the booted app. `$__warrenStubs` is the file to write.
    static let script = #"""
    $__warrenType = static function (?ReflectionType $type, ReflectionClass $owner): string {
        if ($type === null) {
            return 'mixed';
        }
        if ($type instanceof ReflectionUnionType || $type instanceof ReflectionIntersectionType) {
            $glue = $type instanceof ReflectionUnionType ? '|' : '&';
            $names = [];
            foreach ($type->getTypes() as $inner) {
                $name = $inner instanceof ReflectionNamedType ? $inner->getName() : 'mixed';
                $names[] = $inner instanceof ReflectionNamedType && !$inner->isBuiltin() ? '\\' . ltrim($name, '\\') : $name;
            }
            return implode($glue, $names);
        }
        $name = $type->getName();
        if (in_array($name, ['self', 'static'], true)) {
            $name = '\\' . $owner->getName();
        } elseif (!$type->isBuiltin()) {
            $name = '\\' . ltrim($name, '\\');
        }
        return ($type->allowsNull() && $name !== 'mixed' && $name !== 'null' ? '?' : '') . $name;
    };
    $__warrenParams = static function (ReflectionMethod $method) use ($__warrenType): string {
        $parts = [];
        foreach ($method->getParameters() as $parameter) {
            $text = '';
            if ($parameter->hasType()) {
                $text .= $__warrenType($parameter->getType(), $method->getDeclaringClass()) . ' ';
            }
            $text .= ($parameter->isVariadic() ? '...' : '') . '$' . $parameter->getName();
            if ($parameter->isOptional() && !$parameter->isVariadic()) {
                $text .= ' = null';
            }
            $parts[] = $text;
        }
        return implode(', ', $parts);
    };
    $__warrenLines = ['<?php', '// Written by Warren from the booted app, for scratchpad suggestions. Safe to delete.', ''];
    $__warrenBlock = static function (string $class, array $doc, array $body) use (&$__warrenLines): void {
        $position = strrpos($class, '\\');
        $namespace = $position === false ? '' : substr($class, 0, $position);
        $short = $position === false ? $class : substr($class, $position + 1);
        $__warrenLines[] = 'namespace ' . $namespace . ' {';
        if ($doc !== []) {
            $__warrenLines[] = '    /**';
            foreach ($doc as $line) {
                $__warrenLines[] = '     * ' . $line;
            }
            $__warrenLines[] = '     */';
        }
        $__warrenLines[] = '    class ' . $short . ' {';
        foreach ($body as $line) {
            $__warrenLines[] = '        ' . $line;
        }
        $__warrenLines[] = '    }';
        $__warrenLines[] = '}';
        $__warrenLines[] = '';
    };

    // Facades: the root class's public methods, as static methods on the facade.
    $__warrenFacades = 0;
    $__warrenAliases = array_merge((array) config('app.aliases', []), \Illuminate\Foundation\AliasLoader::getInstance()->getAliases());
    foreach (array_unique(array_values($__warrenAliases)) as $__warrenFacade) {
        try {
            if (!is_string($__warrenFacade) || !class_exists($__warrenFacade)
                || !is_subclass_of($__warrenFacade, \Illuminate\Support\Facades\Facade::class)) {
                continue;
            }
            $__warrenRoot = $__warrenFacade::getFacadeRoot();
            if (!is_object($__warrenRoot)) {
                continue;
            }
            $__warrenClass = new ReflectionClass($__warrenRoot);
            $__warrenBody = [];
            foreach ($__warrenClass->getMethods(ReflectionMethod::IS_PUBLIC) as $__warrenMethod) {
                if ($__warrenMethod->isStatic() || str_starts_with($__warrenMethod->getName(), '__')) {
                    continue;
                }
                $__warrenBody[] = '/** @return ' . $__warrenType($__warrenMethod->getReturnType(), $__warrenClass) . ' */';
                $__warrenBody[] = 'public static function ' . $__warrenMethod->getName() . '(' . $__warrenParams($__warrenMethod) . ') {}';
            }
            $__warrenBlock(ltrim($__warrenFacade, '\\'), ['@see \\' . $__warrenClass->getName()], $__warrenBody);
            $__warrenFacades++;
        } catch (\Throwable $__warrenError) {
            continue;
        }
    }

    // Models: classes under the app folder that extend Eloquent's Model.
    $__warrenModels = 0;
    $__warrenNamespace = app()->getNamespace();
    $__warrenFolder = app_path();
    $__warrenFiles = is_dir($__warrenFolder)
        ? new RecursiveIteratorIterator(new RecursiveDirectoryIterator($__warrenFolder, FilesystemIterator::SKIP_DOTS))
        : [];
    $__warrenColumnType = static function (string $type): string {
        $type = strtolower($type);
        return match (true) {
            $type === 'tinyint(1)', str_contains($type, 'bool') => 'bool',
            str_contains($type, 'int') => 'int',
            str_contains($type, 'decimal'), str_contains($type, 'numeric'), str_contains($type, 'float'),
            str_contains($type, 'double'), str_contains($type, 'real') => 'float',
            str_contains($type, 'date'), str_contains($type, 'time') => '\\Illuminate\\Support\\Carbon',
            str_contains($type, 'json') => 'array',
            default => 'string',
        };
    };
    $__warrenCastType = static function (string $cast): ?string {
        $base = strtolower(explode(':', $cast)[0]);
        return match ($base) {
            'int', 'integer', 'timestamp' => 'int',
            'real', 'float', 'double', 'decimal' => 'float',
            'bool', 'boolean' => 'bool',
            'string', 'encrypted', 'hashed' => 'string',
            'array', 'json', 'encrypted:array' => 'array',
            'object' => 'object',
            'collection', 'encrypted:collection' => '\\Illuminate\\Support\\Collection',
            'date', 'datetime', 'custom_datetime' => '\\Illuminate\\Support\\Carbon',
            'immutable_date', 'immutable_datetime', 'immutable_custom_datetime' => '\\Carbon\\CarbonImmutable',
            default => class_exists($cast) || enum_exists($cast) ? '\\' . ltrim($cast, '\\') : null,
        };
    };
    foreach ($__warrenFiles as $__warrenFile) {
        try {
            if (!$__warrenFile->isFile() || $__warrenFile->getExtension() !== 'php') {
                continue;
            }
            $__warrenRelative = substr($__warrenFile->getPathname(), strlen($__warrenFolder) + 1, -4);
            $__warrenModel = $__warrenNamespace . str_replace('/', '\\', $__warrenRelative);
            if (!class_exists($__warrenModel) || !is_subclass_of($__warrenModel, \Illuminate\Database\Eloquent\Model::class)) {
                continue;
            }
            $__warrenClass = new ReflectionClass($__warrenModel);
            if ($__warrenClass->isAbstract()) {
                continue;
            }
            $__warrenInstance = new $__warrenModel();
            $__warrenDoc = [];
            $__warrenCasts = $__warrenInstance->getCasts();
            try {
                $__warrenSchema = \Illuminate\Support\Facades\Schema::connection($__warrenInstance->getConnectionName());
                $__warrenColumns = method_exists($__warrenSchema, 'getColumns')
                    ? $__warrenSchema->getColumns($__warrenInstance->getTable())
                    : array_map(fn ($name) => ['name' => $name, 'type_name' => 'string', 'nullable' => true],
                        $__warrenSchema->getColumnListing($__warrenInstance->getTable()));
            } catch (\Throwable $__warrenError) {
                $__warrenColumns = [];
            }
            foreach ($__warrenColumns as $__warrenColumn) {
                $__warrenName = $__warrenColumn['name'];
                $__warrenKind = isset($__warrenCasts[$__warrenName]) ? $__warrenCastType((string) $__warrenCasts[$__warrenName]) : null;
                $__warrenKind ??= $__warrenColumnType((string) ($__warrenColumn['type_name'] ?? $__warrenColumn['type'] ?? 'string'));
                if (!empty($__warrenColumn['nullable'])) {
                    $__warrenKind .= '|null';
                }
                $__warrenDoc[] = '@property ' . $__warrenKind . ' $' . $__warrenName;
            }
            foreach ($__warrenClass->getMethods(ReflectionMethod::IS_PUBLIC) as $__warrenMethod) {
                if ($__warrenMethod->getDeclaringClass()->getName() !== $__warrenModel || $__warrenMethod->isStatic()
                    || $__warrenMethod->getNumberOfRequiredParameters() > 0) {
                    continue;
                }
                $__warrenReturn = $__warrenMethod->getReturnType();
                if (!$__warrenReturn instanceof ReflectionNamedType || $__warrenReturn->isBuiltin()
                    || !is_a($__warrenReturn->getName(), \Illuminate\Database\Eloquent\Relations\Relation::class, true)) {
                    continue;
                }
                try {
                    $__warrenRelation = $__warrenInstance->{$__warrenMethod->getName()}();
                    $__warrenRelated = '\\' . get_class($__warrenRelation->getRelated());
                } catch (\Throwable $__warrenError) {
                    $__warrenRelated = '\\Illuminate\\Database\\Eloquent\\Model';
                }
                $__warrenMany = preg_match('/(Many|ManyThrough|MorphToMany)$/', $__warrenReturn->getName()) === 1;
                $__warrenDoc[] = '@property-read ' . ($__warrenMany
                    ? '\\Illuminate\\Database\\Eloquent\\Collection<int, ' . $__warrenRelated . '>'
                    : $__warrenRelated . '|null') . ' $' . $__warrenMethod->getName();
            }
            $__warrenSelf = '\\' . $__warrenModel;
            $__warrenBuilder = '\\Illuminate\\Database\\Eloquent\\Builder<' . $__warrenSelf . '>';
            foreach ([
                'query()' => $__warrenBuilder,
                'where($column, $operator = null, $value = null, $boolean = \'and\')' => $__warrenBuilder,
                'whereIn($column, $values)' => $__warrenBuilder,
                'orderBy($column, $direction = \'asc\')' => $__warrenBuilder,
                'latest($column = null)' => $__warrenBuilder,
                'with($relations)' => $__warrenBuilder,
                'find($id, $columns = [\'*\'])' => $__warrenSelf . '|null',
                'findOrFail($id, $columns = [\'*\'])' => $__warrenSelf,
                'first($columns = [\'*\'])' => $__warrenSelf . '|null',
                'firstOrFail($columns = [\'*\'])' => $__warrenSelf,
                'create(array $attributes = [])' => $__warrenSelf,
                'all($columns = [\'*\'])' => '\\Illuminate\\Database\\Eloquent\\Collection<int, ' . $__warrenSelf . '>',
                'get($columns = [\'*\'])' => '\\Illuminate\\Database\\Eloquent\\Collection<int, ' . $__warrenSelf . '>',
                'count($columns = \'*\')' => 'int',
                'paginate($perPage = null)' => '\\Illuminate\\Pagination\\LengthAwarePaginator',
            ] as $__warrenSignature => $__warrenReturns) {
                $__warrenDoc[] = '@method static ' . $__warrenReturns . ' ' . $__warrenSignature;
            }
            $__warrenBlock($__warrenModel, $__warrenDoc, []);
            $__warrenModels++;
        } catch (\Throwable $__warrenError) {
            continue;
        }
    }

    // Global aliases (DB, Cache, …): classes that exist only through class_alias at run time.
    $__warrenAliasLines = ['<?php', '// Written by Warren: the app\'s global aliases, for scratchpad suggestions. Safe to delete.'];
    foreach ($__warrenAliases as $__warrenAlias => $__warrenTarget) {
        if (is_string($__warrenAlias) && is_string($__warrenTarget) && !str_contains($__warrenAlias, '\\')
            && preg_match('/^[A-Za-z_][A-Za-z0-9_]*$/', $__warrenAlias) === 1
            && class_exists($__warrenTarget)) {
            $__warrenAliasLines[] = 'class ' . $__warrenAlias . ' extends \\' . ltrim($__warrenTarget, '\\') . ' {}';
        }
    }
    file_put_contents($__warrenAliasFile, implode("\n", $__warrenAliasLines) . "\n");

    file_put_contents($__warrenStubs, implode("\n", $__warrenLines) . "\n");
    $__warrenFacades . ' facades, ' . $__warrenModels . ' models';
    """#
}
