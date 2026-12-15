// SPDX-License-Identifier: Apache-2.0

import Foundation
import Testing
@testable import WarrenCore

struct SiteAddressTests {
    private let root: URL
    private let paths: WarrenPaths

    init() throws {
        root = try temporaryDirectory("address")
        paths = WarrenPaths(root: root.appendingPathComponent("home"))
    }

    private func site() throws -> ResolvedSite {
        let folder = root.appendingPathComponent("shop")
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        return try SiteRegistry(paths: paths).add(path: folder.path)
    }

    private func proxy(httpsPort: Int) throws {
        try NetworkSettings(httpPort: 8080, httpsPort: httpsPort).save(paths)
    }

    @Test func thePortIsAddedOnlyWhenItIsNot443() {
        #expect(SiteAddress.url("shop.test", httpsPort: 443) == "https://shop.test")
        #expect(SiteAddress.url("shop.test", httpsPort: 9443) == "https://shop.test:9443")
        #expect(SiteAddress.host("shop.test", httpsPort: 443) == "shop.test")
        #expect(SiteAddress.host("shop.test", httpsPort: 9443) == "shop.test:9443")
    }

    @Test func aSiteUsesThePortTheProxyWasStartedWith() throws {
        let site = try site()
        try proxy(httpsPort: 443)
        #expect(SiteAddress.url(of: site, paths: paths) == "https://shop.test")
        try proxy(httpsPort: 9443)
        #expect(SiteAddress.url(of: site, paths: paths) == "https://shop.test:9443")
    }

    @Test func theListedJSONAddsTheAddressToTheSitesFields() throws {
        let site = try site()
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.sortedKeys, .withoutEscapingSlashes]
        let data = try encoder.encode([AddressedSite(site, httpsPort: 9443)])
        let object = try #require(JSONSerialization.jsonObject(with: data) as? [[String: Any]]).first
        #expect(object?["address"] as? String == "https://shop.test:9443")
        #expect(object?["id"] as? String == "shop" && object?["domains"] as? [String] == ["shop.test"])
        let standard = try encoder.encode(AddressedSite(site, httpsPort: 443))
        #expect(String(bytes: standard, encoding: .utf8)?.contains("\"address\":\"https://shop.test\"") == true)
    }

    @Test func theSetupPlanNamesTheAddressWithItsPort() throws {
        let site = try site()
        try proxy(httpsPort: 9443)
        let planner = SetupPlanner(paths: paths)
        #expect(planner.siteStep(site, registered: false).title == "Add the site at https://shop.test:9443")
        #expect(planner.siteStep(site, registered: true).detail == "https://shop.test:9443")
    }

    @Test func theAppsSiteCarriesTheAddress() {
        var site = Site(
            id: "shop", domain: "shop.test", stack: "", runtime: "", detail: "", path: "", state: .running,
            shareURL: nil
        )
        #expect(site.address == "https://shop.test" && site.host == "shop.test")
        site.httpsPort = 9443
        #expect(site.address == "https://shop.test:9443" && site.host == "shop.test:9443")
    }
}
