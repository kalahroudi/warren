// SPDX-License-Identifier: Apache-2.0

import SwiftUI
import WarrenCore

/// What the Scratchpad window shows and does: the code per context and its language, the runtime it resolves to, the
/// editor's look, formatting, and one run at a time with its output. Nothing runs until Run. See spec 047.
@MainActor
final class ScratchpadModel: ObservableObject {
    @Published private(set) var language: ScratchLanguage = .php
    @Published private(set) var context: ScratchContext = .standalone
    @Published var code: String = "" {
        didSet { codeChanged(from: oldValue) }
    }

    @Published private(set) var output: [String] = []
    @Published private(set) var result: ScratchResult?
    @Published private(set) var running = false
    @Published private(set) var formatting = false
    @Published private(set) var setup: ScratchSetup?
    @Published private(set) var problem: ScratchSetupError?
    @Published private(set) var installing: String?
    @Published private(set) var sites: [ResolvedSite] = []
    @Published private(set) var saved: [SavedSnippet] = []
    /// Set when the language was switched because the code looked like another one.
    @Published private(set) var recognised: ScratchLanguage?
    @Published var settings: EditorSettings = .standard {
        didSet { try? store.setEditorSettings(settings) }
    }

    @Published var pendingApproval: PendingApproval?
    @Published var message: String?
    /// Installing or indexing for suggestions, or why they failed (spec 049).
    @Published var completionStatus: String?
    @Published var refreshingLaravel = false
    /// The assistant (spec 050).
    @Published var assistant: AssistantSettings = .standard
    @Published var assistantStatus: String?
    @Published var availableModels: [String] = []
    @Published var writing: WritingRequest?
    @Published var explanation: ErrorExplanation?
    /// The context's editor tabs and the one open (spec 051).
    @Published var tabs = ScratchTabs()
    /// The code the last result came from, so line values show only while it is unchanged.
    @Published var ranCode: String?
    var editorSelection = NSRange(location: 0, length: 0)
    var cachedKey: (endpoint: String, key: String?)?
    var writingTask: Task<Void, Never>?
    var explainTask: Task<Void, Never>?

    let paths: WarrenPaths
    let store: ScratchStore
    private var runTask: Task<Void, Never>?
    private var saveTask: Task<Void, Never>?
    private var guessTask: Task<Void, Never>?
    /// Sites approved for this window session, by site and approval command. "Trust" on the sheet keeps it for good.
    private var approvedThisSession: Set<String> = []
    /// The user picked the language: recognition leaves it alone until the code is replaced (a paste, or cleared).
    private var languageChosenByHand = false
    private var loading = false
    private var loaded = false
    let completer: ScratchCompleter
    var idleTask: Task<Void, Never>?
    /// Sites whose Laravel suggestions were read in this window session.
    var laravelRead: Set<String> = []

    init(paths: WarrenPaths) {
        self.paths = paths
        store = ScratchStore(paths: paths)
        completer = ScratchCompleter(paths: paths)
    }

    /// Loads the last context and its code, or the site's when one is given.
    func open(siteID: String?) {
        sites = (try? SiteRegistry(paths: paths).list()) ?? []
        saved = store.saved()
        if !loaded {
            settings = store.editorSettings()
            assistant = store.assistantSettings()
            let selection = store.selection()
            language = selection.language
            context = sites.contains { $0.id == selection.scratchContext.siteID } ? selection
                .scratchContext : .standalone
            loaded = true
            loadCode(fallback: language)
        }
        if let siteID, let site = sites.first(where: { $0.id == siteID }), context != .site(siteID) {
            saveNow()
            context = .site(siteID)
            loadCode(fallback: Self.language(for: site))
        }
        refreshSetup()
    }

    /// PHP for a PHP site; TypeScript when the project has a `tsconfig.json`; JavaScript otherwise.
    private static func language(for site: ResolvedSite) -> ScratchLanguage {
        let folder = URL(fileURLWithPath: site.path)
        if FrameworkDetector.detect(site: site).kind == .php
            || FileManager.default.fileExists(atPath: folder.appendingPathComponent("composer.json").path)
        {
            return .php
        }
        let typed = FileManager.default.fileExists(atPath: folder.appendingPathComponent("tsconfig.json").path)
        return typed ? .typescript : .javascript
    }

    /// The user says what language the code is. The code stays; an untouched example becomes the new language's.
    func select(language newLanguage: ScratchLanguage) {
        guard newLanguage != language else { return }
        languageChosenByHand = true
        recognised = nil
        let untouched = code == language.starter
        language = newLanguage
        if untouched {
            replaceCode(newLanguage.starter)
        }
        saveNow()
        refreshSetup()
    }

    func select(context newContext: ScratchContext) {
        guard newContext != context else { return }
        saveNow()
        context = newContext
        let completer = completer
        Task { await completer.stopIdle(after: .infinity, keeping: newContext) }
        loadCode(fallback: newContext.siteID.flatMap { id in sites.first { $0.id == id } }.map(Self.language)
            ?? language)
        refreshSetup()
    }

    var contextName: String {
        guard let id = context.siteID else { return "Standalone" }
        return sites.first { $0.id == id }?.name ?? id
    }

    func loadCode(fallback: ScratchLanguage) {
        tabs = store.tabs(context)
        let last = store.last(context, tab: tabs.selected)
        language = last?.language ?? fallback
        languageChosenByHand = false
        recognised = nil
        replaceCode(last?.code ?? language.starter)
        result = nil
        ranCode = nil
        output = []
        try? store.setSelection(.init(language: language, context: context))
    }

    /// Sets the code without treating it as an edit.
    private func replaceCode(_ text: String) {
        loading = true
        code = text
        loading = false
        saveTask?.cancel()
        guessTask?.cancel()
    }

    // MARK: Editing

    private func codeChanged(from old: String) {
        guard !loading else { return }
        scheduleSave()
        // A paste or a cleared editor is new code: recognise its language again.
        if code.isEmpty || abs(code.utf16.count - old.utf16.count) > 24 {
            languageChosenByHand = false
        }
        guard settings.detectLanguage, !languageChosenByHand else { return }
        guessTask?.cancel()
        guessTask = Task { [weak self] in
            try? await Task.sleep(nanoseconds: 400_000_000)
            guard !Task.isCancelled else { return }
            self?.recogniseLanguage()
        }
    }

    private func recogniseLanguage() {
        guard let guess = ScratchLanguage.guess(code), guess != language else { return }
        language = guess
        recognised = guess
        saveNow()
        refreshSetup()
    }

    // MARK: Saving

    private func scheduleSave() {
        saveTask?.cancel()
        saveTask = Task { [weak self] in
            try? await Task.sleep(nanoseconds: 800_000_000)
            guard !Task.isCancelled else { return }
            self?.saveNow()
        }
    }

    func saveNow() {
        saveTask?.cancel()
        try? store.setLast(code, language: language, context: context, tab: tabs.selected)
        try? store.setSelection(.init(language: language, context: context))
    }

    func save(as name: String) {
        do {
            try store.save(code, name: name, language: language)
            saved = store.saved()
            message = nil
        } catch {
            message = "Could not save the snippet: \(error.localizedDescription)"
        }
    }

    func load(_ snippet: SavedSnippet) {
        guard let text = try? store.load(snippet) else { return }
        replaceCode(text)
        if snippet.language != language {
            language = snippet.language
            refreshSetup()
        }
        recognised = nil
        saveNow()
    }

    func delete(_ snippet: SavedSnippet) {
        try? store.delete(snippet)
        saved = store.saved()
    }

    // MARK: Formatting

    func format() {
        guard !formatting, !running else { return }
        Task { await formatCode() }
    }

    /// Formats the code with the project's formatter or Warren's. On failure the code is left as it is.
    @discardableResult
    private func formatCode() async -> Bool {
        formatting = true
        defer { formatting = false }
        let paths = paths
        let (original, language, context) = (code, language, context)
        let resolved = await Task.detached {
            Result { try ScratchResolver(paths: paths).resolve(language, context: context) }
        }.value
        guard case let .success(setup) = resolved else {
            if case let .failure(error) = resolved {
                message = error.localizedDescription
            }
            return false
        }
        // A site's own formatter is the site's code: it needs the same consent as running.
        if ScratchFormatter(paths: paths).tool(for: setup).isProjects, await !approve(setup) {
            message = "Not formatted: running \(setup.siteName ?? "the site")'s formatter was not approved."
            return false
        }
        let outcome = await Task.detached { () -> Result<String, Error> in
            do {
                return try await .success(ScratchFormatter(paths: paths).format(original, setup: setup))
            } catch {
                return .failure(error)
            }
        }.value
        switch outcome {
        case let .success(formatted):
            // Typing during formatting wins: the result is dropped rather than overwrite it.
            if code == original, formatted != original {
                replaceCode(formatted)
                saveNow()
            }
            return true
        case let .failure(error):
            message = error.localizedDescription
            return false
        }
    }

    // MARK: Runtime

    func refreshSetup() {
        let paths = paths
        let (language, context) = (language, context)
        Task {
            let resolved = await Task.detached { () -> Result<ScratchSetup, Error> in
                Result { try ScratchResolver(paths: paths).resolve(language, context: context) }
            }.value
            guard language == self.language, context == self.context else { return }
            switch resolved {
            case let .success(found):
                setup = found
                problem = nil
            case let .failure(error):
                setup = nil
                problem = error as? ScratchSetupError
                message = problem == nil ? error.localizedDescription : nil
            }
        }
    }

    /// Installs what the problem names: the site's version, or the newest release.
    func installMissing() {
        guard installing == nil, let requirement = problem?.install else { return }
        let manager = RuntimeManager(paths: paths)
        installing = "Installing \(requirement.kind.displayName)…"
        Task {
            do {
                try await manager.install(requirement) { line in
                    Task { @MainActor [weak self] in
                        if self?.installing != nil {
                            self?.installing = RuntimesModel.shorten(line)
                        }
                    }
                }
                message = nil
            } catch {
                message = "Could not install \(requirement.label): \(error.localizedDescription)"
            }
            installing = nil
            refreshSetup()
        }
    }
}

extension ScratchpadModel {
    // MARK: Running

    func run() {
        guard !running, !formatting else { return }
        saveNow()
        running = true
        output = []
        result = nil
        message = nil
        dismissExplanation()
        let paths = paths
        let (code, language, context) = (code, language, context)
        runTask = Task { [weak self] in
            await self?.perform(code, language: language, context: context, paths: paths)
        }
    }

    private func perform(_ code: String, language: ScratchLanguage, context: ScratchContext, paths: WarrenPaths) async {
        defer { running = false }
        var code = code
        if settings.formatOnRun, await formatCode() {
            code = self.code
        }
        let resolved = await Task.detached { () -> Result<ScratchSetup, Error> in
            Result { try ScratchResolver(paths: paths).resolve(language, context: context) }
        }.value
        guard case let .success(setup) = resolved else {
            if case let .failure(error) = resolved {
                problem = error as? ScratchSetupError
                message = problem == nil ? error.localizedDescription : nil
            }
            return
        }
        self.setup = setup
        problem = nil
        guard await approve(setup) else {
            message = "Not run: loading \(setup.siteName ?? "the site")'s code was not approved."
            return
        }
        if setup.boot == .laravel, let siteID = setup.context.siteID, !laravelRead.contains(siteID) {
            refreshLaravelSuggestions(setup)
        }
        let lines = LineBuffer()
        let flusher = Task { [weak self] in
            // A cancelled sleep throws; stop then, or the last lines would be added after the final output.
            while !Task.isCancelled {
                do {
                    try await Task.sleep(nanoseconds: 80_000_000)
                } catch {
                    break
                }
                let new = lines.take()
                if !new.isEmpty {
                    self?.output.append(contentsOf: new)
                }
            }
        }
        let ran = code
        let outcome = await Task.detached {
            try? await ScratchRunner(paths: paths).run(code, setup: setup, onLine: lines.add)
        }.value
        ranCode = ran
        flusher.cancel()
        _ = lines.take()
        if let outcome {
            output = outcome.output
            result = outcome
        }
    }

    func approve(_ setup: ScratchSetup) async -> Bool {
        guard setup.needsApproval, let siteID = setup.context.siteID else { return true }
        let key = siteID + "\u{1F}" + setup.approvalCommand.joined(separator: " ")
        if approvedThisSession.contains(key) {
            return true
        }
        let paths = paths
        let folder = setup.folder.path
        let approved = await ScratchConsent(paths: paths).confirm(setup) { [weak self] steps in
            await self?.ask(steps, folder: folder) ?? .none
        }
        if approved {
            approvedThisSession.insert(key)
        }
        return approved
    }

    private func ask(_ steps: [PlanStep], folder: String) async -> PlanApproval {
        await withCheckedContinuation { continuation in
            pendingApproval = PendingApproval(steps: steps, folder: folder, continuation: continuation)
        }
    }

    func resolve(_ approval: PendingApproval, approved: Set<String>, trust: Bool) {
        pendingApproval = nil
        approval.continuation.resume(returning: PlanApproval(approved: approved, trust: trust))
    }

    /// Ends the run and whatever it started.
    func stop() {
        runTask?.cancel()
    }

    func clear() {
        output = []
        result = nil
        ranCode = nil
        message = nil
    }

    /// The window closed: keep the code, and stop a run that is still going and the language servers.
    func closed() {
        saveNow()
        stop()
        idleTask?.cancel()
        idleTask = nil
        let completer = completer
        Task { await completer.stop() }
        cancelWriting()
        dismissExplanation()
        if let pendingApproval {
            resolve(pendingApproval, approved: [], trust: false)
        }
    }
}

/// Output lines from the reading thread, handed to the main thread in batches.
private final class LineBuffer: @unchecked Sendable {
    private let lock = NSLock()
    private var pending: [String] = []

    var add: @Sendable (String) -> Void {
        { [self] line in lock.withLock { pending.append(line) } }
    }

    func take() -> [String] {
        lock.withLock {
            defer { pending = [] }
            return pending
        }
    }
}
