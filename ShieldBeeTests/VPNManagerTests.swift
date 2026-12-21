//
//  VPNManagerTests.swift
//  ShieldBeeTests
//

import NetworkExtension
import Testing
@testable import ShieldBee

@MainActor
struct VPNManagerTests {

    /// BEE-100: without a connect rule *and* the enabled flag, iOS leaves the VPN off after
    /// a restart.
    @Test func blockingAsksIOSToReconnectOnAnyNetwork() {
        let manager = NETunnelProviderManager()

        VPNManager.setOnDemand(true, on: manager)

        #expect(manager.isOnDemandEnabled)
        #expect(manager.onDemandRules?.count == 1)
        #expect(manager.onDemandRules?.first is NEOnDemandRuleConnect)
        #expect(manager.onDemandRules?.first?.interfaceTypeMatch == .any)
    }

    @Test func stoppingBlockingTellsIOSNotToReconnect() {
        let manager = NETunnelProviderManager()

        VPNManager.setOnDemand(true, on: manager)
        VPNManager.setOnDemand(false, on: manager)

        #expect(!manager.isOnDemandEnabled)
    }
}
