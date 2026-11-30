// SPDX-License-Identifier: Apache-2.0

import Foundation

/// What a PHP snippet loads before it runs.
public enum ScratchBoot: String, Codable, Sendable {
    /// Nothing: plain PHP.
    case none
    /// The project's `vendor/autoload.php`, so its classes and packages resolve.
    case autoload
    /// The autoloader, then the Laravel app booted the way `artisan tinker` boots it: models, facades, config and the
    /// database work.
    case laravel
}

/// What runs a TypeScript or JavaScript snippet.
public enum ScriptRunner: String, Codable, Sendable {
    /// Node, with its built-in type stripping for TypeScript.
    case node
    /// The project's own `tsx` (`node_modules/.bin/tsx`), which follows its `tsconfig.json`.
    case tsx
    case bun
}

/// Everything needed to run snippets of one language in one context: the runtime, the folder, the environment, and
/// what gets loaded. Resolved before each run, so a runtime installed a moment ago is used at once.
public struct ScratchSetup: Equatable, Sendable {
    public let language: ScratchLanguage
    public let context: ScratchContext
    public let runtime: RuntimeKind
    public let version: String
    /// The runtime's executable.
    public let executable: URL
    /// The working folder: the site's folder, or Warren's own scratch folder for standalone runs.
    public let folder: URL
    public let environment: [String: String]
    public let boot: ScratchBoot
    public let runner: ScriptRunner?
    /// Short facts for the toolbar and the CLI, such as "Laravel app booted".
    public let notes: [String]
    /// The site's name, for the approval question.
    public let siteName: String?

    /// "PHP 8.5.11", "Node 24.11.0 · tsx".
    public var label: String {
        var text = "\(runtime.displayName) \(version)"
        if runner == .tsx {
            text += " · tsx"
        }
        return text
    }

    /// Running in a site loads the site's code (its autoloader, service providers, or modules the snippet imports),
    /// so it needs the user's consent. A standalone run is the user's own code only.
    public var needsApproval: Bool {
        context != .standalone
    }

    /// What the approval sheet shows and what "Trust" remembers for the site. It names what gets loaded rather than
    /// Warren's own paths, so it stays the same across runs and machines.
    public var approvalCommand: [String] {
        switch (language, boot) {
        case (.php, .laravel): ["php", "bootstrap/app.php", "<snippet>"]
        case (.php, .autoload): ["php", "vendor/autoload.php", "<snippet>"]
        case (.php, .none): ["php", "<snippet>"]
        default:
            switch runner {
            case .tsx: ["node_modules/.bin/tsx", "<snippet>"]
            case .bun: ["bun", "<snippet>"]
            default: ["node", "<snippet>"]
            }
        }
    }

    /// The step the 012 approval sheet shows.
    public var approvalStep: PlanStep {
        let site = siteName ?? context.siteID ?? "this site"
        let loads = switch boot {
        case .laravel: "Boots the Laravel app (bootstrap/app.php) and runs your snippet in it."
        case .autoload: "Loads vendor/autoload.php and runs your snippet."
        case .none: "Runs your snippet in the site's folder, where it can import the site's code."
        }
        return PlanStep(
            id: "scratchpad", kind: .application, title: "Run snippets with \(site)'s code loaded",
            detail: loads, command: approvalCommand, runsProjectCode: true, state: .todo, waitsFor: [],
            enabledByDefault: true
        )
    }
}

public enum ScratchSetupError: Error, Equatable, LocalizedError, Sendable {
    /// No installed runtime fits. The requirement is the site's, or nil for "any version" (install the newest).
    case runtimeMissing(RuntimeKind, RuntimeRequirement?)
    /// TypeScript needs Node 22.18 or newer without `tsx`.
    case nodeTooOld(String)

    public var errorDescription: String? {
        switch self {
        case let .runtimeMissing(kind, requirement?):
            "\(requirement.label) is not installed (\(kind.displayName) from \(requirement.source.label))."
        case let .runtimeMissing(kind, nil): "No \(kind.displayName) is installed yet."
        case let .nodeTooOld(version):
            "TypeScript needs Node 22.18 or newer (this is \(version)). Install a newer Node, or add tsx to the project."
        }
    }

    /// What to install to fix it: the site's requirement, or the newest release.
    public var install: RuntimeRequirement? {
        switch self {
        case let .runtimeMissing(_, requirement?): requirement
        case let .runtimeMissing(kind, nil): RuntimeRequirement(kind: kind, requested: "latest", source: .warrenConfig)
        case .nodeTooOld: RuntimeRequirement(kind: .node, requested: "latest", source: .warrenConfig)
        }
    }
}

/// Picks the runtime and what to load for a language and a context. See spec 047.
public struct ScratchResolver: Sendable {
    public let paths: WarrenPaths
    private let manager: RuntimeManager

    public init(paths: WarrenPaths, manager: RuntimeManager? = nil) {
        self.paths = paths
        self.manager = manager ?? RuntimeManager(paths: paths)
    }

    /// The folder standalone snippets run in, and where runs keep their temporary files.
    public var workFolder: URL {
        paths.scratchpadWorkDirectory
    }

    public func resolve(_ language: ScratchLanguage, context: ScratchContext) throws -> ScratchSetup {
        let inventory = (try? manager.inventory()) ?? []
        guard let id = context.siteID else {
            let choice = try Self.choose(
                language, inventory: inventory, site: nil, detection: nil, fileExists: { _ in false }
            )
            let need = RuntimeNeed(
                requirement: RuntimeRequirement(kind: choice.runtime.kind, requested: choice.runtime.version,
                                                source: .warrenConfig),
                installedVersion: choice.runtime.version, installPath: choice.runtime.path
            )
            let environment = manager.environment(
                for: SiteRuntimePlan(siteID: "scratchpad", needs: [need]), base: SiteProcesses.baseEnvironment
            )
            return setup(language, context: context, choice: choice, environment: environment, site: nil)
        }
        let site = try SiteRegistry(paths: paths).show(id: id)
        let plan = SetupPlanner(paths: paths).plan(
            for: site, registered: true, inventory: inventory, tools: (try? manager.installedTools()) ?? []
        )
        let folder = URL(fileURLWithPath: site.path, isDirectory: true)
        let needs = zip(plan.runtimes, manager.needs(for: plan)).map { SiteNeed(need: $1, proposed: $0.proposed) }
        let choice = try Self.choose(
            language, inventory: inventory, site: needs, detection: plan.detection,
            fileExists: { FileManager.default.fileExists(atPath: folder.appendingPathComponent($0).path) }
        )
        var environment = manager.siteEnvironment(plan: plan, base: SiteProcesses.baseEnvironment)
        // The site's plan may not include the runtime picked (TypeScript in a PHP site): put it first on PATH.
        let bin = choice.runtime.path.appendingPathComponent("bin").path
        environment["PATH"] = [bin, environment["PATH"]].compactMap(\.self).joined(separator: ":")
        if choice.runtime.kind == .php {
            environment.merge(manager.php.environment(for: choice.runtime)) { _, new in new }
        }
        return setup(language, context: context, choice: choice, environment: environment, site: site)
    }

    private func setup(
        _ language: ScratchLanguage, context: ScratchContext, choice: Choice, environment: [String: String],
        site: ResolvedSite?
    ) -> ScratchSetup {
        var variables = environment
        variables["NO_COLOR"] = "1"
        variables["FORCE_COLOR"] = "0"
        let name = choice.runtime.kind == .php ? "php" : choice.runtime.kind == .bun ? "bun" : "node"
        return ScratchSetup(
            language: language, context: context, runtime: choice.runtime.kind, version: choice.runtime.version,
            executable: choice.runtime.path.appendingPathComponent("bin/\(name)"),
            folder: site.map { URL(fileURLWithPath: $0.path, isDirectory: true) } ?? workFolder,
            environment: variables, boot: choice.boot, runner: choice.runner, notes: choice.notes, siteName: site?.name
        )
    }

    // MARK: Choosing

    /// A site's runtime need, and whether Warren proposed the version (the project names none).
    struct SiteNeed: Equatable {
        let need: RuntimeNeed
        let proposed: Bool
    }

    struct Choice: Equatable {
        let runtime: InstalledRuntime
        let boot: ScratchBoot
        let runner: ScriptRunner?
        let notes: [String]
    }

    /// The pure part: which installed runtime, what to load. `site` is nil for a standalone run.
    static func choose(
        _ language: ScratchLanguage, inventory: [InstalledRuntime], site: [SiteNeed]?,
        detection: FrameworkDetection?, fileExists: (String) -> Bool
    ) throws -> Choice {
        if language == .php {
            let runtime = try pick(.php, inventory: inventory, site: site)
            guard site != nil else { return Choice(runtime: runtime, boot: .none, runner: nil, notes: []) }
            if fileExists("vendor/autoload.php") {
                if detection?.id == "laravel", fileExists("bootstrap/app.php") {
                    return Choice(runtime: runtime, boot: .laravel, runner: nil, notes: ["Laravel app booted"])
                }
                return Choice(runtime: runtime, boot: .autoload, runner: nil, notes: ["vendor/autoload.php loaded"])
            }
            let notes = fileExists("composer.json")
                ? ["vendor/ is missing: run setup to install the project's packages"] : []
            return Choice(runtime: runtime, boot: .none, runner: nil, notes: notes)
        }
        let usesBun = detection?.packageManager == .bun
            || site?.contains { $0.need.requirement.kind == .bun } == true
        if site != nil, usesBun {
            let runtime = try pick(.bun, inventory: inventory, site: site)
            return Choice(runtime: runtime, boot: .none, runner: .bun, notes: [])
        }
        let runtime = try pick(.node, inventory: inventory, site: site)
        guard language == .typescript else { return Choice(runtime: runtime, boot: .none, runner: .node, notes: []) }
        if site != nil, fileExists("node_modules/.bin/tsx") {
            return Choice(runtime: runtime, boot: .none, runner: .tsx, notes: ["the project's tsx"])
        }
        guard stripsTypes(runtime.version) else { throw ScratchSetupError.nodeTooOld(runtime.version) }
        return Choice(runtime: runtime, boot: .none, runner: .node, notes: [])
    }

    /// The site's version when it names one and it is installed; else the newest installed.
    private static func pick(_ kind: RuntimeKind, inventory: [InstalledRuntime], site: [SiteNeed]?) throws
        -> InstalledRuntime
    {
        let installed = inventory.filter { $0.kind == kind }
        if let need = site?.first(where: { $0.need.requirement.kind == kind }) {
            if let version = need.need.installedVersion,
               let runtime = installed.first(where: { $0.version == version })
            {
                return runtime
            }
            if !need.proposed || installed.isEmpty {
                throw ScratchSetupError.runtimeMissing(kind, need.need.requirement)
            }
        }
        guard let newest = newest(installed) else { throw ScratchSetupError.runtimeMissing(kind, nil) }
        return newest
    }

    static func newest(_ runtimes: [InstalledRuntime]) -> InstalledRuntime? {
        runtimes
            .max {
                (SemanticVersion($0.version) ?? SemanticVersion(0)) <
                    (SemanticVersion($1.version) ?? SemanticVersion(0))
            }
    }

    /// Node runs `.mts` files with no flag from 22.18 on the 22 line and from 23.6 on.
    static func stripsTypes(_ version: String) -> Bool {
        guard let parsed = SemanticVersion(version) else { return false }
        if parsed.major == 22 {
            return parsed >= SemanticVersion(22, 18)
        }
        return parsed >= SemanticVersion(23, 6)
    }
}

public extension WarrenPaths {
    /// Saved snippets and the last code per language and context.
    var scratchpadDirectory: URL {
        configDirectory.appendingPathComponent("scratchpad", isDirectory: true)
    }

    /// Standalone runs' working folder, and each run's temporary files. Safe to delete.
    var scratchpadWorkDirectory: URL {
        cacheDirectory.appendingPathComponent("scratchpad", isDirectory: true)
    }
}
