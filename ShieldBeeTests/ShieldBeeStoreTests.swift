//
//  ShieldBeeStoreTests.swift
//  ShieldBeeTests
//
//  `ShieldBeeStore` is the object holding all app state — blocked sites, categories,
//  schedules, settings — saved as JSON in a `UserDefaults` container the app shares with
//  the VPN extension. These tests hand it a throwaway container instead of the real one,
//  so nothing here reads or writes the data on the device.
//

import Foundation
import Testing
@testable import ShieldBee

@MainActor
struct ShieldBeeStoreTests {

    // MARK: - Which domains end up blocked

    /// The list handed to the VPN is the union of individually blocked sites and the
    /// members of every enabled category, each domain appearing once. "reddit.com" is in
    /// the Social Media category, so blocking it by hand as well must not double it up.
    @Test func activeDomainsUnionsSitesAndCategoriesWithoutDuplicates() {
        withScratchDefaults { defaults in
            let store = ShieldBeeStore(defaults: defaults, legacyDefaults: nil)
            store.addBlockedSite(domain: "reddit.com")
            store.addBlockedSite(domain: "example.com")
            store.setCategoryEnabled(.socialMedia, enabled: true)

            let active = store.activeDomains()

            #expect(active.filter { $0 == "reddit.com" }.count == 1)
            #expect(active.contains("example.com"))
            #expect(active.contains("facebook.com"))     // a category member, never added by hand
            #expect(Set(active).count == active.count)
        }
    }

    /// A site can be switched off without being deleted. It stays in the list the user
    /// sees, and drops out of the list the VPN enforces.
    @Test func aDisabledSiteStopsBeingBlockedButStaysInTheList() {
        withScratchDefaults { defaults in
            let store = ShieldBeeStore(defaults: defaults, legacyDefaults: nil)
            store.addBlockedSite(domain: "example.com")
            let id = store.blockedSites[0].id

            store.setBlockedSiteEnabled(id, enabled: false)

            #expect(store.blockedSites.count == 1)
            #expect(!store.activeDomains().contains("example.com"))
        }
    }

    /// SHI-46: turning on a category used to dump all of its member sites into the user's
    /// own blocked-sites list — not immediately, but on the next launch, once the saved
    /// state was read back. The two lists are separate and must stay separate.
    @Test func enablingACategoryNeverAddsItsMembersToTheUsersOwnList() {
        withScratchDefaults { defaults in
            let store = ShieldBeeStore(defaults: defaults, legacyDefaults: nil)
            store.setCategoryEnabled(.socialMedia, enabled: true)
            #expect(store.blockedSites.isEmpty)

            // Reopening the app is a fresh store reading the same saved state.
            let reopened = ShieldBeeStore(defaults: defaults, legacyDefaults: nil)

            #expect(reopened.blockedSites.isEmpty)
            #expect(reopened.isEnabled(.socialMedia))
            #expect(reopened.activeDomains().contains("reddit.com"))
        }
    }

    /// A domain covered twice — blocked by hand and a member of an enabled category —
    /// stays blocked until both are gone. Removing either one alone changes nothing.
    @Test func aDomainCoveredTwiceSurvivesLosingEitherCover() {
        withScratchDefaults { defaults in
            let store = ShieldBeeStore(defaults: defaults, legacyDefaults: nil)
            store.addBlockedSite(domain: "reddit.com")
            store.setCategoryEnabled(.socialMedia, enabled: true)

            store.removeBlockedSite(id: store.blockedSites[0].id)
            #expect(store.activeDomains().contains("reddit.com"))  // still in the category

            store.addBlockedSite(domain: "reddit.com")
            store.setCategoryEnabled(.socialMedia, enabled: false)
            #expect(store.activeDomains().contains("reddit.com"))  // still blocked by hand

            store.removeBlockedSite(id: store.blockedSites[0].id)
            #expect(!store.activeDomains().contains("reddit.com"))
        }
    }

    // MARK: - Saving and reloading

    @Test func everythingTheUserSetSurvivesReopeningTheApp() throws {
        try withScratchDefaults { defaults in
            let store = ShieldBeeStore(defaults: defaults, legacyDefaults: nil)
            store.addBlockedSite(domain: "example.com")
            store.setCategoryEnabled(.gambling, enabled: true)
            store.addCustomDomain("bet.example", to: .gambling)
            store.addSchedule(BlockSchedule(startHour: 22, endHour: 6, activeDays: [2, 3]))
            var prefs = UserPreferences()
            prefs.theme = .dark
            prefs.deepBreathDuration = 30
            store.updatePreferences(prefs)

            let reopened = ShieldBeeStore(defaults: defaults, legacyDefaults: nil)

            #expect(reopened.blockedSites.map(\.domain) == ["example.com"])
            #expect(reopened.isEnabled(.gambling))
            #expect(reopened.customDomains(for: .gambling) == ["bet.example"])
            let schedule = try #require(reopened.schedules.first)
            #expect(schedule.startHour == 22)
            #expect(schedule.endHour == 6)
            #expect(schedule.activeDays == [2, 3])
            #expect(reopened.preferences.theme == .dark)
            #expect(reopened.preferences.deepBreathDuration == 30)
        }
    }

    // MARK: - Moving data out of the old storage container (SHI-50)

    /// Earlier builds saved to a container the app was not entitled to, so the VPN
    /// extension could never see it. On first launch the newer build copies that data
    /// across. It must happen exactly once — otherwise every launch would resurrect data
    /// the user has since deleted.
    @Test func dataFromTheOldContainerIsCopiedAcrossOnceAndNeverAgain() {
        withScratchDefaults { current in
            withScratchDefaults { old in
                let oldStore = ShieldBeeStore(defaults: old, legacyDefaults: nil)
                oldStore.addBlockedSite(domain: "reddit.com")

                let store = ShieldBeeStore(defaults: current, legacyDefaults: old)
                #expect(store.blockedSites.map(\.domain) == ["reddit.com"])

                // Anything written to the old container afterwards is ignored.
                oldStore.addBlockedSite(domain: "example.com")
                let reopened = ShieldBeeStore(defaults: current, legacyDefaults: old)
                #expect(reopened.blockedSites.map(\.domain) == ["reddit.com"])
            }
        }
    }

    /// The current container is not empty either — it holds pre-rename data, which the
    /// copy overwrites. That older data is kept under a backup key rather than dropped.
    @Test func theCopyKeepsWhateverItOverwrote() throws {
        try withScratchDefaults { current in
            try withScratchDefaults { old in
                let stale = ShieldBeeStore(defaults: current, legacyDefaults: nil)
                stale.addBlockedSite(domain: "stale.example")
                // Creating any store marks the container as already migrated. Clear that
                // flag to model a container this build has not yet run the copy against.
                current.removeObject(forKey: ShieldBeeStore.Keys.legacyGroupMigrated)

                let oldStore = ShieldBeeStore(defaults: old, legacyDefaults: nil)
                oldStore.addBlockedSite(domain: "reddit.com")

                let store = ShieldBeeStore(defaults: current, legacyDefaults: old)
                #expect(store.blockedSites.map(\.domain) == ["reddit.com"])

                let backupKey = ShieldBeeStore.Keys.blockedSites + ShieldBeeStore.Keys.preGroupFixBackupSuffix
                let backup = try #require(current.data(forKey: backupKey))
                let kept = try JSONDecoder().decode([BlockedSite].self, from: backup)
                #expect(kept.map(\.domain) == ["stale.example"])
            }
        }
    }

    @Test func anEmptyOldContainerLeavesTheCurrentOneAlone() {
        withScratchDefaults { current in
            withScratchDefaults { old in
                let store = ShieldBeeStore(defaults: current, legacyDefaults: old)
                store.addBlockedSite(domain: "example.com")

                let reopened = ShieldBeeStore(defaults: current, legacyDefaults: old)
                #expect(reopened.blockedSites.map(\.domain) == ["example.com"])
            }
        }
    }
}

// MARK: - Helpers

/// Runs `body` against a throwaway `UserDefaults` container, deleted again afterwards, so
/// no test touches the real shared container or leaks state into the next test.
@MainActor
private func withScratchDefaults(_ body: (UserDefaults) throws -> Void) rethrows {
    let name = "test.\(UUID().uuidString)"
    let defaults = UserDefaults(suiteName: name)!
    defer { defaults.removePersistentDomain(forName: name) }
    try body(defaults)
}
