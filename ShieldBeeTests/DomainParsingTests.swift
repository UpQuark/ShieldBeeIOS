//
//  DomainParsingTests.swift
//  ShieldBeeTests
//
//  What the app makes of whatever the user types into the "block a site" box.
//

import Foundation
import Testing
@testable import ShieldBee

struct DomainParsingTests {

    /// Blocking works on the domain alone, so a pasted address has to be reduced to one.
    @Test func aPastedAddressIsReducedToItsDomain() {
        #expect(parseDomain("https://Reddit.com/r/all?x=1") == "reddit.com")
        #expect(parseDomain("http://example.com") == "example.com")
        #expect(parseDomain("example.com/path/deeper") == "example.com")
        #expect(parseDomain("example.com?q=1") == "example.com")
        #expect(parseDomain("  REDDIT.com  ") == "reddit.com")
        #expect(parseDomain("news.bbc.co.uk") == "news.bbc.co.uk")
    }

    @Test func somethingThatIsNotADomainIsRejected() {
        #expect(parseDomain("") == nil)
        #expect(parseDomain("   ") == nil)
        #expect(parseDomain("reddit") == nil)          // no dot
        #expect(parseDomain("two words.com") == nil)
        #expect(parseDomain("https://") == nil)
    }
}

@MainActor
struct BlockedSiteDuplicateTests {

    /// Adding a site already on the list would show it twice and block nothing new.
    @Test func theSameDomainCannotBeBlockedTwice() {
        let defaults = UserDefaults(suiteName: "test.\(UUID().uuidString)")!
        let store = ShieldBeeStore(defaults: defaults, legacyDefaults: nil)

        store.addBlockedSite(domain: "reddit.com")
        store.addBlockedSite(domain: "reddit.com")

        #expect(store.blockedSites.count == 1)
    }

    @Test func aCategoryRefusesADuplicateCustomDomainToo() {
        let defaults = UserDefaults(suiteName: "test.\(UUID().uuidString)")!
        let store = ShieldBeeStore(defaults: defaults, legacyDefaults: nil)

        store.addCustomDomain("bet.example", to: .gambling)
        store.addCustomDomain("bet.example", to: .gambling)

        #expect(store.customDomains(for: .gambling) == ["bet.example"])
    }
}
