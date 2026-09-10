//
//  DomainParsing.swift
//  ShieldBee
//
//  Turning whatever the user typed into a domain.
//
//  People paste a full address rather than a bare domain — "https://Reddit.com/r/all?x=1"
//  when they mean "reddit.com" — and the VPN matches on the domain alone, so the input has
//  to be reduced to that before it is stored. Kept out of the views so it can be tested.
//

import Foundation

/// Strips scheme and path, lowercases, and validates the input looks like a domain.
/// Returns nil for anything that doesn't — an empty string, a bare word with no dot, or
/// something containing a space.
func parseDomain(_ input: String) -> String? {
    var s = input.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
    for scheme in ["https://", "http://"] {
        if s.hasPrefix(scheme) { s = String(s.dropFirst(scheme.count)) }
    }
    if let slash = s.firstIndex(of: "/") { s = String(s[s.startIndex..<slash]) }
    if let q = s.firstIndex(of: "?") { s = String(s[s.startIndex..<q]) }
    guard !s.isEmpty, s.contains("."), !s.contains(" ") else { return nil }
    return s
}
