//
//  VPNManager.swift
//  ShieldBee
//
//  Created by Sam Ennis on 5/28/25.
//

import Foundation
import NetworkExtension

class VPNManager: ObservableObject, VPNControlling {
    static let shared = VPNManager()

    @Published var isConnected = false
    @Published var connectionStatus: NEVPNStatus = .invalid
    @Published var errorMessage: String? = nil

    private var vpnManager: NETunnelProviderManager?

    /// Must match the entitled group — see ShieldBeeStore.appGroupID.
    private static let appGroupID = "group.shieldbug.ShieldBug"

    static var blockedURLs: [String] {
        UserDefaults(suiteName: appGroupID)?.stringArray(forKey: "blockedURLs") ?? []
    }

    private init() {
        setupVPN()
        observeVPNStatus()
    }
    
    private func setupVPN() {
        NETunnelProviderManager.loadAllFromPreferences { [weak self] managers, error in
            guard let self = self else { return }

            if let error = error {
                print("Failed to load VPN preferences: \(error)")
                DispatchQueue.main.async { self.errorMessage = "Load preferences failed: \(error.localizedDescription)" }
            }

            if let existing = managers?.first {
                self.vpnManager = existing
                DispatchQueue.main.async { self.updateConnectionStatus() }
            } else {
                // First launch — create config and trigger permission dialog
                let manager = NETunnelProviderManager()
                manager.localizedDescription = "ShieldBee VPN"
                let proto = NETunnelProviderProtocol()
                proto.providerBundleIdentifier = "shieldbee.ShieldBee.ShieldBee-VPN-Extension"
                proto.serverAddress = "127.0.0.1"
                manager.protocolConfiguration = proto
                manager.isEnabled = true
                manager.saveToPreferences { [weak self] saveError in
                    guard let self = self else { return }
                    if let saveError = saveError {
                        print("Failed to request VPN permission: \(saveError)")
                        DispatchQueue.main.async { self.errorMessage = "Save preferences failed: \(saveError.localizedDescription)" }
                        return
                    }
                    self.vpnManager = manager
                    DispatchQueue.main.async { self.updateConnectionStatus() }
                }
            }
        }
    }
    
    private func observeVPNStatus() {
        NotificationCenter.default.addObserver(
            forName: .NEVPNStatusDidChange,
            object: nil,
            queue: .main
        ) { [weak self] _ in
            self?.updateConnectionStatus()
        }

        // Send updated block list to the running extension (no tunnel restart needed).
        NotificationCenter.default.addObserver(
            forName: .blockListDidChange,
            object: nil,
            queue: .main
        ) { [weak self] _ in
            self?.sendBlockListToExtension()
        }
    }

    private func sendBlockListToExtension() {
        guard let session = vpnManager?.connection as? NETunnelProviderSession,
              vpnManager?.connection.status == .connected else { return }
        guard let data = try? JSONEncoder().encode(VPNManager.blockedURLs) else { return }
        try? session.sendProviderMessage(data) { _ in }
    }
    
    private func updateConnectionStatus() {
        guard let vpnManager = vpnManager else { return }
        
        connectionStatus = vpnManager.connection.status
        isConnected = vpnManager.connection.status == .connected
    }
    
    /// Main-actor isolated because it touches the store, and because its only caller is the
    /// Setup tab's toggle, which is already on the main actor.
    @MainActor
    func toggleVPN() {
        guard let vpnManager = vpnManager else { return }
        // Any flip from the UI is a manual decision, so schedules stop owning this connection.
        ShieldBeeStore.shared.isScheduleControlled = false
        if vpnManager.connection.status == .connected { disconnect() }
        else { connect() }
    }

    func connect() { connectVPN() }
    func disconnect() { disconnectVPN() }

    private func connectVPN() {
        guard let vpnManager = vpnManager else { return }
        
        // Configure the VPN
        let protocolConfiguration = NETunnelProviderProtocol()
        protocolConfiguration.providerBundleIdentifier = "shieldbee.ShieldBee.ShieldBee-VPN-Extension"
        protocolConfiguration.serverAddress = "127.0.0.1" // Local VPN
        
        // Pass blocked URLs to the VPN extension
        protocolConfiguration.providerConfiguration = [
            "blockedURLs": VPNManager.blockedURLs
        ]
        
        vpnManager.protocolConfiguration = protocolConfiguration
        vpnManager.localizedDescription = "ShieldBee VPN"
        vpnManager.isEnabled = true
        
        // Save the configuration
        vpnManager.saveToPreferences { [weak self] error in
            guard let self = self else { return }
            if let error = error {
                print("Failed to save VPN configuration: \(error)")
                DispatchQueue.main.async { self.errorMessage = "Save config failed: \(error.localizedDescription)" }
                return
            }

            // Start the VPN connection
            do {
                try vpnManager.connection.startVPNTunnel()
            } catch {
                print("Failed to start VPN: \(error)")
                DispatchQueue.main.async { self.errorMessage = "Start tunnel failed: \(error.localizedDescription)" }
            }
        }
    }
    
    private func disconnectVPN() {
        vpnManager?.connection.stopVPNTunnel()
    }
    
    func requestVPNPermission() {
        setupVPN()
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