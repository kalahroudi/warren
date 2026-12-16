// SPDX-License-Identifier: Apache-2.0

import Foundation

/// Builds the setup plan for a project. Reads files and the machine's state; never runs anything from the project.
public struct SetupPlanner: Sendable {
    public let paths: WarrenPaths

    public init(paths: WarrenPaths) {
        self.paths = paths
    }

    /// `registered` says whether the site is already in the registry, which decides the last step's state.
    public func plan(
        for site: ResolvedSite, registered: Bool, inventory: [InstalledRuntime], tools: [InstalledTool] = []
    ) -> SetupPlan {
        let directory = URL(fileURLWithPath: site.path, isDirectory: true)
        let files = ProjectFiles(directory: directory)
        let detection = FrameworkDetector.detect(site: site)
        let envInfo = readEnv(in: directory)
        // The project's own .env says what it uses once it exists, over what the example says.
        let services: [ServiceNeed] = switch (envInfo.example, envInfo.current) {
        case let (example?, current?): ServiceHints.needs(in: example.file.overlaid(by: current), file: ".env")
        case let (nil, current?): ServiceHints.needs(in: current, file: ".env")
        case let (example?, nil): ServiceHints.needs(in: example.file, file: example.name)
        case (nil, nil): []
        }

        let runtimes = plannedRuntimes(site: site, detection: detection, inventory: inventory)
        var steps: [PlanStep] = []
        steps += runtimeSteps(runtimes)
        if let tool = packageManagerStep(detection: detection, files: files, tools: tools) {
            steps.append(tool)
        }
        let runtimeIDs = steps.filter { !$0.state.isDone }.map(\.id)

        steps += dependenciesSteps(detection: detection, files: files, waitsFor: runtimeIDs)
        if detection.kind == .php, let frontEnd = Self.frontEndManager(files) {
            var front = detection
            front.packageManager = frontEnd
            steps += dependenciesSteps(detection: front, files: files, waitsFor: runtimeIDs).map { step in
                PlanStep(
                    id: "frontend", kind: .dependencies,
                    title: step.state.isDone ? "Front-end packages installed" : "Install front-end packages",
                    detail: step.detail, command: step.command, runsProjectCode: true, state: step.state,
                    waitsFor: step.waitsFor, enabledByDefault: true
                )
            }
        }
        let envStep = envFileStep(envInfo, directory: directory)
        if let envStep {
            steps.append(envStep)
        }
        if let values = envValuesStep(envInfo, waitsFor: envStep.map { $0.state.isDone ? [] : [$0.id] } ?? []) {
            steps.append(values)
        }
        let envPending = steps.filter { ["env", "env-values"].contains($0.id) && !$0.state.isDone }.map(\.id)
        let serviceSteps = services.map { serviceStep($0, site: site, env: envInfo, waitsFor: envPending) }
        steps += serviceSteps
        steps += applicationSteps(detection: detection, env: envInfo, directory: directory, steps: steps)
        steps += databaseSteps(detection: detection, steps: steps)
        steps += optionalSteps(directory: directory, files: files, detection: detection)
        steps.append(siteStep(site, registered: registered))

        let summary = EnvSummary(
            example: envInfo.example?.name,
            envExists: envInfo.current != nil,
            emptyVariables: envInfo.example?.file.unsetKeys ?? []
        )
        steps = applyingMemory(to: steps, site: site.id)
        // A database service still to set up means its tables are not there yet, whatever ran before.
        let databaseSteps: Set = ["service-postgres", "service-mysql"]
        let databasePending = steps.contains { step in
            step.kind == .service && step.state == .todo && databaseSteps.contains(step.id)
        }
        if databasePending, let migrate = steps.firstIndex(where: { $0.id == "migrate" }), steps[migrate].state.isDone {
            steps[migrate].state = .todo
        }
        return SetupPlan(
            siteID: site.id, folder: site.path, detection: detection, runtimes: runtimes,
            env: summary, services: services, steps: steps
        )
    }

    /// Steps that cannot be checked from files count as done while the command that ran is the command in the plan.
    private func applyingMemory(to steps: [PlanStep], site: String) -> [PlanStep] {
        let remembered = SetupRunStore(paths: paths).completed(site: site)
        return steps.map { step in
            guard Self.isRemembered(step), let command = step.memoryCommand, remembered[step.id]?.command == command
            else { return step }
            var done = step
            done.state = .done
            return done
        }
    }

    /// Steps whose outcome cannot be seen in the folder: migrations, the project's own steps, pip installs.
    static func isRemembered(_ step: PlanStep) -> Bool {
        step.kind == .database || step.kind == .optional || step
            .kind == .envValues || (step.id == "dependencies" && step.command?.starts(with: [
                "uv",
                "pip"
            ]) == true)
    }

    // MARK: Dependencies

    private func dependenciesSteps(detection: FrameworkDetection, files: ProjectFiles,
                                   waitsFor: [String]) -> [PlanStep]
    {
        guard let manager = detection.packageManager else { return [] }
        let command: [String]
        let folder: String
        let lockfile: String?
        switch manager {
        case .npm:
            let locked = files.exists("package-lock.json")
            command = locked ? ["npm", "ci"] : ["npm", "install"]
            (folder, lockfile) = ("node_modules", locked ? "package-lock.json" : nil)
        case .pnpm:
            let locked = files.exists("pnpm-lock.yaml")
            command = locked ? ["pnpm", "install", "--frozen-lockfile"] : ["pnpm", "install"]
            (folder, lockfile) = ("node_modules", locked ? "pnpm-lock.yaml" : nil)
        case .yarn:
            (command, folder, lockfile) = (
                ["yarn", "install"],
                "node_modules",
                files.exists("yarn.lock") ? "yarn.lock" : nil
            )
        case .bun:
            (command, folder) = (["bun", "install"], "node_modules")
            lockfile = ["bun.lock", "bun.lockb"].first(where: files.exists)
        case .composer:
            (command, folder, lockfile) = (
                ["composer", "install"],
                "vendor",
                files.exists("composer.lock") ? "composer.lock" : nil
            )
        case .uvCLI:
            (command, folder, lockfile) = (["uv", "sync"], ".venv", files.exists("uv.lock") ? "uv.lock" : nil)
        case .pip:
            guard files.exists("requirements.txt") else { return [] }
            (command, folder, lockfile) = (["uv", "pip", "install", "-r", "requirements.txt"], ".venv", nil)
        }
        // A virtual environment says nothing about what is in it, so pip's step relies on the run memory.
        // npm leaves no node_modules behind when the project lists no packages at all.
        let nothingToInstall = [.npm, .pnpm, .yarn, .bun].contains(manager) && files.nodeDependencies.isEmpty
        let done = manager == .pip ? false : nothingToInstall || isInstalled(folder, lockfile: lockfile, in: files)
        let detail = nothingToInstall ? "The project lists no packages." : done ? "\(folder) is up to date." :
            dependenciesDetail(
                manager,
                hasLockfile: lockfile != nil
            )
        var result: [PlanStep] = []
        var waits = waitsFor
        if manager == .pip {
            let exists = files.exists(".venv")
            result.append(PlanStep(
                id: "venv", kind: .dependencies,
                title: exists ? "Virtual environment exists" : "Create a virtual environment",
                detail: ".venv in the project folder.", command: ["uv", "venv"], runsProjectCode: false,
                state: exists ? .done : .todo, waitsFor: waitsFor, enabledByDefault: true
            ))
            waits = waitsFor + (exists ? [] : ["venv"])
        }
        result.append(PlanStep(
            id: "dependencies", kind: .dependencies,
            title: done ? "Dependencies installed" : "Install dependencies", detail: detail,
            command: command, runsProjectCode: true, state: done ? .done : .todo, waitsFor: waits,
            enabledByDefault: true
        ))
        return result
    }

    private func dependenciesDetail(_ manager: PackageManager, hasLockfile: Bool) -> String {
        var text = "Runs \(manager.rawValue) in the project folder. Install scripts from the project run."
        if manager == .npm, !hasLockfile {
            text += " This creates package-lock.json in the project."
        }
        return text
    }

    /// The folder exists and is not older than the lockfile.
    private func isInstalled(_ folder: String, lockfile: String?, in files: ProjectFiles) -> Bool {
        let fileManager = FileManager.default
        let installed = files.directory.appendingPathComponent(folder)
        guard fileManager.fileExists(atPath: installed.path) else { return false }
        guard let lockfile else { return true }
        let lockPath = files.directory.appendingPathComponent(lockfile).path
        guard let lockDate = modificationDate(lockPath, fileManager),
              let folderDate = modificationDate(installed.path, fileManager)
        else { return true }
        return folderDate >= lockDate
    }

    private func modificationDate(_ path: String, _ fileManager: FileManager) -> Date? {
        (try? fileManager.attributesOfItem(atPath: path))?[.modificationDate] as? Date
    }

    // MARK: Environment and services

    struct EnvInfo {
        var example: (name: String, file: EnvFile)?
        var current: EnvFile?
    }

    func readEnv(in directory: URL) -> EnvInfo {
        var info = EnvInfo()
        let fileManager = FileManager.default
        if let name = EnvFile.exampleNames
            .first(where: { fileManager.fileExists(atPath: directory.appendingPathComponent($0).path) })
        {
            info.example = (name, EnvFile(contentsOf: directory.appendingPathComponent(name)))
        }
        let current = directory.appendingPathComponent(".env")
        if fileManager.fileExists(atPath: current.path) {
            info.current = EnvFile(contentsOf: current)
        }
        return info
    }

    private func envFileStep(_ info: EnvInfo, directory _: URL) -> PlanStep? {
        guard let example = info.example else { return nil }
        if info.current != nil {
            return PlanStep(
                id: "env", kind: .envFile, title: ".env exists", detail: "Your .env is left as it is.", command: nil,
                runsProjectCode: false, state: .done, waitsFor: [], enabledByDefault: true
            )
        }
        let empty = example.file.unsetKeys
        var detail = "Copies \(example.name) to .env."
        if !empty.isEmpty {
            let shown = empty.prefix(4).joined(separator: ", ")
            detail += " Still to fill in afterwards: \(shown)\(empty.count > 4 ? " and \(empty.count - 4) more" : "")."
        }
        return PlanStep(
            id: "env", kind: .envFile, title: "Create .env", detail: detail, command: nil,
            runsProjectCode: false, state: .todo, waitsFor: [], enabledByDefault: true
        )
    }

    /// Installs and starts the service, creates the site's database, and points `.env` at it. Done when the service
    /// is running and `.env` already points at it.
    private func serviceStep(_ need: ServiceNeed, site: ResolvedSite, env: EnvInfo, waitsFor: [String]) -> PlanStep {
        guard let kind = ServiceKind(rawValue: need.id) else {
            return PlanStep(
                id: "service-\(need.id)", kind: .service, title: "Start \(need.name)",
                detail: "Wanted because \(need.evidence).", command: nil, runsProjectCode: false,
                state: .waiting("\(need.name) is not offered by Warren yet"), waitsFor: [], enabledByDefault: true
            )
        }
        let line = site.services[kind.rawValue] ?? site.services[need.name.lowercased()]
        let release = ServiceCatalog.release(kind: kind, line: line)
        let store = ServiceStore(paths: paths)
        let installed = store.list().first { $0.kind == kind && (line == nil || $0.line == line) }
        var detail = "Wanted because \(need.evidence)."
        if let installed {
            detail += " Uses \(installed.label) on port \(installed.port)"
            detail += kind == .s3 ? ", with a bucket for this site." : kind.keepsSiteData
                ? ", with a database for this site." : "."
        } else if let release {
            detail += " Downloads \(release.label) (about \(release.downloadMB) MB) from \(release.source)."
        }
        detail += " Points .env at it, keeping values you changed."
        let ready = installed.map { service in
            PortCheck.isListening(service.port) && (!kind.keepsSiteData || service.databases[site.id] != nil)
                && Self.envPoints(env.current, at: ServiceRecipe(service: service, paths: paths), site: site.id)
        } ?? false
        var payload = ["service": kind.rawValue]
        payload["line"] = line ?? installed?.line
        return PlanStep(
            id: "service-\(need.id)", kind: .service,
            title: ready ? "\(installed?.label ?? need.name) is running" : "Start \(release?.label ?? need.name)",
            detail: detail, command: nil, runsProjectCode: false,
            state: release == nil && installed == nil ? .waiting("no version is offered") : ready ? .done : .todo,
            waitsFor: waitsFor, enabledByDefault: true, payload: payload
        )
    }

    // MARK: Application setup and database

    private func applicationSteps(
        detection: FrameworkDetection, env: EnvInfo, directory: URL, steps: [PlanStep]
    ) -> [PlanStep] {
        guard detection.id == "laravel" else { return [] }
        let source = env.current ?? env.example?.file
        var result: [PlanStep] = []
        let hasKey = !(env.current?["APP_KEY"] ?? "").isEmpty
        let pending = steps.filter { !$0.state.isDone && ["dependencies", "env"].contains($0.id) }.map(\.id)
        result.append(PlanStep(
            id: "app-key", kind: .application, title: hasKey ? "Application key set" : "Generate the application key",
            detail: hasKey ? "APP_KEY is already in .env." : "Runs artisan to fill APP_KEY in .env.",
            command: ["php", "artisan", "key:generate"], runsProjectCode: true,
            state: hasKey ? .done : .todo, waitsFor: pending, enabledByDefault: true
        ))
        if source?["DB_CONNECTION"]?.lowercased() == "sqlite" {
            let file = directory.appendingPathComponent("database/database.sqlite")
            let exists = FileManager.default.fileExists(atPath: file.path)
            result.append(PlanStep(
                id: "sqlite", kind: .application,
                title: exists ? "SQLite database exists" : "Create the SQLite database",
                detail: "database/database.sqlite", command: nil, runsProjectCode: false,
                state: exists ? .done : .todo, waitsFor: [], enabledByDefault: true
            ))
        }
        return result
    }

    private func databaseSteps(detection: FrameworkDetection, steps: [PlanStep]) -> [PlanStep] {
        let command: [String]
        switch detection.id {
        case "laravel": command = ["php", "artisan", "migrate", "--no-interaction"]
        case "django": command = ["python", "manage.py", "migrate", "--no-input"]
        default: return []
        }
        let before = steps.filter { ["dependencies", "env", "app-key", "sqlite"].contains($0.id) && !$0.state.isDone }
        // Migrations need the database; Redis and mail do not hold them up.
        let services = steps.filter {
            $0.kind == .service && !$0.state.isDone && ["service-postgres", "service-mysql"].contains($0.id)
        }
        let blocked = services.first {
            if case .waiting = $0.state {
                true
            } else {
                false
            }
        }
        let state: PlanStepState = blocked
            .map { .waiting("after \($0.title.replacingOccurrences(of: "Start ", with: ""))") } ?? .todo
        return [PlanStep(
            id: "migrate", kind: .database, title: "Set up the database tables",
            detail: "Runs the project's migrations. Safe to run again.", command: command, runsProjectCode: true,
            state: state, waitsFor: before.map(\.id) + services.map(\.id), enabledByDefault: true
        )]
    }
}

extension SetupPlanner {
    /// `.env` already has the host and port of the service.
    static func envPoints(_ env: EnvFile?, at recipe: ServiceRecipe, site: String) -> Bool {
        guard let env else { return false }
        let wanted = recipe.environment(database: nil, site: site)
        let required = recipe.addedWhenMissing
        let keys = [
            "DB_PORT",
            "REDIS_PORT",
            "MAIL_PORT",
            "AWS_ENDPOINT",
            "MEILISEARCH_HOST",
            "TYPESENSE_PORT",
            "MONGODB_URI"
        ]
        .filter { wanted[$0] != nil && (env[$0] != nil || required.contains($0)) }
        return keys.allSatisfy { env[$0] == wanted[$0] } && loginFiled(env, wanted)
    }

    /// A site's mail login files its messages in its own inbox (spec 052). A login the user chose counts as set; the
    /// example's `null` or an empty one does not, so sites wired before inboxes existed get the step again.
    private static func loginFiled(_ env: EnvFile, _ wanted: [String: String]) -> Bool {
        guard let name = wanted["MAIL_USERNAME"], let current = env["MAIL_USERNAME"] else { return true }
        return current == name || !(current.isEmpty || current == "null" || EnvFile.isPlaceholder(current))
    }
}
