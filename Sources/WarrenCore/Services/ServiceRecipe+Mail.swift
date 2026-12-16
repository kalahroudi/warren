// SPDX-License-Identifier: Apache-2.0

import Foundation

/// How Mailpit and its spam scorer are started for mail testing (spec 052).
extension ServiceRecipe {
    /// Mailpit's command line. Everything binds to loopback. Messages are tagged with the SMTP login name, which any
    /// login satisfies (so a site's `MAIL_USERNAME` files its mail without a real password), and the link checker may
    /// open local addresses because the sites it checks live there.
    var mailpitArguments: [String] {
        mailpitArguments(spamPort: runningSpamPort)
    }

    func mailpitArguments(spamPort: Int?) -> [String] {
        let settings = MailSettings.load(paths)
        var arguments = [
            "--smtp", "\(Self.host):\(service.port)", "--listen", "\(Self.host):\(service.webPort ?? 8025)",
            "--database", data.appendingPathComponent("mailpit.db").path,
            "--tags-username", "--smtp-auth-accept-any", "--smtp-auth-allow-insecure",
            "--allow-internal-http-requests",
        ]
        if settings.relay != nil {
            arguments += ["--smtp-relay-config", MailRuntimeFiles.relay(paths).path]
        }
        if let pop3 = settings.pop3 {
            arguments += ["--pop3", "\(Self.host):\(pop3.port)", "--pop3-auth-file", MailRuntimeFiles.pop3(paths).path]
        }
        if settings.spam, let spam = spamPort {
            arguments += ["--enable-spamassassin", "\(Self.host):\(spam)"]
        }
        return arguments
    }

    /// The scorer's port, when it is installed and answering.
    private var runningSpamPort: Int? {
        guard let spam = ServiceStore(paths: paths).list().first(where: { $0.kind == .spam }) else { return nil }
        let recipe = ServiceRecipe(service: spam, paths: paths, launch: launch)
        let driver = NativeDriver(paths: paths, launch: launch)
        guard driver.currentStatus(of: recipe.instance) == .running else { return nil }
        return spam.port
    }

    private var spamProgram: URL {
        paths.serviceProgram(.spam, version: service.version)
    }

    var spamSiteConfig: URL {
        paths.serviceHome(service.id).appendingPathComponent("conf", isDirectory: true)
    }

    /// `spamd` from the unpacked source tree, run by the system Perl: one worker, local checks only, no per-user files.
    var spamdArguments: [String] {
        [
            "-I", spamProgram.appendingPathComponent("lib").path,
            spamProgram.appendingPathComponent("spamd/spamd.raw").path,
            "--listen=\(Self.host)", "--port=\(service.port)", "--allowed-ips=\(Self.host)",
            "--min-children=1", "--max-children=1", "--max-spare=1", "--local", "--nouser-config",
            "--configpath=\(spamProgram.appendingPathComponent("rules").path)",
            "--siteconfigpath=\(spamSiteConfig.path)",
            "--pidfile=\(paths.runDirectory.appendingPathComponent("spam.pid").path)", "--syslog=stderr",
        ]
    }

    /// Scoring that works offline and leaves nothing behind: no network tests (so no lookups leave the Mac, and the
    /// score is the rules' own), no learning, and the message is never rewritten.
    var spamSettings: String {
        """
        # Written by Warren. Changes are replaced on the next start.
        required_score 5.0
        report_safe 0
        dns_available no
        skip_rbl_checks 1
        use_bayes 0
        bayes_auto_learn 0
        use_auto_whitelist 0
        use_razor2 0
        use_pyzor 0
        use_dcc 0
        """ + "\n"
    }
}
