//
//  DNSBlockingEngineTests.swift
//  ShieldBeeTests
//
//  Byte-level tests for the blocking decision.
//
//  The app blocks a site by running a local VPN that answers "no such domain"
//  (NXDOMAIN) to DNS lookups for anything on the blocklist. `DNSBlockingEngine` is
//  that decision with the VPN plumbing removed, so these tests feed it real DNS query
//  packets and check the exact bytes that would go on the wire — no device, no
//  simulator networking.
//

import Foundation
import Testing
@testable import ShieldBee

struct DNSBlockingEngineTests {

    // MARK: - Which domains match

    @Test func blocksTheExactDomain() {
        let engine = DNSBlockingEngine(blockedDomains: ["reddit.com"])
        #expect(engine.isBlocking(query(for: "reddit.com")))
    }

    @Test func blocksAnySubdomain() {
        let engine = DNSBlockingEngine(blockedDomains: ["reddit.com"])
        #expect(engine.isBlocking(query(for: "www.reddit.com")))
        #expect(engine.isBlocking(query(for: "oauth.gateway.reddit.com")))
    }

    /// The bug this guards: a suffix match without the leading dot would block every
    /// domain merely ending in the blocked string.
    @Test func doesNotBlockADomainThatMerelyEndsWithTheBlockedName() {
        let engine = DNSBlockingEngine(blockedDomains: ["reddit.com"])
        #expect(!engine.isBlocking(query(for: "notreddit.com")))
        #expect(!engine.isBlocking(query(for: "reddit.com.evil.example")))
    }

    @Test func matchesRegardlessOfCaseOnEitherSide() {
        let engine = DNSBlockingEngine(blockedDomains: ["Reddit.COM"])
        #expect(engine.isBlocking(query(for: "WWW.Reddit.com")))
    }

    /// Browsers that resolve names through their own encrypted resolver would bypass
    /// the tunnel entirely, so those resolvers are refused and the browser falls back
    /// to system DNS. This holds even with an empty blocklist.
    @Test func blocksEncryptedDNSProvidersSoBrowsersFallBackToSystemDNS() {
        let engine = DNSBlockingEngine()
        #expect(engine.isBlocking(query(for: "dns.google")))
        #expect(engine.isBlocking(query(for: "mozilla.cloudflare-dns.com")))
        #expect(!engine.isBlocking(query(for: "google.com")))
    }

    @Test func anAllowedDomainIsForwardedUpstreamWithItsReplyPort() throws {
        let engine = DNSBlockingEngine(blockedDomains: ["reddit.com"])
        let packet = dnsQueryPacket(domain: "example.com", transactionID: 0xBEEF, srcPort: 51_234)

        guard case .forward(let dnsQuery, let replyPort) = engine.response(to: packet) else {
            Issue.record("expected .forward"); return
        }
        #expect(replyPort == 51_234)
        // The payload handed upstream is the query's DNS section, untouched.
        #expect(dnsQuery == packet.suffix(from: 28))
    }

    // MARK: - Packets that are not ours

    @Test func ignoresPacketsThatAreNotDNSQueriesToTheVirtualResolver() {
        let engine = DNSBlockingEngine(blockedDomains: ["reddit.com"])

        #expect(engine.response(to: dnsQueryPacket(domain: "reddit.com", dstIP: "8.8.8.8")) == .ignore)
        #expect(engine.response(to: dnsQueryPacket(domain: "reddit.com", dstPort: 443)) == .ignore)
        #expect(engine.response(to: dnsQueryPacket(domain: "reddit.com", ipProtocol: 6)) == .ignore)
        #expect(engine.response(to: dnsQueryPacket(domain: "reddit.com", ipVersion: 6)) == .ignore)
        // A DNS *response* arriving at the tunnel is not something to answer.
        #expect(engine.response(to: dnsQueryPacket(domain: "reddit.com", isResponse: true)) == .ignore)
    }

    @Test func ignoresMalformedAndTruncatedPackets() {
        let engine = DNSBlockingEngine(blockedDomains: ["reddit.com"])
        let full = dnsQueryPacket(domain: "reddit.com")

        #expect(engine.response(to: Data()) == .ignore)
        #expect(engine.response(to: Data(repeating: 0, count: 12)) == .ignore)   // shorter than an IP header
        #expect(engine.response(to: full.prefix(24)) == .ignore)                 // no room for a UDP header
        #expect(engine.response(to: full.prefix(34)) == .ignore)                 // no room for a DNS header
        #expect(engine.response(to: full.prefix(full.count - 6)) == .ignore)     // name runs past the end
    }

    // MARK: - The refusal is a well-formed DNS answer

    @Test func theNXDOMAINReplyIsWellFormed() throws {
        let engine = DNSBlockingEngine(blockedDomains: ["reddit.com"])
        let query = dnsQueryPacket(domain: "www.reddit.com", transactionID: 0xABCD, srcPort: 40_000)

        guard case .block(let reply) = engine.response(to: query) else {
            Issue.record("expected .block"); return
        }
        let b = [UInt8](reply)

        // IP header: IPv4, 20 bytes, UDP, addressed back at the device from the resolver.
        #expect(b[0] == 0x45)
        #expect(b[9] == 17)
        #expect(Int(b[2]) << 8 | Int(b[3]) == b.count)
        #expect("\(b[12]).\(b[13]).\(b[14]).\(b[15])" == engine.virtualDNS)
        #expect("\(b[16]).\(b[17]).\(b[18]).\(b[19])" == engine.tunnelAddress)
        #expect(onesComplementSum(Array(b[0..<20])) == 0xFFFF)  // checksum verifies

        // UDP header: from port 53, back to the port that asked, length covering the payload.
        #expect(UInt16(b[20]) << 8 | UInt16(b[21]) == 53)
        #expect(UInt16(b[22]) << 8 | UInt16(b[23]) == 40_000)
        #expect(Int(b[24]) << 8 | Int(b[25]) == b.count - 20)

        // DNS: the transaction ID echoed, a response, RCODE 3 (no such domain),
        // the question echoed back, and no answer records.
        let dns = Array(b[28...])
        #expect(UInt16(dns[0]) << 8 | UInt16(dns[1]) == 0xABCD)
        #expect(dns[2] & 0x80 == 0x80)      // QR: this is a response
        #expect(dns[3] & 0x0F == 3)         // RCODE 3 = NXDOMAIN
        #expect(Int(dns[4]) << 8 | Int(dns[5]) == 1)  // one question
        #expect(Int(dns[6]) << 8 | Int(dns[7]) == 0)  // no answers
        #expect(Array(dns[12...]) == questionSection(for: "www.reddit.com"))
    }

    /// The same packet builders relay a real resolver's answer back into the tunnel.
    @Test func anUpstreamAnswerIsWrappedAndAddressedBackAtTheDevice() {
        let engine = DNSBlockingEngine()
        let payload = Data([0xDE, 0xAD, 0xBE, 0xEF])

        let b = [UInt8](engine.replyPacket(dnsPayload: payload, to: 40_000))

        #expect(b.count == 20 + 8 + payload.count)
        #expect(onesComplementSum(Array(b[0..<20])) == 0xFFFF)
        #expect(UInt16(b[22]) << 8 | UInt16(b[23]) == 40_000)
        #expect(Array(b[28...]) == [UInt8](payload))
    }
}

// MARK: - Helpers

private extension DNSBlockingEngine {
    /// Shorthand for "this packet gets refused", so the matching tests read as domain
    /// rules rather than packet plumbing.
    func isBlocking(_ packet: Data) -> Bool {
        if case .block = response(to: packet) { return true }
        return false
    }
}

/// A DNS query packet for `domain`, aimed at the tunnel's virtual resolver.
private func query(for domain: String) -> Data { dnsQueryPacket(domain: domain) }

/// Builds a real IPv4 + UDP + DNS query packet, the shape the tunnel reads off the wire.
private func dnsQueryPacket(domain: String,
                            transactionID: UInt16 = 0x1234,
                            srcPort: UInt16 = 5_555,
                            dstIP: String = "192.0.2.2",
                            dstPort: UInt16 = 53,
                            ipProtocol: UInt8 = 17,
                            ipVersion: UInt8 = 4,
                            isResponse: Bool = false) -> Data {
    var dns: [UInt8] = [
        UInt8(transactionID >> 8), UInt8(transactionID & 0xFF),
        isResponse ? 0x81 : 0x01, 0x00,   // flags: QR bit set only for a response
        0x00, 0x01,                       // 1 question
        0x00, 0x00, 0x00, 0x00, 0x00, 0x00,
    ]
    dns += questionSection(for: domain)

    let udpLength = UInt16(8 + dns.count)
    var udp: [UInt8] = [
        UInt8(srcPort >> 8), UInt8(srcPort & 0xFF),
        UInt8(dstPort >> 8), UInt8(dstPort & 0xFF),
        UInt8(udpLength >> 8), UInt8(udpLength & 0xFF),
        0x00, 0x00,                       // checksum optional in IPv4
    ]
    udp += dns

    let total = UInt16(20 + udp.count)
    var ip = [UInt8](repeating: 0, count: 20)
    ip[0] = (ipVersion << 4) | 0x05
    ip[2] = UInt8(total >> 8); ip[3] = UInt8(total & 0xFF)
    ip[8] = 0x40; ip[9] = ipProtocol
    let src: [UInt8] = [192, 0, 2, 1]
    let dst = dstIP.split(separator: ".").compactMap { UInt8($0) }
    for i in 0..<4 { ip[12 + i] = src[i]; ip[16 + i] = dst[i] }
    let ck = ~UInt16(truncatingIfNeeded: onesComplementSum(ip))
    ip[10] = UInt8(ck >> 8); ip[11] = UInt8(ck & 0xFF)

    return Data(ip + udp)
}

/// A DNS question: the name as length-prefixed labels, then type A, class IN.
private func questionSection(for domain: String) -> [UInt8] {
    var bytes: [UInt8] = []
    for label in domain.split(separator: ".") {
        bytes.append(UInt8(label.utf8.count))
        bytes += Array(label.utf8)
    }
    bytes += [0x00, 0x00, 0x01, 0x00, 0x01]
    return bytes
}

/// The 16-bit one's-complement sum used by IP checksums. Over a header that already
/// carries its checksum this comes to 0xFFFF, which is how a receiver verifies one.
private func onesComplementSum(_ bytes: [UInt8]) -> UInt32 {
    var sum: UInt32 = 0
    for i in stride(from: 0, to: bytes.count & ~1, by: 2) {
        sum += (UInt32(bytes[i]) << 8) | UInt32(bytes[i + 1])
    }
    if bytes.count % 2 != 0 { sum += UInt32(bytes.last!) << 8 }
    while sum >> 16 != 0 { sum = (sum & 0xFFFF) + (sum >> 16) }
    return sum
}
