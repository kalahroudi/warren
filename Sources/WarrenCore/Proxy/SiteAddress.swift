// SPDX-License-Identifier: Apache-2.0

import Foundation

/// A site's address as the proxy serves it: `https://<domain>`, with `:<port>` when the proxy's HTTPS port is not
/// 443 (another program holds 443, so the proxy was started with `--https-port`). Everything that shows or returns
/// a site's address uses this, so the link a person or an agent follows is one that loads.
public enum SiteAddress {
    /// `shop.test`, or `shop.test:9443` when the proxy serves HTTPS on 9443.
    public static func host(_ domain: String, httpsPort: Int) -> String {
        httpsPort == 443 ? domain : "\(domain):\(httpsPort)"
    }

    /// `https://shop.test`, or `https://shop.test:9443` when the proxy serves HTTPS on 9443.
    public static func url(_ domain: String, httpsPort: Int) -> String {
        "https://" + host(domain, httpsPort: httpsPort)
    }

    /// A domain's address on the port the proxy was last started with.
    public static func url(_ domain: String, paths: WarrenPaths) -> String {
        url(domain, httpsPort: NetworkSettings.load(paths).httpsPort)
    }

    /// A site's address: its first domain, on the port the proxy was last started with.
    public static func url(of site: ResolvedSite, paths: WarrenPaths) -> String {
        url(domain(of: site), paths: paths)
    }

    /// The name a site is reached at: its first domain, else `<id>.test`.
    public static func domain(of site: ResolvedSite) -> String {
        site.domains.first ?? "\(site.id).test"
    }
}

/// A site as `warren site list --json` and `site show --json` print it: its resolved fields plus `address`.
public struct AddressedSite: Encodable, Sendable {
    public let site: ResolvedSite
    public let address: String

    public init(_ site: ResolvedSite, httpsPort: Int) {
        self.site = site
        address = SiteAddress.url(SiteAddress.domain(of: site), httpsPort: httpsPort)
    }

    private enum Key: String, CodingKey {
        case address
    }

    public func encode(to encoder: any Encoder) throws {
        try site.encode(to: encoder)
        var container = encoder.container(keyedBy: Key.self)
        try container.encode(address, forKey: .address)
    }
}
