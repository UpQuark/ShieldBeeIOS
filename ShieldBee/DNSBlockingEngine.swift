//
//  DNSBlockingEngine.swift
//  ShieldBee
//
//  The blocking decision, with no NetworkExtension involved.
//
//  The app blocks a website by running a local VPN that intercepts DNS lookups — the
//  request a phone makes to turn "reddit.com" into an IP address — and answering
//  "no such domain" (NXDOMAIN) for anything on the blocklist. Everything else is
//  forwarded to a real upstream resolver and relayed back.
//
//  That whole decision is pure byte manipulation, so it lives here rather than in
//  `PacketTunnelProvider`, which can only run inside a VPN extension on a real device.
//  This type has no dependencies beyond Foundation and can be unit tested directly.
//
//  Membership: compiled into the app target (which owns this folder), the VPN
//  extension target, and — via `@testable import ShieldBee` — the unit test bundle.
//

import Foundation

struct DNSBlockingEngine {

    /// What the tunnel should do with one captured packet.
    enum Decision: Equatable {
        /// Not a DNS query for us — hand it back to the system untouched.
        case ignore
        /// A blocked domain. The payload is a finished IP packet (an NXDOMAIN reply)
        /// ready to be written straight back to the packet flow.
        case block(Data)
        /// An allowed domain. `query` is the raw DNS payload to send upstream;
        /// `replyPort` is the port the answer must come back to, and is passed to
        /// `replyPacket(dnsPayload:to:)` once upstream responds.
        case forward(query: Data, replyPort: UInt16)
    }

    /// Well-known DNS-over-HTTPS/TLS providers. These are blocked outright so that a
    /// browser using its own encrypted resolver falls back to system DNS, which the
    /// tunnel can see.
    static let defaultDoHProviders: Set<String> = [
        "dns.google", "dns.cloudflare.com", "cloudflare-dns.com",
        "one.one.one.one", "doh.opendns.com", "dns.quad9.net",
        "doh.cleanbrowsing.org", "dns.nextdns.io", "dns.adguard-dns.com",
        "dns.controld.com", "freedns.controld.com",
    ]

    /// The address assigned to the device's end of the tunnel — replies are sent here.
    let tunnelAddress: String
    /// The fake resolver address the tunnel advertises; only packets aimed at it are ours.
    let virtualDNS: String
    let dohProviders: Set<String>

    /// Lowercased. Assign through `setBlockedDomains(_:)` so normalisation is not skipped.
    private(set) var blockedDomains: Set<String>

    init(blockedDomains: [String] = [],
         dohProviders: Set<String> = DNSBlockingEngine.defaultDoHProviders,
         tunnelAddress: String = "192.0.2.1",
         virtualDNS: String = "192.0.2.2") {
        self.blockedDomains = Set(blockedDomains.map { $0.lowercased() })
        self.dohProviders = dohProviders
        self.tunnelAddress = tunnelAddress
        self.virtualDNS = virtualDNS
    }

    mutating func setBlockedDomains(_ domains: [String]) {
        blockedDomains = Set(domains.map { $0.lowercased() })
    }

    // MARK: - Domain check

    /// A domain matches if it is on the list exactly, or is any subdomain of an entry.
    /// "notreddit.com" therefore does not match "reddit.com".
    func isDomainBlocked(_ domain: String) -> Bool {
        let lower = domain.lowercased()
        if dohProviders.contains(where: { lower == $0 || lower.hasSuffix(".\($0)") }) { return true }
        return blockedDomains.contains { lower == $0 || lower.hasSuffix(".\($0)") }
    }

    // MARK: - Entry point

    func response(to packet: Data) -> Decision {
        let b = [UInt8](packet)
        guard b.count >= 20, (b[0] >> 4) == 4 else { return .ignore }  // IPv4 only

        let ihl   = Int(b[0] & 0x0F) * 4
        let proto = b[9]
        let dstIP = "\(b[16]).\(b[17]).\(b[18]).\(b[19])"

        // Only UDP packets destined for the virtual DNS address are ours.
        guard proto == 17, dstIP == virtualDNS else { return .ignore }

        guard let info = parseDNSQuery(b, ihl: ihl) else { return .ignore }

        guard isDomainBlocked(info.domain) else {
            return .forward(query: info.dnsPayload, replyPort: info.srcPort)
        }
        return .block(replyPacket(dnsPayload: nxdomain(for: info), to: info.srcPort))
    }

    /// Wraps a DNS payload in UDP and IP headers addressed back at the device, so it
    /// can be written to the packet flow. Used both for our own NXDOMAIN replies and
    /// for relaying an upstream resolver's answer.
    func replyPacket(dnsPayload: Data, to replyPort: UInt16) -> Data {
        let udp = buildUDP(payload: dnsPayload, srcPort: 53, dstPort: replyPort)
        return buildIP(payload: udp, srcIP: virtualDNS, dstIP: tunnelAddress, proto: 17)
    }

    // MARK: - DNS parsing

    struct DNSInfo: Equatable {
        let transactionID: UInt16
        let domain: String
        let questionSection: Data
        let srcPort: UInt16
        let dnsPayload: Data
    }

    private func parseDNSQuery(_ b: [UInt8], ihl: Int) -> DNSInfo? {
        let udpOff = ihl
        guard b.count >= udpOff + 8 else { return nil }
        let srcPort = (UInt16(b[udpOff]) << 8) | UInt16(b[udpOff + 1])
        let dstPort = (UInt16(b[udpOff + 2]) << 8) | UInt16(b[udpOff + 3])
        guard dstPort == 53 else { return nil }

        let dnsOff = udpOff + 8
        guard b.count >= dnsOff + 12 else { return nil }
        let dns = Array(b[dnsOff...])
        guard (dns[2] & 0x80) == 0 else { return nil }  // queries only

        let txID = (UInt16(dns[0]) << 8) | UInt16(dns[1])
        var idx = 12
        let qStart = idx
        var labels: [String] = []

        while idx < dns.count {
            let len = Int(dns[idx])
            if len == 0 { idx += 1; break }
            idx += 1
            guard idx + len <= dns.count else { return nil }
            if let s = String(bytes: dns[idx..<idx + len], encoding: .utf8) { labels.append(s) }
            idx += len
        }
        guard idx + 4 <= dns.count else { return nil }

        return DNSInfo(transactionID: txID, domain: labels.joined(separator: "."),
                       questionSection: Data(dns[qStart..<(idx + 4)]),
                       srcPort: srcPort, dnsPayload: Data(dns))
    }

    /// A "no such domain" answer: the query's transaction ID and question echoed back,
    /// response bit set, RCODE 3, no answer records.
    private func nxdomain(for info: DNSInfo) -> Data {
        var dns = Data()
        dns.append(UInt8(info.transactionID >> 8)); dns.append(UInt8(info.transactionID & 0xFF))
        dns.append(0x81); dns.append(0x83)          // response + NXDOMAIN
        dns.append(0x00); dns.append(0x01)          // 1 question
        dns.append(0x00); dns.append(0x00)          // 0 answers
        dns.append(0x00); dns.append(0x00)
        dns.append(0x00); dns.append(0x00)
        dns.append(contentsOf: info.questionSection)
        return dns
    }

    // MARK: - Packet builders

    private func buildUDP(payload: Data, srcPort: UInt16, dstPort: UInt16) -> Data {
        let len = UInt16(8 + payload.count)
        var udp = Data()
        udp.append(UInt8(srcPort >> 8)); udp.append(UInt8(srcPort & 0xFF))
        udp.append(UInt8(dstPort >> 8)); udp.append(UInt8(dstPort & 0xFF))
        udp.append(UInt8(len >> 8));     udp.append(UInt8(len & 0xFF))
        udp.append(0x00); udp.append(0x00)  // checksum optional in IPv4
        udp.append(contentsOf: payload)
        return udp
    }

    private func buildIP(payload: Data, srcIP: String, dstIP: String, proto: UInt8) -> Data {
        let src = srcIP.split(separator: ".").compactMap { UInt8($0) }
        let dst = dstIP.split(separator: ".").compactMap { UInt8($0) }
        guard src.count == 4, dst.count == 4 else { return Data() }

        let total = UInt16(20 + payload.count)
        var ip = Data(count: 20)
        ip[0] = 0x45; ip[1] = 0x00
        ip[2] = UInt8(total >> 8); ip[3] = UInt8(total & 0xFF)
        ip[6] = 0x40                    // don't fragment
        ip[8] = 0x40; ip[9] = proto     // TTL=64
        ip[12] = src[0]; ip[13] = src[1]; ip[14] = src[2]; ip[15] = src[3]
        ip[16] = dst[0]; ip[17] = dst[1]; ip[18] = dst[2]; ip[19] = dst[3]
        let ck = checksum([UInt8](ip))
        ip[10] = UInt8(ck >> 8); ip[11] = UInt8(ck & 0xFF)
        return ip + payload
    }

    private func checksum(_ bytes: [UInt8]) -> UInt16 {
        var sum: UInt32 = 0
        for i in stride(from: 0, to: bytes.count & ~1, by: 2) {
            sum += (UInt32(bytes[i]) << 8) | UInt32(bytes[i + 1])
        }
        if bytes.count % 2 != 0 { sum += UInt32(bytes.last!) << 8 }
        while sum >> 16 != 0 { sum = (sum & 0xFFFF) + (sum >> 16) }
        return ~UInt16(truncatingIfNeeded: sum)
    }
}
