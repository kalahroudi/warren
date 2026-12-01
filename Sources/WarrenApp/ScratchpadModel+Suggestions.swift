// SPDX-License-Identifier: Apache-2.0

import Foundation
import WarrenCore

extension ScratchpadModel {
    // MARK: Suggestions

    /// Suggestions for the editor. Failures show in the status line and return nothing; typing goes on.
    func suggestions(code: String, offset: Int) async -> ScratchCompletionList? {
        let (language, context, completer) = (language, context, completer)
        startIdleTimer()
        do {
            let list = try await completer.complete(code, at: offset, language: language, context: context) { status in
                Task { @MainActor [weak self] in
                    self?.completionStatus = status.isEmpty ? nil : status
                }
            }
            if completionStatus?.hasPrefix("Suggestions") == true {
                completionStatus = nil
            }
            return list
        } catch is CancellationError {
            return nil
        } catch {
            completionStatus = "Suggestions: \(error.localizedDescription)"
            return nil
        }
    }

    /// Stops language servers nobody has asked anything for ten minutes.
    private func startIdleTimer() {
        guard idleTask == nil else { return }
        let completer = completer
        idleTask = Task { [weak self] in
            while !Task.isCancelled {
                try? await Task.sleep(nanoseconds: 60_000_000_000)
                guard let context = self?.context else { return }
                await completer.stopIdle(after: 600, keeping: context)
            }
        }
    }

    var canRefreshLaravel: Bool {
        setup?.boot == .laravel
    }

    /// Reads the Laravel app's facades and models again (Snippets menu). Asks first, like running.
    func refreshLaravel() {
        guard let setup, setup.boot == .laravel, !refreshingLaravel else { return }
        Task {
            guard await approve(setup) else {
                message = "Not read: booting \(setup.siteName ?? "the site")'s app was not approved."
                return
            }
            refreshLaravelSuggestions(setup)
        }
    }

    /// Writes the site's Laravel stubs in the background, then restarts PHP suggestions for it to read them.
    func refreshLaravelSuggestions(_ setup: ScratchSetup) {
        guard let siteID = setup.context.siteID, !refreshingLaravel else { return }
        laravelRead.insert(siteID)
        refreshingLaravel = true
        completionStatus = "Reading the Laravel app for suggestions…"
        let (paths, completer) = (paths, completer)
        Task {
            let outcome = await Task.detached { () -> Result<String, Error> in
                do {
                    return try await .success(LaravelStubs(paths: paths).generate(setup: setup))
                } catch {
                    return .failure(error)
                }
            }.value
            refreshingLaravel = false
            switch outcome {
            case let .success(summary):
                completionStatus = "Laravel suggestions: \(summary)"
                await completer.restart(setup.context)
            case let .failure(error):
                completionStatus = error.localizedDescription
            }
        }
    }
}
