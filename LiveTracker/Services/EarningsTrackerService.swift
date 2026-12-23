import Foundation
import OSLog

@Observable
@MainActor
final class EarningsTrackerService {
    private static let logger = Logger(
        subsystem: Bundle.main.bundleIdentifier ?? "LiveTracker",
        category: "EarningsTracker"
    )

    var currentEarnings: Decimal = 0
    /// Net pay per hour right now; zero when not working or on a break.
    var currentlyHourly: Decimal = 0
    var currentShiftType: ShiftType = .day
    var isOnBreak: Bool = false
    /// True while inside a shift, including breaks.
    var isWorking: Bool = false
    
    private let shiftRepository: ShiftRepository
    private let calculator: EarningsCalculating
    private let settingsVM: SettingsViewModel
    private let calendar: Calendar
    private let now: () -> Date
    
    private var completedShiftIDs: Set<UUID> = []
    private var completedShiftsEarnings: Decimal = 0
    /// Per active shift: earnings up to the start of the current stretch with
    /// one constant rate, so a tick is a single multiplication.
    private var activeSegments: [UUID: ActiveSegment] = [:]

    private struct ActiveSegment {
        let start: Date
        let end: Date
        let earnedBeforeStart: Decimal
        let netPerHour: Decimal

        func earnings(at date: Date) -> Decimal {
            earnedBeforeStart + netPerHour.multiplied(by: date.timeIntervalSince(start) / 3600)
        }
    }
    private var settingsRevision: UInt64?
    private var updateTask: Task<Void, Never>?
    
    init(
        shiftRepository: ShiftRepository,
        calculator: EarningsCalculating,
        settingsVM: SettingsViewModel,
        calendar: Calendar = SwedishMarket.calendar,
        now: @escaping () -> Date = Date.init
    ) {
        self.shiftRepository = shiftRepository
        self.calculator = calculator
        self.settingsVM = settingsVM
        self.calendar = calendar
        self.now = now
    }
    
    func invalidateCache() {
        let wasRunning = updateTask != nil
        if wasRunning {
            stopTimer()
        }
        resetCache()
        if wasRunning {
            startTimer()
        } else {
            updateEarnings()
        }
    }

    private func resetCache() {
        completedShiftsEarnings = 0
        completedShiftIDs.removeAll()
        activeSegments.removeAll()
    }
    
    func startTimer() {
        guard updateTask == nil else { return }
        updateEarnings()
        updateTask = Task { [weak self] in
            while !Task.isCancelled {
                guard let self = self else { break }

                var sleepInterval: TimeInterval = 60.0
                let now = self.now()
                let hasActiveShift = self.shiftRepository.currentMonthShifts.contains { shift in
                    now >= shift.start && now < shift.end
                }
                
                if hasActiveShift {
                    sleepInterval = 1.0
                } else {
                    for shift in self.shiftRepository.currentMonthShifts {
                        if shift.start > now {
                            let timeToStart = shift.start.timeIntervalSince(now)
                            sleepInterval = min(sleepInterval, timeToStart)
                        }
                    }
                    let nextBoundary = self.calculator.nextRateBoundary(
                        after: now,
                        calendar: self.calendar,
                        paySettingsProvider: { self.settingsVM.paySettings(for: $0) }
                    )
                    let timeToBoundary = nextBoundary.timeIntervalSince(now)
                    sleepInterval = min(sleepInterval, timeToBoundary)
                }
                
                sleepInterval = max(1.0, min(sleepInterval, 60.0))
                do {
                    try await Task.sleep(for: .seconds(sleepInterval))
                } catch {
                    break
                }
                self.updateEarnings()
            }
        }
    }
    
    func stopTimer() {
        updateTask?.cancel()
        updateTask = nil
    }
    
    /// Recomputes the live values for the current time, as each timer tick does.
    func refresh() {
        updateEarnings()
    }

    private func updateEarnings() {
        let now = now()

        do {
            if try shiftRepository.refreshShiftsIfMonthChanged(
                referenceDate: now,
                calendar: calendar
            ) {
                resetCache()
            }
        } catch {
            Self.logger.error("Could not refresh shifts after the month changed: \(error.localizedDescription)")
        }

        if settingsRevision != settingsVM.revision {
            resetCache()
            settingsRevision = settingsVM.revision
        }

        var activeTotal: Decimal = 0
        let month = shiftRepository.currentMonthInterval

        let paySettingsProvider: (Date) -> PaySettings? = { [weak self] date in
            self?.settingsVM.paySettings(for: date)
        }

        let activeShifts = shiftRepository.currentMonthShifts.filter { now >= $0.start && now < $0.end }
        isWorking = !activeShifts.isEmpty
        isOnBreak = activeShifts.contains { shift in
            guard let bStart = shift.breakStart, let bEnd = shift.breakEnd else { return false }
            return now >= bStart && now < bEnd
        }

        for shift in shiftRepository.currentMonthShifts {
            guard now >= shift.start else { continue }

            if now >= shift.end {
                if !completedShiftIDs.contains(shift.id) {
                    completedShiftsEarnings += calculator.breakdown(
                        for: shift,
                        workedUntil: shift.end,
                        within: month,
                        calendar: calendar,
                        paySettingsProvider: paySettingsProvider
                    ).netPay
                    completedShiftIDs.insert(shift.id)
                    activeSegments[shift.id] = nil
                }
            } else {
                let segment = activeSegment(for: shift, at: now, month: month, paySettingsProvider: paySettingsProvider)
                activeTotal += segment.earnings(at: now)
            }
        }

        let total = completedShiftsEarnings + activeTotal
        currentEarnings = total
        
        currentlyHourly = isWorking && !isOnBreak
            ? calculator.hourlyRate(for: now, calendar: calendar, paySettingsProvider: paySettingsProvider)
            : 0
        let type = calculator.currentType(for: now, calendar: calendar, paySettingsProvider: paySettingsProvider)
        currentShiftType = type
    }

    /// Returns the cached stretch for `shift` if `now` is still inside it,
    /// otherwise works out the next one. A stretch ends at the next OB or
    /// holiday boundary, break edge, pay-period change, shift end or month end.
    private func activeSegment(
        for shift: Shift,
        at now: Date,
        month: DateInterval?,
        paySettingsProvider: @escaping (Date) -> PaySettings?
    ) -> ActiveSegment {
        if let cached = activeSegments[shift.id], cached.start <= now, now < cached.end {
            return cached
        }

        var end = min(
            shift.end,
            calculator.nextRateBoundary(after: now, calendar: calendar, paySettingsProvider: paySettingsProvider)
        )
        if let month { end = min(end, month.end) }
        for edge in [shift.breakStart, shift.breakEnd].compactMap({ $0 }) where edge > now {
            end = min(end, edge)
        }

        let inUnpaidBreak = !shift.breakPaid
            && shift.breakStart.map { now >= $0 } == true
            && shift.breakEnd.map { now < $0 } == true
        let rate = inUnpaidBreak
            ? 0
            : calculator.hourlyRate(for: now, calendar: calendar, paySettingsProvider: paySettingsProvider)
        let earned = calculator.breakdown(
            for: shift,
            workedUntil: now,
            within: month,
            calendar: calendar,
            paySettingsProvider: paySettingsProvider
        ).netPay

        let segment = ActiveSegment(start: now, end: end, earnedBeforeStart: earned, netPerHour: rate)
        activeSegments[shift.id] = segment
        return segment
    }
}
