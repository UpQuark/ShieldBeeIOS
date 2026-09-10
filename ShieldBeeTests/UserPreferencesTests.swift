//
//  UserPreferencesTests.swift
//  ShieldBeeTests
//
//  Milestone 0 — the smallest useful unit test, proving the harness runs.
//

import Foundation
import Testing
@testable import ShieldBee

struct UserPreferencesTests {

    /// `UserPreferences` decodes field-by-field with `decodeIfPresent` so that a settings
    /// blob written by an older build — one missing keys added since — still decodes,
    /// rather than throwing and silently resetting every setting to its default.
    @Test func decodingPartialBlobKeepsPresentFieldsAndDefaultsTheRest() throws {
        let json = Data(#"{"theme":"dark"}"#.utf8)

        let prefs = try JSONDecoder().decode(UserPreferences.self, from: json)
        let defaults = UserPreferences()

        #expect(prefs.theme == .dark)

        #expect(prefs.deepBreathEnabled == defaults.deepBreathEnabled)
        #expect(prefs.deepBreathDuration == defaults.deepBreathDuration)
        #expect(prefs.masterBlockingEnabled == defaults.masterBlockingEnabled)
        #expect(prefs.lockType == defaults.lockType)
        #expect(prefs.biometricUnlockEnabled == defaults.biometricUnlockEnabled)
    }
}
