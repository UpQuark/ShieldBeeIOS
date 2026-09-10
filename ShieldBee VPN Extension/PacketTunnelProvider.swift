//
//  PacketTunnelProvider.swift
//  ShieldBee VPN Extension
//
//  Architecture: DNS-intercept only (split tunnel, DNS traffic only)
//
//  On startup:
//    1. Load the blocked domain list from the shared App Group (or providerConfiguration)
//    2. Route ONLY the virtual DNS address through the tunnel
//    3. All other IP traffic bypasses the tunnel entirely (no performance impact)
//
//  In the tunnel:
//    - DNS query for a blocked domain (exact or any subdomain) → NXDOMAIN
//    - DNS query for an allowed domain → forwarded to 8.8.8.8 and relayed back
//
//  This approach is fully hostname-based and generic. Blocking "x.com" automatically
//  covers api.x.com, pbs.x.com, every subdomain — without enumerating IPs or CDN ranges.
//
//  This class is deliberately a thin shell: it talks to iOS, and nothing else. Every
//  decision about a packet — is this domain blocked, what bytes answer it — lives in
//  `DNSBlockingEngine`, which has no NetworkExtension dependency and is unit tested.
//
//  Limitation: connections that were already established before the VPN connects
//  (or that survive a VPN restart via QUIC connection migration) are not affected.
//  Force-quitting an app after enabling blocking gives immediate effect.

import NetworkExtension
import Network

class PacketTunnelProvider: NEPacketTunnelProvider {

    private var engine = DNSBlockingEngine()

    private let upstreamDNS = "8.8.8.8"

    /// Must match the group in this target's entitlements and the containing app's.
    /// A mismatch yields private storage instead of the shared container, silently.
    private static let appGroupID = "group.shieldbug.ShieldBug"

    // MARK: - Lifecycle

    override func startTunnel(options: [String: NSObject]?, completionHandler: @escaping (Error?) -> Void) {
        // Prefer App Group UserDefaults (always up-to-date), fall back to providerConfiguration.
        if let shared = UserDefaults(suiteName: Self.appGroupID),
           let urls = shared.stringArray(forKey: "blockedURLs"), !urls.isEmpty {
            engine.setBlockedDomains(urls)
        } else if let cfg = (protocolConfiguration as? NETunnelProviderProtocol)?.providerConfiguration,
                  let urls = cfg["blockedURLs"] as? [String] {
            engine.setBlockedDomains(urls)
        }
        configureTunnel(completionHandler: completionHandler)
    }

    override func stopTunnel(with reason: NEProviderStopReason, completionHandler: @escaping () -> Void) {
        completionHandler()
    }

    override func handleAppMessage(_ messageData: Data, completionHandler: ((Data?) -> Void)?) {
        if let domains = try? JSONDecoder().decode([String].self, from: messageData) {
            engine.setBlockedDomains(domains)
        }
        completionHandler?(nil)
    }

    // MARK: - Tunnel setup

    private func configureTunnel(completionHandler: @escaping (Error?) -> Void) {
        let settings = NEPacketTunnelNetworkSettings(tunnelRemoteAddress: "127.0.0.1")

        // Override system DNS with our virtual resolver so every DNS query
        // comes through the tunnel's packet flow.
        settings.dnsSettings = NEDNSSettings(servers: [engine.virtualDNS])
        settings.dnsSettings?.matchDomains = [""]  // empty string = handle ALL domains

        // Only route the virtual DNS address through the tunnel.
        // All other traffic (HTTP, HTTPS, etc.) bypasses the tunnel and goes
        // directly over the native network — no proxying, no latency impact.
        let ipv4 = NEIPv4Settings(addresses: [engine.tunnelAddress], subnetMasks: ["255.255.255.252"])
        ipv4.includedRoutes = [
            NEIPv4Route(destinationAddress: engine.virtualDNS, subnetMask: "255.255.255.255")
        ]
        settings.ipv4Settings = ipv4

        setTunnelNetworkSettings(settings) { [weak self] error in
            if let error = error { completionHandler(error); return }
            self?.readPackets()
            completionHandler(nil)
        }
    }

    // MARK: - Packet loop

    private func readPackets() {
        packetFlow.readPackets { [weak self] packets, protocols in
            guard let self = self else { return }
            for (i, packet) in packets.enumerated() {
                self.handlePacket(packet, version: protocols[i])
            }
            self.readPackets()
        }
    }

    private func handlePacket(_ packet: Data, version: NSNumber) {
        switch engine.response(to: packet) {
        case .ignore:
            break
        case .block(let reply):
            packetFlow.writePackets([reply], withProtocols: [version])
        case .forward(let query, let replyPort):
            forwardToUpstream(query: query, replyPort: replyPort, version: version)
        }
    }

    /// Relay an allowed query to the real resolver and write its answer back into the tunnel.
    private func forwardToUpstream(query: Data, replyPort: UInt16, version: NSNumber) {
        let conn = NWConnection(host: NWEndpoint.Host(upstreamDNS), port: 53, using: .udp)
        conn.stateUpdateHandler = { [weak self] state in
            guard let self = self else { return }
            if case .ready = state {
                conn.send(content: query, completion: .contentProcessed { _ in })
                conn.receiveMessage { data, _, _, _ in
                    if let data = data {
                        let pkt = self.engine.replyPacket(dnsPayload: data, to: replyPort)
                        self.packetFlow.writePackets([pkt], withProtocols: [version])
                    }
                    conn.cancel()
                }
            } else if case .failed = state { conn.cancel() }
        }
        conn.start(queue: .global())
    }
}
