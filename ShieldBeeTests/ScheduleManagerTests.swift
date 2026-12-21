//
//  ScheduleManagerTests.swift
//  ShieldBeeTests
//
//  `ScheduleManager` decides whether blocking should be on right now, based on the
//  windows the user set up ("block social media 09:00–17:00 on weekdays"), and switches
//  the VPN on or off to match.
//
//  Both of its dependencies are supplied here: the clock, so an overnight window can be
//  tested without waiting until half past eleven at night, and a stand-in for the VPN,
//  so the test can see what would have happened to the connection without one existing.
//

import Foundation
import Testing
@testable import ShieldBee

@MainActor
struct ScheduleManagerTests {

    // MARK: - Is blocking meant to be on right now

    @Test func aWindowIsActiveBetweenItsStartAndEnd() {
        let manager = ScheduleManager(store: throwawayStore(), vpn: FakeVPN())
        let workday = BlockSchedule(startHour: 9, endHour: 17, activeDays: [thursday])

        #expect(!manager.isActive(schedules: [workday], now: at(8, 59), calendar: cal))
        #expect(manager.isActive(schedules: [workday], now: at(9, 0), calendar: cal))
        #expect(manager.isActive(schedules: [workday], now: at(12, 30), calendar: cal))
        // The end time is when blocking stops, not the last minute it applies.
        #expect(!manager.isActive(schedules: [workday], now: at(17, 0), calendar: cal))
    }

    /// A window like 22:00–06:00 runs past midnight, so "now is after the start" and "now
    /// is before the end" are both enough on their own — the opposite of a normal window.
    @Test func anOvernightWindowIsActiveOnBothSidesOfMidnight() {
        let manager = ScheduleManager(store: throwawayStore(), vpn: FakeVPN())
        let overnight = BlockSchedule(startHour: 22, endHour: 6, activeDays: [thursday])

        #expect(manager.isActive(schedules: [overnight], now: at(23, 30), calendar: cal))
        #expect(manager.isActive(schedules: [overnight], now: at(2, 0), calendar: cal))
        #expect(!manager.isActive(schedules: [overnight], now: at(12, 0), calendar: cal))
        #expect(!manager.isActive(schedules: [overnight], now: at(21, 59), calendar: cal))
    }

    @Test func aWindowOnlyAppliesOnTheDaysItWasSetFor() {
        let manager = ScheduleManager(store: throwawayStore(), vpn: FakeVPN())
        let tuesdayOnly = BlockSchedule(startHour: 9, endHour: 17, activeDays: [tuesday])

        #expect(!manager.isActive(schedules: [tuesdayOnly], now: at(12, 0), calendar: cal))  // a Thursday
        #expect(manager.isActive(schedules: [tuesdayOnly], now: at(12, 0, onDay: 15), calendar: cal))
    }

    @Test func aSwitchedOffWindowNeverApplies() {
        let manager = ScheduleManager(store: throwawayStore(), vpn: FakeVPN())
        var off = BlockSchedule(startHour: 9, endHour: 17, activeDays: [thursday])
        off.isEnabled = false

        #expect(!manager.isActive(schedules: [off], now: at(12, 0), calendar: cal))
    }

    // MARK: - The "next event" label

    @Test func theLabelNamesTheNextThingThatWillHappen() {
        let manager = ScheduleManager(store: throwawayStore(), vpn: FakeVPN())
        let everyDay = BlockSchedule(startHour: 9, endHour: 17,
                                     activeDays: [1, 2, 3, 4, 5, 6, 7])

        // Before it starts today.
        #expect(manager.nextEventText(schedules: [everyDay], now: at(7, 0), calendar: cal)
                == "Starts today at 9:00 AM")
        // While it is running, the next event is the end of it.
        #expect(manager.nextEventText(schedules: [everyDay], now: at(12, 0), calendar: cal)
                == "Ends today at 5:00 PM")
        // Once it is over, the next one is tomorrow's.
        #expect(manager.nextEventText(schedules: [everyDay], now: at(18, 0), calendar: cal)
                == "Starts tomorrow at 9:00 AM")
    }

    /// Further out than tomorrow, the day is named rather than described.
    @Test func anEventSeveralDaysAwayIsNamedByItsWeekday() {
        let manager = ScheduleManager(store: throwawayStore(), vpn: FakeVPN())
        let mondays = BlockSchedule(startHour: 9, endHour: 17, activeDays: [monday])

        #expect(manager.nextEventText(schedules: [mondays], now: at(12, 0), calendar: cal)
                == "Starts Monday at 9:00 AM")
    }

    @Test func thereIsNoLabelWhenNothingIsScheduled() {
        let manager = ScheduleManager(store: throwawayStore(), vpn: FakeVPN())

        #expect(manager.nextEventText(schedules: [], now: at(12, 0), calendar: cal) == nil)
        // A window with no days selected can never come round.
        #expect(manager.nextEventText(schedules: [BlockSchedule(activeDays: [])],
                                      now: at(12, 0), calendar: cal) == nil)
    }

    // MARK: - Switching the VPN on and off

    @Test func enteringAWindowTurnsBlockingOn() {
        let store = throwawayStore()
        let vpn = FakeVPN()
        store.addSchedule(BlockSchedule(startHour: 9, endHour: 17, activeDays: [thursday]))

        ScheduleManager(store: store, vpn: vpn).evaluate(now: at(12, 0), calendar: cal)

        #expect(vpn.isConnected)
        #expect(vpn.connectCount == 1)
        #expect(store.isScheduleControlled)
    }

    @Test func leavingAWindowTurnsOffBlockingTheScheduleStarted() {
        let store = throwawayStore()
        let vpn = FakeVPN()
        store.addSchedule(BlockSchedule(startHour: 9, endHour: 17, activeDays: [thursday]))
        let manager = ScheduleManager(store: store, vpn: vpn)

        manager.evaluate(now: at(12, 0), calendar: cal)
        manager.evaluate(now: at(18, 0), calendar: cal)

        #expect(!vpn.isConnected)
        #expect(vpn.disconnectCount == 1)
    }

    /// SHI-40: blocking the user switched on by hand kept getting switched off again when
    /// a schedule window closed — reported as "the VPN toggle turns itself off". A
    /// schedule may only undo a connection it made itself.
    @Test func leavingAWindowLeavesAConnectionTheUserMadeAlone() {
        let store = throwawayStore()
        let vpn = FakeVPN()
        store.addSchedule(BlockSchedule(startHour: 9, endHour: 17, activeDays: [thursday]))
        vpn.connect()                          // as if the user tapped the toggle
        store.isScheduleControlled = false

        ScheduleManager(store: store, vpn: vpn).evaluate(now: at(18, 0), calendar: cal)

        #expect(vpn.isConnected)
        #expect(vpn.disconnectCount == 0)
    }

    @Test func anAlreadyRunningConnectionIsNotRestartedOnEveryCheck() {
        let store = throwawayStore()
        let vpn = FakeVPN()
        store.addSchedule(BlockSchedule(startHour: 9, endHour: 17, activeDays: [thursday]))
        let manager = ScheduleManager(store: store, vpn: vpn)

        manager.evaluate(now: at(12, 0), calendar: cal)
        manager.evaluate(now: at(12, 30), calendar: cal)
        manager.evaluate(now: at(13, 0), calendar: cal)

        #expect(vpn.connectCount == 1)
    }

    /// With no schedules set up at all, the manual toggle is in sole charge and the
    /// schedule logic must not touch the connection either way.
    @Test func withNoSchedulesTheConnectionIsLeftEntirelyAlone() {
        let store = throwawayStore()
        let vpn = FakeVPN()
        vpn.connect()

        ScheduleManager(store: store, vpn: vpn).evaluate(now: at(3, 0), calendar: cal)

        #expect(vpn.isConnected)
        #expect(vpn.disconnectCount == 0)
    }

    // MARK: - Restarts (BEE-100)

    /// The app is relaunched while a schedule's VPN is still running. The new instance has to
    /// know the schedule started it, or blocking never ends.
    @Test func aScheduleStillEndsItsBlockingAfterARelaunch() {
        let defaults = UserDefaults(suiteName: "test.\(UUID().uuidString)")!
        let vpn = FakeVPN()
        let before = ShieldBeeStore(defaults: defaults, legacyDefaults: nil)
        before.addSchedule(BlockSchedule(startHour: 9, endHour: 17, activeDays: [thursday]))
        ScheduleManager(store: before, vpn: vpn).evaluate(now: at(12, 0), calendar: cal)

        let after = ShieldBeeStore(defaults: defaults, legacyDefaults: nil)
        ScheduleManager(store: after, vpn: vpn).evaluate(now: at(18, 0), calendar: cal)

        #expect(vpn.disconnectCount == 1)
        #expect(!after.isScheduleControlled)
    }

    /// Opening the app inside a window, before iOS has restored blocking the user turned on
    /// by hand, must not hand that blocking to the schedule.
    @Test func aScheduleDoesNotClaimManualBlockingThatIsStillReconnecting() {
        let store = throwawayStore()
        let vpn = FakeVPN()
        store.addSchedule(BlockSchedule(startHour: 9, endHour: 17, activeDays: [thursday]))
        vpn.connect()
        vpn.drop()
        let manager = ScheduleManager(store: store, vpn: vpn)

        manager.evaluate(now: at(12, 0), calendar: cal)
        manager.evaluate(now: at(18, 0), calendar: cal)

        #expect(!store.isScheduleControlled)
        #expect(vpn.disconnectCount == 0)
    }

    /// If the window closed while the phone was restarting, iOS must be told to stop
    /// reconnecting even though the tunnel isn't up at that moment.
    @Test func aClosedWindowEndsBlockingThatIsStillReconnecting() {
        let store = throwawayStore()
        let vpn = FakeVPN()
        store.addSchedule(BlockSchedule(startHour: 9, endHour: 17, activeDays: [thursday]))
        let manager = ScheduleManager(store: store, vpn: vpn)
        manager.evaluate(now: at(12, 0), calendar: cal)
        vpn.drop()

        manager.evaluate(now: at(18, 0), calendar: cal)

        #expect(vpn.disconnectCount == 1)
    }
}

// MARK: - Helpers

/// Stands in for the real VPN, recording what it was asked to do.
private final class FakeVPN: VPNControlling {
    private(set) var isConnected = false
    private(set) var isBlockingRequested = false
    private(set) var connectCount = 0
    private(set) var disconnectCount = 0

    func connect() { connectCount += 1; isConnected = true; isBlockingRequested = true }
    func disconnect() { disconnectCount += 1; isConnected = false; isBlockingRequested = false }
    /// The tunnel is down but still wanted, as after a restart before iOS reconnects it.
    func drop() { isConnected = false }
}

/// A store backed by a throwaway container, so schedules added here are not saved to the
/// real app's data.
@MainActor
private func throwawayStore() -> ShieldBeeStore {
    ShieldBeeStore(defaults: UserDefaults(suiteName: "test.\(UUID().uuidString)")!,
                   legacyDefaults: nil)
}

/// A fixed calendar: UTC and US English, so times and day names don't depend on where or
/// how the machine running the tests is configured.
private let cal: Calendar = {
    var c = Calendar(identifier: .gregorian)
    c.timeZone = TimeZone(identifier: "UTC")!
    c.locale = Locale(identifier: "en_US_POSIX")
    return c
}()

private let monday = 2, tuesday = 3, thursday = 5

/// A time on Thursday 10 September 2026, unless another day of that month is named.
private func at(_ hour: Int, _ minute: Int, onDay day: Int = 10) -> Date {
    cal.date(from: DateComponents(year: 2026, month: 9, day: day, hour: hour, minute: minute))!
}
