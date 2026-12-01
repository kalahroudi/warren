// SPDX-License-Identifier: Apache-2.0

import Foundation

/// One pinned PHP build: the `php` and `php-fpm` binaries in one archive per architecture, built by Warren's
/// `php-build` workflow with static-php-cli and published as a release of this repository (spec 008).
public struct PHPRelease: Equatable, Sendable {
    public let version: String
    let assets: [CPUArchitecture: ToolAsset]

    /// `8.3` for `8.3.31`.
    public var minor: String {
        version.split(separator: ".").prefix(2).joined(separator: ".")
    }

    func asset(for architecture: CPUArchitecture) throws -> ToolAsset {
        guard let asset = assets[architecture]
        else { throw ToolInstallError.unsupportedArchitecture(architecture.rawValue) }
        return asset
    }

    /// Pins one build. Updating a patch version is a reviewed change to `offered`.
    static func pinned(_ version: String, arm64: String, intel: String) -> PHPRelease {
        func asset(_ arch: String, _ hash: String) -> ToolAsset {
            let url = "https://github.com/kalahroudi/warren/releases/download/php-\(version)/"
                + "warren-php-\(version)-macos-\(arch).tar.gz"
            return ToolAsset(url: URL(string: url)!, checksum: .sha256(hash))
        }
        return PHPRelease(version: version, assets: [
            .arm64: asset("aarch64", arm64),
            .intel: asset("x86_64", intel),
        ])
    }
}

/// Composer's own phar, pinned by hash and run by the PHP Warren installs.
public struct ComposerRelease: Equatable, Sendable {
    public let version: String
    let asset: ToolAsset

    static let current = ComposerRelease(
        version: "2.10.3",
        asset: ToolAsset(
            url: URL(string: "https://getcomposer.org/download/2.10.3/composer.phar")!,
            checksum: .sha256("7a2d379d5b8ffdaa028580ef26494c36d2feef4b178d3dd1473a4dbc5e17c8d6")
        )
    )
}

public extension PHPRelease {
    /// The PHP lines Warren offers, newest patch of each minor. PHP 8.1 no longer receives security fixes.
    static let offered: [PHPRelease] = [
        .pinned(
            "8.2.36",
            arm64: "f156583c040a457682ae3971b3bded6c68e0f08219f9c246e0a5bd8ba2e887cf",
            intel: "829f0a6272cf778d6e001b7d7455ee94a98cd67e86b3ff94b11bd3a8c3505e5b"
        ),
        .pinned(
            "8.3.37",
            arm64: "bc9c2839b5d28ab24167e4758c2ef525458ce9307228363b40a24c41331215ae",
            intel: "0ae297f5af2b7e950db2e87033caf369a87b49fe10555f6feb799a316f01185b"
        ),
        .pinned(
            "8.4.28",
            arm64: "6c0b14e5bf3ab4744233877e166bd0247aa67fcade9b16d318d7c185a96f5332",
            intel: "9bc72a7d9de33c163e29ed655d0407341eb0ead286023cf2fb7ba83c8518d734"
        ),
        .pinned(
            "8.5.13",
            arm64: "53c9ca93760b744e3779881a730b35311f552985fa716b9dd117cb208a07310c",
            intel: "be3f5bdaed28b02e15840f0bd4e2d426d8d6f41cfaa819752941411aede94b9e"
        ),
    ]
}
