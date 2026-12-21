//
//  ScheduleManager.swift
//  ShieldBee
//
//  Evaluates block schedules and drives the VPN on/off accordingly.
//  Called on app foreground and at app launch.
//

import Foundation

/// The part of the app that switches the blocking VPN on and off. `ScheduleManager` talks
/// to this rather than to `VPNManager` directly, so tests can watch what a schedule would
/// have done to the connection without a VPN existing.
@MainActor
protocol VPNControlling: AnyObject {
    /// Whether blocking is meant to be on, even if the tunnel is momentarily down.
    var isBlockingRequested: Bool { get }
    func connect()
    func disconnect()
}

struct ScheduleEvent {
    enum Kind { case start, end }
    let kind: Kind
    let date: Date
}

@MainActor
class ScheduleManager {
    static let shared = ScheduleManager()

    private let store: ShieldBeeStore
    private let vpn: VPNControlling

    /// Both collaborators are passed in so tests can supply a scratch store and a stand-in
    /// VPN. `now` and `calendar` are arguments on the methods below for the same reason:
    /// schedule behaviour otherwise depends on when and where the test happens to run, and
    /// an overnight window is only reachable if the test can claim it is 23:30.
    init(store: ShieldBeeStore, vpn: VPNControlling) {
        self.store = store
        self.vpn = vpn
    }

    private convenience init() {
        self.init(store: .shared, vpn: VPNManager.shared)
    }

    // MARK: - Schedule evaluation

    /// Returns true if the current time falls inside any enabled schedule entry.
    func isActive(schedules: [BlockSchedule], now: Date = Date(), calendar cal: Calendar = .current) -> Bool {
        let weekday  = cal.component(.weekday, from: now)
        let nowMins  = cal.component(.hour, from: now) * 60 + cal.component(.minute, from: now)

        return schedules.contains { s in
            guard s.isEnabled, s.activeDays.contains(weekday) else { return false }
            let start = s.startHour * 60 + s.startMinute
            let end   = s.endHour   * 60 + s.endMinute
            if start <= end {
                return nowMins >= start && nowMins < end
            } else {
                // Overnight schedule (e.g. 22:00 – 06:00)
                return nowMins >= start || nowMins < end
            }
        }
    }

    /// Returns the next schedule event (start or end) within the next 8 days.
    func nextEvent(schedules: [BlockSchedule], now: Date = Date(), calendar cal: Calendar = .current) -> ScheduleEvent? {
        let enabled = schedules.filter { $0.isEnabled && !$0.activeDays.isEmpty }
        guard !enabled.isEmpty else { return nil }

        let currentlyActive = isActive(schedules: enabled, now: now, calendar: cal)
        var candidates: [ScheduleEvent] = []

        for schedule in enabled {
            for dayOffset in 0...7 {
                guard let dayDate = cal.date(byAdding: .day, value: dayOffset, to: now) else { continue }
                let weekday = cal.component(.weekday, from: dayDate)
                guard schedule.activeDays.contains(weekday) else { continue }

                if currentlyActive {
                    if let endDate = cal.date(bySettingHour: schedule.endHour,
                                              minute: schedule.endMinute,
                                              second: 0, of: dayDate),
                       endDate > now {
                        candidates.append(ScheduleEvent(kind: .end, date: endDate))
                    }
                } else {
                    if let startDate = cal.date(bySettingHour: schedule.startHour,
                                                minute: schedule.startMinute,
                                                second: 0, of: dayDate),
                       startDate > now {
                        candidates.append(ScheduleEvent(kind: .start, date: startDate))
                    }
                }
            }
        }

        return candidates.min(by: { $0.date < $1.date })
    }

    /// Human-readable label for the next event (e.g. "Starts today at 9:00 AM").
    func nextEventText(schedules: [BlockSchedule], now: Date = Date(), calendar cal: Calendar = .current) -> String? {
        guard let event = nextEvent(schedules: schedules, now: now, calendar: cal) else { return nil }

        let timeFmt = DateFormatter()
        timeFmt.calendar = cal
        timeFmt.timeZone = cal.timeZone
        timeFmt.locale = cal.locale ?? .current
        timeFmt.dateFormat = "h:mm a"

        let action = event.kind == .start ? "Starts" : "Ends"
        let timeStr = timeFmt.string(from: event.date)

        // Relative to `now`, not the device clock, so the label agrees with the event it names.
        let tomorrow = cal.date(byAdding: .day, value: 1, to: now)
        if cal.isDate(event.date, inSameDayAs: now) {
            return "\(action) today at \(timeStr)"
        } else if let tomorrow, cal.isDate(event.date, inSameDayAs: tomorrow) {
            return "\(action) tomorrow at \(timeStr)"
        } else {
            let dayFmt = DateFormatter()
            dayFmt.calendar = cal
            dayFmt.timeZone = cal.timeZone
            dayFmt.locale = cal.locale ?? .current
            dayFmt.dateFormat = "EEEE"
            return "\(action) \(dayFmt.string(from: event.date)) at \(timeStr)"
        }
    }

    // MARK: - VPN control

    /// Checks whether the current time is within a schedule and
    /// connects/disconnects the VPN accordingly.
    /// Only acts when at least one schedule is enabled — otherwise the
    /// manual toggle in the Setup tab remains in full control.
    func evaluate(now: Date = Date(), calendar: Calendar = .current) {
        let enabled = store.schedules.filter { $0.isEnabled && !$0.activeDays.isEmpty }
        guard !enabled.isEmpty else { return }

        if isActive(schedules: enabled, now: now, calendar: calendar) {
            // Blocking that is wanted but momentarily down (say, just after a restart) is
            // left for iOS to restore. Claiming it here would let the end of this window
            // switch off blocking the user turned on by hand.
            if !vpn.isBlockingRequested {
                store.isScheduleControlled = true
                vpn.connect()
            }
        } else {
            // Only tear down a connection this schedule itself brought up. A VPN the user
            // switched on by hand stays on when the window closes.
            if vpn.isBlockingRequested && store.isScheduleControlled {
                store.isScheduleControlled = false
                vpn.disconnect()
            }
        }
    }
}
