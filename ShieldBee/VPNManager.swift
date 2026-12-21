//
//  VPNManager.swift
//  ShieldBee
//
//  Created by Sam Ennis on 5/28/25.
//

import Foundation
import NetworkExtension

@MainActor
class VPNManager: ObservableObject, VPNControlling {
    static let shared = VPNManager()

    /// Whether the tunnel is up right now.
    @Published private(set) var isConnected = false
    /// Whether blocking is meant to be on. Stays true while iOS is bringing the tunnel back
    /// after a restart or a dropped connection, when `isConnected` is briefly false.
    @Published private(set) var isBlockingRequested = false
    @Published private(set) var connectionStatus: NEVPNStatus = .invalid
    @Published var errorMessage: String? = nil

    /// False until the saved configuration has been read, and whenever reading it fails.
    private var isStateKnown = false

    /// For the app lock: an unreadable state counts as blocking, so that a failure can't be
    /// used to get past the lock.
    var mayBeBlocking: Bool { isBlockingRequested || !isStateKnown }

    private var vpnManager: NETunnelProviderManager?

    /// The last queued operation. Each one waits for the one before it, so a request made
    /// during launch waits for the configuration to load, and a quick on/off lands in order.
    private var lastOperation: Task<Void, Never>?

    /// Must match the entitled group — see ShieldBeeStore.appGroupID.
    private static let appGroupID = "group.shieldbug.ShieldBug"
    private static let onDemandAdoptedKey = "vpn.onDemandAdopted"

    static var blockedURLs: [String] {
        UserDefaults(suiteName: appGroupID)?.stringArray(forKey: "blockedURLs") ?? []
    }

    private init() {
        observeVPNStatus()
        enqueue {
            await self.load(createIfMissing: true)
            await self.adoptOnDemandIfNeeded()
        }
    }

    // MARK: - Requests

    func connect() {
        isBlockingRequested = true
        enqueue { await self.startBlocking() }
    }

    func disconnect() {
        isBlockingRequested = false
        enqueue { await self.stopBlocking() }
    }

    func toggleVPN() {
        // Any flip from the UI is a manual decision, so schedules stop owning this connection.
        ShieldBeeStore.shared.isScheduleControlled = false
        if isBlockingRequested { disconnect() } else { connect() }
    }

    func requestVPNPermission() {
        enqueue { await self.load(createIfMissing: true) }
    }

    /// Re-reads the configuration, which the user can change in iOS Settings while the app
    /// is suspended, and returns once every request made so far has finished.
    func refresh() async {
        enqueue {
            await self.load(createIfMissing: false)
            // iOS may have started the tunnel without the app, so hand it the current list.
            self.sendBlockListToExtension()
        }
        await waitUntilIdle()
    }

    /// Returns once every request made so far has finished. Background work must wait for
    /// this, or iOS can suspend the app before the change is saved.
    func waitUntilIdle() async {
        await lastOperation?.value
    }

    private func enqueue(_ operation: @escaping @MainActor () async -> Void) {
        let previous = lastOperation
        lastOperation = Task { @MainActor in
            await previous?.value
            await operation()
        }
    }

    // MARK: - Configuration

    /// Connect On Demand is what makes iOS bring the tunnel back by itself after a restart or
    /// a dropped connection. While it is on, iOS also undoes a plain stop, so it has to be
    /// switched off before blocking is deliberately ended.
    static func setOnDemand(_ enabled: Bool, on manager: NETunnelProviderManager) {
        if enabled {
            let rule = NEOnDemandRuleConnect()
            rule.interfaceTypeMatch = .any
            manager.onDemandRules = [rule]
        }
        manager.isOnDemandEnabled = enabled
    }

    private static func makeProtocolConfiguration() -> NETunnelProviderProtocol {
        let configuration = NETunnelProviderProtocol()
        configuration.providerBundleIdentifier = "shieldbee.ShieldBee.ShieldBee-VPN-Extension"
        configuration.serverAddress = "127.0.0.1" // Local VPN
        configuration.providerConfiguration = ["blockedURLs": blockedURLs]
        return configuration
    }

    private func load(createIfMissing: Bool) async {
        do {
            vpnManager = try await NETunnelProviderManager.loadAllFromPreferences().first
            isStateKnown = true
        } catch {
            isStateKnown = false
            report("Load preferences failed", error)
            return
        }

        if vpnManager == nil && createIfMissing {
            // First launch — saving a configuration triggers the permission dialog.
            let manager = NETunnelProviderManager()
            manager.localizedDescription = "ShieldBee VPN"
            manager.protocolConfiguration = Self.makeProtocolConfiguration()
            manager.isEnabled = true
            do {
                try await manager.saveToPreferences()
                try await manager.loadFromPreferences()
                vpnManager = manager
            } catch {
                report("Save preferences failed", error)
            }
        }
        updateState()
    }

    /// Versions before BEE-100 started the tunnel without Connect On Demand. Switch it on
    /// for a tunnel that is already running, so nobody has to turn blocking off and on again.
    /// Happens once: after that, turning it off in iOS Settings is the user's choice.
    private func adoptOnDemandIfNeeded() async {
        let defaults = UserDefaults.standard
        guard !defaults.bool(forKey: Self.onDemandAdoptedKey),
              let vpnManager, Self.isUp(vpnManager.connection.status) else { return }

        Self.setOnDemand(true, on: vpnManager)
        do {
            try await vpnManager.saveToPreferences()
            defaults.set(true, forKey: Self.onDemandAdoptedKey)
        } catch {
            report("Save config failed", error)
            try? await vpnManager.loadFromPreferences()
        }
        updateState()
    }

    private func startBlocking() async {
        defer { updateState() }
        guard let vpnManager else { return }

        vpnManager.protocolConfiguration = Self.makeProtocolConfiguration()
        vpnManager.localizedDescription = "ShieldBee VPN"
        vpnManager.isEnabled = true
        Self.setOnDemand(true, on: vpnManager)

        do {
            try await vpnManager.saveToPreferences()
            // A just-saved configuration can't be started until it is loaded back.
            try await vpnManager.loadFromPreferences()
        } catch {
            report("Save config failed", error)
            try? await vpnManager.loadFromPreferences()
            return
        }
        UserDefaults.standard.set(true, forKey: Self.onDemandAdoptedKey)

        do {
            try vpnManager.connection.startVPNTunnel()
        } catch {
            report("Start tunnel failed", error)
        }
    }

    private func stopBlocking() async {
        defer { updateState() }
        guard let vpnManager else { return }

        Self.setOnDemand(false, on: vpnManager)
        do {
            try await vpnManager.saveToPreferences()
        } catch {
            report("Save config failed", error)
            try? await vpnManager.loadFromPreferences()
        }
        vpnManager.connection.stopVPNTunnel()
    }

    // MARK: - State

    private func observeVPNStatus() {
        NotificationCenter.default.addObserver(
            forName: .NEVPNStatusDidChange,
            object: nil,
            queue: .main
        ) { [weak self] _ in
            MainActor.assumeIsolated { self?.updateConnectionStatus() }
        }

        // Send updated block list to the running extension (no tunnel restart needed).
        NotificationCenter.default.addObserver(
            forName: .blockListDidChange,
            object: nil,
            queue: .main
        ) { [weak self] _ in
            MainActor.assumeIsolated { self?.sendBlockListToExtension() }
        }
    }

    private func sendBlockListToExtension() {
        guard let session = vpnManager?.connection as? NETunnelProviderSession,
              session.status == .connected else { return }
        guard let data = try? JSONEncoder().encode(VPNManager.blockedURLs) else { return }
        try? session.sendProviderMessage(data) { _ in }
    }

    private func updateConnectionStatus() {
        connectionStatus = vpnManager?.connection.status ?? .invalid
        isConnected = connectionStatus == .connected
    }

    private func updateState() {
        updateConnectionStatus()
        let staysOn = vpnManager.map { $0.isEnabled && $0.isOnDemandEnabled } ?? false
        isBlockingRequested = staysOn || Self.isUp(connectionStatus)
    }

    private static func isUp(_ status: NEVPNStatus) -> Bool {
        status == .connected || status == .connecting || status == .reasserting
    }

    private func report(_ context: String, _ error: Error) {
        print("\(context): \(error)")
        errorMessage = "\(context): \(error.localizedDescription)"
    }
}

extension NEVPNStatus {
    var description: String {
        switch self {
        case .invalid:
            return "Invalid"
        case .disconnected:
            return "Disconnected"
        case .connecting:
            return "Connecting"
        case .connected:
            return "Connected"
        case .reasserting:
            return "Reasserting"
        case .disconnecting:
            return "Disconnecting"
        @unknown default:
            return "Unknown"
        }
    }
} 