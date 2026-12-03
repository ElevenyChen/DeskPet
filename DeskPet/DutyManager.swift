import Foundation

// Tracks the higher-level "on duty / off duty" state, separate from
// individual focus sessions. One DutyPeriod per clock-in; reopening
// work after clocking out starts a new period on the same day.
class DutyManager {
    static let shared = DutyManager()

    private let settings = SettingsManager.shared

    // A "workday" runs 05:00 → 05:00 next morning: anything before 5am still
    // belongs to the previous evening's day (跨夜加班算前一天).
    static let dayCutoffHour = 5

    static func workdayKey(for date: Date) -> Date {
        Calendar.current.startOfDay(for: date.addingTimeInterval(-TimeInterval(dayCutoffHour * 3600)))
    }

    static func workdayInterval(containing date: Date) -> DateInterval {
        let start = workdayKey(for: date).addingTimeInterval(TimeInterval(dayCutoffHour * 3600))
        return DateInterval(start: start, duration: 86400)
    }

    var periods: [DutyPeriod] {
        get { settings.dutyPeriods }
        set { settings.dutyPeriods = newValue }
    }

    var openPeriod: DutyPeriod? {
        periods.last(where: { $0.offDuty == nil })
    }

    var isOnDuty: Bool { openPeriod != nil }

    func periodsOn(day: Date) -> [DutyPeriod] {
        let interval = DutyManager.workdayInterval(containing: day)
        return periods.filter { $0.onDuty >= interval.start && $0.onDuty < interval.end }.sorted { $0.onDuty < $1.onDuty }
    }

    var hasClockedOutToday: Bool {
        periodsOn(day: Date()).contains { $0.offDuty != nil }
    }

    func clockIn(at date: Date = Date()) {
        guard openPeriod == nil else { return }
        var list = periods
        list.append(DutyPeriod(id: UUID(), onDuty: date, offDuty: nil, offDutyInferred: false))
        periods = list
        if stretchStart == nil { stretchStart = date }
    }

    func clockOut(at date: Date = Date(), final: Bool = true) {
        endBreak(at: date)
        closeStretch(at: date, kind: .mixed)  // safety net; callers label first
        var list = periods
        guard let idx = list.lastIndex(where: { $0.offDuty == nil }) else { return }
        list[idx].offDuty = max(date, list[idx].onDuty)
        list[idx].offDutyInferred = false
        list[idx].offDutyFinal = final
        periods = list
    }

    // Last clock-out on this day that was declared "done for today"
    func finalClockOut(on day: Date) -> Date? {
        periodsOn(day: day).compactMap { $0.offDutyFinal == true ? $0.offDuty : nil }.max()
    }

    var hasFinalClockOutToday: Bool {
        finalClockOut(on: Date()) != nil
    }

    // Duty blocks started after the day was already declared done —
    // the metric worth watching (vs. normal multi-block days)
    func reopensAfterFinal(on day: Date) -> Int {
        let periods = periodsOn(day: day)
        guard let firstFinalOff = periods.compactMap({ $0.offDutyFinal == true ? $0.offDuty : nil }).min() else { return 0 }
        return periods.filter { $0.onDuty > firstFinalOff }.count
    }

    // An open period left over from a previous workday (forgot to clock out)
    func staleOpenPeriod() -> DutyPeriod? {
        guard let open = openPeriod else { return nil }
        return DutyManager.workdayKey(for: open.onDuty) < DutyManager.workdayKey(for: Date()) ? open : nil
    }

    // End of the last work segment recorded in that workday
    func lastWorkEnd(inWorkdayOf date: Date) -> Date? {
        segmentsOn(day: date).map { $0.end }.max()
    }

    func close(id: UUID, at date: Date, inferred: Bool) {
        // A break still open past the clock-out ends there; one that only began
        // afterwards (went on break, never came back) isn't part of this day at all
        var brks = breaks
        if let idx = brks.lastIndex(where: { $0.end == nil }) {
            if brks[idx].start >= date { brks.remove(at: idx) } else { brks[idx].end = date }
            breaks = brks
        }
        if let start = stretchStart, start < date {
            closeStretch(at: date, kind: .mixed)
        } else {
            stretchStart = nil
        }
        var list = periods
        guard let idx = list.firstIndex(where: { $0.id == id }) else { return }
        list[idx].offDuty = max(date, list[idx].onDuty)
        list[idx].offDutyInferred = inferred
        list[idx].offDutyFinal = true
        periods = list
    }

    // MARK: - Backfill (补打卡)

    enum BackfillResult {
        case clockedIn      // block (re)opened: still on duty
        case clockedOut(final: Bool)
    }

    // One edit covering BOTH ends of the current duty block (the open one,
    // else today's last, else a new one): 上班 `clockIn`, 下班 `clockOut`
    // (nil = still on duty). Either end may move earlier or later — the user
    // punches whenever they remember, so nothing is locked. Other blocks on
    // the same day are trimmed to make room, the span pulled earlier than the
    // old clock-in is credited as work, and segments/breaks are clipped to the
    // resulting duty envelope so totals can't double-count.
    @discardableResult
    func applyBackfill(clockIn: Date, clockOut: Date?, final: Bool) -> BackfillResult {
        let day = DutyManager.workdayKey(for: clockIn)
        // A block left open from an earlier workday is NOT today's block: moving
        // its clock-in to today would erase that day and leave its overnight
        // break swallowing this morning. Close it at its last recorded work.
        // (The dialog asks about it first; this is the safety net.)
        if let stale = openPeriod, DutyManager.workdayKey(for: stale.onDuty) < day {
            close(id: stale.id, at: lastWorkEnd(inWorkdayOf: stale.onDuty) ?? stale.onDuty, inferred: true)
        }
        var list = periods
        var target: DutyPeriod
        var isNew = false
        if let idx = list.lastIndex(where: { $0.offDuty == nil }) {
            target = list.remove(at: idx)
        } else if let idx = list.indices.reversed().first(where: { DutyManager.workdayKey(for: list[$0].onDuty) == day }) {
            target = list.remove(at: idx)
        } else {
            target = DutyPeriod(id: UUID(), onDuty: clockIn, offDuty: nil, offDutyInferred: false)
            isNew = true
        }
        let wasOpen = target.offDuty == nil
        let oldOnDuty = target.onDuty
        let oldOffDuty = target.offDuty
        target.onDuty = clockIn
        target.offDuty = clockOut
        target.offDutyInferred = false
        target.offDutyFinal = clockOut == nil ? nil : final

        // Other blocks on the same day give way to what the user typed
        let newEnd = clockOut ?? Date.distantFuture
        var kept: [DutyPeriod] = []
        for var p in list {
            guard DutyManager.workdayKey(for: p.onDuty) == day else { kept.append(p); continue }
            let pEnd = p.offDuty ?? Date()
            if pEnd <= clockIn || p.onDuty >= newEnd { kept.append(p); continue }   // disjoint
            if p.onDuty >= clockIn && pEnd <= newEnd { continue }                   // swallowed
            if p.onDuty < clockIn {
                p.offDuty = clockIn                                                 // keep the head
            } else {
                p.onDuty = newEnd                                                   // keep the tail
            }
            kept.append(p)
        }
        kept.append(target)
        kept.sort { $0.onDuty < $1.onDuty }
        periods = kept

        // ── Work segments ──
        var segs = settings.workSegments
        if clockIn < oldOnDuty {
            // Missed span before the old clock-in counts as work — and it is
            // the SAME block the user clocked in for, just started earlier. So
            // stretch whatever began at the old clock-in back to the new one
            // (running stretch, or its already-closed first segment) instead of
            // logging a separate 混合「补打卡」 piece in front of it.
            let startsAtOldClockIn: (Date) -> Bool = { abs($0.timeIntervalSince(oldOnDuty)) < 60 }
            if let start = stretchStart, startsAtOldClockIn(start) {
                stretchStart = clockIn
            } else if let idx = segs.firstIndex(where: { startsAtOldClockIn($0.start) }) {
                segs[idx].start = clockIn
            } else {
                segs.append(WorkSegment(id: UUID(), start: clockIn, end: oldOnDuty, kind: .mixed, note: "补打卡"))
            }
        }
        if isNew, let out = clockOut {
            // Brand-new block entered after the fact: the whole span is work
            segs.append(WorkSegment(id: UUID(), start: clockIn, end: out, kind: .mixed, note: "补打卡"))
        }

        // ── Running stretch / breaks ──
        let result: BackfillResult
        if let out = clockOut {
            if let start = stretchStart {
                if start < out {
                    segs.append(WorkSegment(id: UUID(), start: start, end: out, kind: .mixed, note: ""))
                }
                stretchStart = nil
            }
            var brks = breaks
            if let idx = brks.lastIndex(where: { $0.end == nil }) {
                if brks[idx].start >= out { brks.remove(at: idx) } else { brks[idx].end = out }
                breaks = brks
            }
            result = .clockedOut(final: final)
        } else {
            if !isOnBreak {
                let base: Date
                if let start = stretchStart {
                    base = start
                } else if isNew {
                    base = clockIn                 // back-dated clock-in: counts from then
                } else if wasOpen {
                    base = Date()
                } else {
                    base = oldOffDuty ?? clockIn   // reopened: counts from where it was cut off
                }
                stretchStart = max(base, clockIn)
            }
            result = .clockedIn
        }

        settings.workSegments = DutyManager.clipped(segs, toDutyOn: day, periods: periods)
        breaks = DutyManager.clipped(breaks, toDutyOn: day, periods: periods)
        return result
    }

    // Segments on `day` must lie inside that day's duty envelope (the open
    // block extends to now); pieces outside are dropped, overlaps are removed.
    private static func clipped(_ segs: [WorkSegment], toDutyOn day: Date, periods: [DutyPeriod]) -> [WorkSegment] {
        let blocks = periods
            .filter { workdayKey(for: $0.onDuty) == day }
            .map { ($0.onDuty, $0.offDuty ?? Date.distantFuture) }
        var out: [WorkSegment] = []
        for seg in segs {
            guard workdayKey(for: seg.start) == day else { out.append(seg); continue }
            for (bStart, bEnd) in blocks {
                let s = max(seg.start, bStart), e = min(seg.end, bEnd)
                guard e > s else { continue }
                var piece = seg
                piece.id = (s == seg.start && e == seg.end) ? seg.id : UUID()
                piece.start = s
                piece.end = e
                out.append(piece)
            }
        }
        return dedupeOverlaps(out)
    }

    private static func clipped(_ brks: [BreakPeriod], toDutyOn day: Date, periods: [DutyPeriod]) -> [BreakPeriod] {
        let blocks = periods
            .filter { workdayKey(for: $0.onDuty) == day }
            .map { ($0.onDuty, $0.offDuty ?? Date.distantFuture) }
        var out: [BreakPeriod] = []
        for brk in brks {
            guard workdayKey(for: brk.start) == day else { out.append(brk); continue }
            let end = brk.end ?? Date.distantFuture
            for (bStart, bEnd) in blocks {
                let s = max(brk.start, bStart), e = min(end, bEnd)
                guard e > s else { continue }
                var piece = brk
                piece.start = s
                piece.end = (brk.end == nil && bEnd == Date.distantFuture) ? nil : e
                out.append(piece)
            }
        }
        return out
    }

    // Overlapping segments only ever come from repeated backfills; the true
    // work time is their union. Later segments give way to earlier ones.
    static func dedupeOverlaps(_ segs: [WorkSegment]) -> [WorkSegment] {
        var out: [WorkSegment] = []
        var frontier = Date.distantPast
        for var seg in segs.sorted(by: { $0.start < $1.start }) {
            if seg.start < frontier { seg.start = frontier }
            guard seg.end.timeIntervalSince(seg.start) >= 60 else { continue }
            frontier = max(frontier, seg.end)
            out.append(seg)
        }
        return out
    }

    func removeOverlappingSegments() {
        let cleaned = DutyManager.dedupeOverlaps(settings.workSegments)
        if cleaned.count != settings.workSegments.count || zip(cleaned, settings.workSegments).contains(where: { $0.start != $1.start }) {
            settings.workSegments = cleaned
        }
    }

    // MARK: - Breaks (休息/私人时间, inside the duty envelope)

    var breaks: [BreakPeriod] {
        get { settings.breakPeriods }
        set { settings.breakPeriods = newValue }
    }

    var openBreak: BreakPeriod? {
        breaks.last(where: { $0.end == nil })
    }

    var isOnBreak: Bool { openBreak != nil }

    func startBreak(at date: Date = Date()) {
        guard isOnDuty, openBreak == nil else { return }
        closeStretch(at: date, kind: .mixed)  // safety net; callers label first
        var list = breaks
        list.append(BreakPeriod(id: UUID(), start: date, end: nil))
        breaks = list
    }

    // The whole "break" was actually work: drop the record and let the
    // running stretch start where the break began
    func convertOpenBreakToWork() {
        guard let brk = openBreak else { return }
        var list = breaks
        list.removeAll { $0.id == brk.id }
        breaks = list
        stretchStart = brk.start
    }

    // Retro-insert a break (e.g. confirmed idle time)
    func insertBreak(from: Date, to: Date) {
        var list = breaks
        list.append(BreakPeriod(id: UUID(), start: from, end: max(to, from)))
        breaks = list
    }

    func endBreak(at date: Date = Date()) {
        var list = breaks
        guard let idx = list.lastIndex(where: { $0.end == nil }) else { return }
        list[idx].end = max(date, list[idx].start)
        breaks = list
    }

    func breaksOn(day: Date) -> [BreakPeriod] {
        let interval = DutyManager.workdayInterval(containing: day)
        return breaks.filter { $0.start >= interval.start && $0.start < interval.end }.sorted { $0.start < $1.start }
    }

    // MARK: - Active stretch (state-first: clock in → work accumulates by itself)

    var stretchStart: Date? {
        get { settings.activeStretchStart }
        set { settings.activeStretchStart = newValue }
    }

    var segments: [WorkSegment] { settings.workSegments }

    func segmentsOn(day: Date) -> [WorkSegment] {
        let interval = DutyManager.workdayInterval(containing: day)
        return segments.filter { $0.start >= interval.start && $0.start < interval.end }.sorted { $0.start < $1.start }
    }

    @discardableResult
    func closeStretch(at date: Date = Date(), kind: WorkKind, note: String = "") -> WorkSegment? {
        guard let start = stretchStart else { return nil }
        let segment = WorkSegment(id: UUID(), start: start, end: max(date, start), kind: kind, note: note)
        settings.appendWorkSegment(segment)
        stretchStart = nil
        return segment
    }

    // Active work = closed segments + the currently running stretch
    func activeWorkMinutes(on day: Date) -> Int {
        var total = segmentsOn(day: day).reduce(0) { $0 + $1.durationMinutes }
        if let start = stretchStart, DutyManager.workdayKey(for: start) == DutyManager.workdayKey(for: day) {
            total += max(0, Int(Date().timeIntervalSince(start) / 60))
        }
        return total
    }

    // A stretch left running from a previous app run: close it at the last
    // heartbeat instead of counting hours nobody worked.
    func reconcileStretchOnLaunch() {
        removeOverlappingSegments()
        if let start = stretchStart {
            let heartbeat = max(settings.workHeartbeat ?? start, start)
            if Date().timeIntervalSince(heartbeat) > 10 * 60 {
                closeStretch(at: heartbeat, kind: .mixed)
            }
        }
        // On duty but no stretch running (migration / recovery): start counting now
        if stretchStart == nil, isOnDuty, !isOnBreak {
            stretchStart = Date()
        }
    }
}
