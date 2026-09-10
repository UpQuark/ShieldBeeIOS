# Testing strategy for the iOS app

Reasoning behind the test suite added in
[SHI-49](https://linear.app/shieldbug/issue/SHI-49/add-automated-test-coverage-for-the-ios-app).
The tracked checklist lives on that ticket; this document is the *why*, and is meant to
outlive it.

## The question that shaped everything

"Can we test that the blocking itself works?"

It decomposes into four independent links. Three are testable without a phone; only the
fourth is not.

| # | Link | Where it lives | How it's tested |
|---|---|---|---|
| 1 | Which domains are on the list | `ShieldBeeStore.activeDomains()`, written to the shared key `blockedURLs` | Unit tests, plus a UI assertion via the debug diagnostics screen |
| 2 | Whether the tunnel is running | `ScheduleManager.evaluate()`, `VPNManager.toggleVPN()`, `isScheduleControlled` | Unit tests against a fake `VPNControlling` and an injected clock |
| 3 | What the tunnel does with a DNS query | `DNSBlockingEngine` (extracted from `PacketTunnelProvider`) | Unit tests at the byte level |
| 4 | iOS actually routing DNS through the tunnel | The operating system | Device smoke tests only |

### A correction worth recording

"Sites are blocked during a schedule and not outside it" and "sites are blocked when
blocking is on, not when off" sound like blocklist assertions. They are not. In both
cases the list of blocked domains is byte-for-byte identical — `activeDomains()` never
consults `masterBlockingEnabled`, and `ScheduleManager.evaluate()` only calls
`connect()` / `disconnect()`. The only thing that changes is whether the tunnel runs.

So neither is expressible as a UI assertion about the blocked-sites list. Both are
tunnel-state behaviours, and they belong in unit tests against a fake VPN.

### Why link 3 is the high-value one

The extension's blocking decision is pure byte manipulation with no NetworkExtension
dependency at all, except the final `packetFlow.writePackets` call — `isDomainBlocked`,
`parseDNSQuery`, `replyNXDOMAIN`, `buildUDP`, `buildIP`, `checksum`.

Pulled out behind one entry point — `response(to packet: Data) -> Decision`, where
`Decision` is `.block(Data)` / `.forward(Data)` / `.ignore` — a test can build a real DNS
query packet for `www.reddit.com`, feed it to an engine seeded with `["reddit.com"]`, and
assert the returned bytes are a well-formed NXDOMAIN response: RCODE 3, the transaction
ID echoed, the question section echoed, a valid IP header checksum.

That is genuinely "blocking works" — the exact bytes that would go on the wire — running
in milliseconds with no simulator. It also locks in that `notreddit.com` must *not* be
blocked, which the current `hasSuffix(".\(domain)")` handles correctly but nothing guards.

**Build wrinkle:** extension code cannot be `@testable import`ed from the app's unit-test
bundle, so `DNSBlockingEngine.swift` needs membership in the app, the extension, and the
test target. Both source folders are `PBXFileSystemSynchronizedRootGroup`s — every file
in them is compiled automatically — so this is the one place a real `.pbxproj` edit is
unavoidable.

## Why there's a debug diagnostics screen

The XCUITest runner is a separate process and is **not** entitled to the App Group, on
device or in the simulator. It therefore cannot read `blockedURLs` to check what the
extension would see.

A `#if DEBUG` screen listing the effective blocklist, read back from the shared
container, gives UI tests something to assert against — and doubles as a manual debugging
tool for exactly the class of bug SHI-46 was.

## Why schedules need an injected clock

`ScheduleManager.isActive` calls `Date()` and `Calendar.current` internally. Without
taking `now` and `calendar` as parameters, schedule tests depend on the wall clock and
the machine's timezone, and overnight windows (22:00–06:00) are only reachable if the
test can claim it is 23:30. A real device's clock is no more helpful here than a
simulator's.

## Why there's a device-only tier

Two things no simulator test can do:

1. **Link 4.** The extension actually runs, so the whole chain is live.
2. **The SHI-50 bug class.** When the App Group ID in code isn't one the target is
   entitled to, iOS does not error — it silently returns private per-process storage, and
   the app and extension stop seeing each other's data. That is an entitlement and
   provisioning-profile fact, so it exists only on device. A device test where the app
   writes the blocklist and the extension reads it back is the only automated guard
   against it recurring.

**On NXDOMAIN caching:** blocked answers get cached, which makes a naive
resolve-a-blocked-domain test stateful and flaky. Resolve a freshly generated random
subdomain instead — `<uuid>.reddit.com` — which has never been cached by anything and is
covered by the subdomain rule. That sidesteps caching and exercises subdomain matching as
a side effect.

**Limits.** The tier cannot run in CI — GitHub-hosted runners have no iOS devices, which
is why SHI-52 scopes CI to unit tests. And installing the VPN configuration raises a
system prompt requiring the **device passcode**, which XCUITest cannot type. It is a
one-time grant per device, so an already-provisioned phone runs the suite fine; a clean
device needs a human once.

Device tests do not replace the byte-level tests. When a device test fails it reports
"blocking is broken" and localises nothing. The unit tests say which link broke. Smoke
alarm versus diagnosis.

## Feature inventory — what the five headline journeys miss

Recorded so the gaps are visible rather than rediscovered.

| Area | Not covered by the five journeys | Belongs in |
|---|---|---|
| Blocklist | Per-site enable toggle (disable without deleting) — changes `activeDomains()` | Unit + UI |
| Blocklist | Duplicate site silently rejected | Unit |
| Blocklist | URL normalisation — `https://Reddit.com/r/all?x=1` becomes `reddit.com` | Unit |
| Categories | Add and remove a *custom* domain within a category | Unit + UI |
| Categories | Expand / collapse a category row | UI |
| Schedules | Overnight window crossing midnight | Unit (needs the clock seam) |
| Schedules | Weekday membership — a Tuesday-only schedule is inactive on Wednesday | Unit |
| Schedules | `nextEventText` wording: today / tomorrow / named weekday | Unit |
| Schedules | Enable or disable a schedule without deleting it | UI |
| VPN | Window ends → disconnects *only* if the schedule opened it (SHI-40) | Unit, fake VPN |
| VPN | Manual toggle clears `isScheduleControlled` | Unit, fake VPN |
| VPN | `.invalid` status raises the permission alert instead of toggling | Not testable |
| App lock | 60-second grace window — a quick app switch does not re-prompt | Unit (clock seam) |
| App lock | Deep Breath counts down, can't be dismissed, and runs *before* the PIN | UI |
| App lock | Deep Breath duration stepper, 5–60 in steps of 5 | UI |
| App lock | Password lock style (`SecureField`) | UI |
| App lock | Switching PIN ↔ Password: `lockType` commits only after the new secret saves | UI |
| App lock | Change PIN, Remove PIN, the "Remove PIN?" confirm alert | UI |
| App lock | "Forgot PIN?" reset flow | UI |
| App lock | Face ID off by default, disabled until a secret exists, re-auth to enable (SHI-47) | UI |
| Settings | Theme light / dark / system actually applies | UI |
| Storage | Legacy App Group migration (SHI-50) | Unit |
| Storage | `UserPreferences` partial-blob decoding doesn't wipe unrelated settings | Unit |

## Dead code found during this inventory

Filed separately rather than fixed here: SHI-55 (the saved "enable blocking" preference
is never read back) and SHI-56 (`deterrentEnabled`, the block counter, a stale duplicate
of the packet tunnel compiled into the app target, and a stray extension plist in the
app bundle).
