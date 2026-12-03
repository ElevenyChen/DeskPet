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

    // MARK: - Day summary (今日一句)

    private static let summaryKeyFormatter: DateFormatter = {
        let f = DateFormatter()
        f.locale = Locale(identifier: "en_US_POSIX")
        f.dateFormat = "yyyy-MM-dd"
        return f
    }()

    func summary(on day: Date) -> String {
        settings.daySummaries[DutyManager.summaryKeyFormatter.string(from: DutyManager.workdayKey(for: day))] ?? ""
    }

    @discardableResult
    func setSummary(_ text: String, on day: Date) -> Bool {
        guard !isSummaryLocked(day) else { return false }
        let key = DutyManager.summaryKeyFormatter.string(from: DutyManager.workdayKey(for: day))
        let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
        var all = settings.daySummaries
        guard (all[key] ?? "") != trimmed else { return true }
        all[key] = trimmed.isEmpty ? nil : trimmed
        settings.daySummaries = all
        return true
    }

    // Weeks run Monday → Sunday on the 5am workday boundary, whatever the
    // system locale says (en_CN would start them on Sunday).
    static func weekInterval(containing date: Date) -> DateInterval {
        var cal = Calendar.current
        cal.firstWeekday = 2
        let cutoff = TimeInterval(dayCutoffHour * 3600)
        guard let week = cal.dateInterval(of: .weekOfYear, for: date.addingTimeInterval(-cutoff)) else {
            return workdayInterval(containing: date)
        }
        return DateInterval(start: week.start.addingTimeInterval(cutoff), end: week.end.addingTimeInterval(cutoff))
    }

    // The summary API takes "any moment inside the workday" and runs it through
    // workdayKey. A bare key (00:00) is NOT inside its own workday — it's before
    // the 5am cutoff, so it maps to the day before. Day lists therefore hand out
    // noon of each workday.
    static func noon(ofWorkday key: Date) -> Date { key.addingTimeInterval(12 * 3600) }

    /// Noon of every workday in a 5am-shifted interval, oldest first.
    static func workdays(in interval: DateInterval) -> [Date] {
        var days: [Date] = []
        var day = workdayKey(for: interval.start)
        let last = workdayKey(for: interval.end.addingTimeInterval(-1))
        while day <= last {
            days.append(noon(ofWorkday: day))
            guard let next = Calendar.current.date(byAdding: .day, value: 1, to: day) else { break }
            day = next
        }
        return days
    }

    // MARK: Summary lock (周回顾后定稿)

    var summaryLockedThrough: Date? {
        settings.summaryLockedThrough.flatMap { DutyManager.summaryKeyFormatter.date(from: $0) }
    }

    func isSummaryLocked(_ day: Date) -> Bool {
        guard let locked = summaryLockedThrough else { return false }
        return DutyManager.workdayKey(for: day) <= locked
    }

    func lockSummaries(through day: Date) {
        let key = DutyManager.workdayKey(for: day)
        if let locked = summaryLockedThrough, locked >= key { return }
        settings.summaryLockedThrough = DutyManager.summaryKeyFormatter.string(from: key)
    }

    /// Days (noon of each workday) whose summary can still be written or changed, newest first:
    /// everything after the last accepted weekly recap, capped at two weeks back.
    func editableSummaryDays(now: Date = Date()) -> [Date] {
        let today = DutyManager.workdayKey(for: now)
        var days: [Date] = []
        for back in 0..<14 {
            guard let key = Calendar.current.date(byAdding: .day, value: -back, to: today) else { break }
            let day = DutyManager.noon(ofWorkday: key)
            if isSummaryLocked(day) { break }
            days.append(day)
        }
        return days
    }

    /// Last week (Mon–Sun), if its recap hasn't been accepted yet.
    func pendingRecapWeek(now: Date = Date()) -> DateInterval? {
        let thisWeek = DutyManager.weekInterval(containing: now)
        let lastWeek = DutyManager.weekInterval(containing: thisWeek.start.addingTimeInterval(-3600))
        guard let lastDay = DutyManager.workdays(in: lastWeek).last else { return nil }
        return isSummaryLocked(lastDay) ? nil : lastWeek
    }

    // MARK: Week / month / year lines (逐级打包)

    enum SummaryLevel { case week, month, year }

    /// The Monday (workday key) of the week containing `date`.
    static func weekMonday(containing date: Date) -> Date {
        workdayKey(for: weekInterval(containing: date).start.addingTimeInterval(3600))
    }

    private static func monthKey(_ date: Date) -> String {
        let c = Calendar.current.dateComponents([.year, .month], from: workdayKey(for: date))
        return String(format: "%04d-%02d", c.year ?? 0, c.month ?? 0)
    }

    private static func yearKey(_ date: Date) -> String {
        String(format: "%04d", Calendar.current.component(.year, from: workdayKey(for: date)))
    }

    private static func periodKey(_ level: SummaryLevel, containing date: Date) -> String {
        switch level {
        case .week: return "W:" + summaryKeyFormatter.string(from: weekMonday(containing: date))
        case .month: return "M:" + monthKey(date)
        case .year: return "Y:" + yearKey(date)
        }
    }

    func periodSummary(_ level: SummaryLevel, containing date: Date) -> String {
        settings.periodSummaries[DutyManager.periodKey(level, containing: date)] ?? ""
    }

    /// A period is wrapped once its wrap-up has been accepted; its line is final.
    func isPeriodWrapped(_ level: SummaryLevel, containing date: Date) -> Bool {
        switch level {
        case .week:
            let sunday = DutyManager.weekInterval(containing: date).end.addingTimeInterval(-3600)
            return isSummaryLocked(sunday)
        case .month:
            return settings.monthWrappedThrough.map { $0 >= DutyManager.monthKey(date) } ?? false
        case .year:
            return settings.yearWrappedThrough.map { $0 >= DutyManager.yearKey(date) } ?? false
        }
    }

    @discardableResult
    func setPeriodSummary(_ text: String, _ level: SummaryLevel, containing date: Date) -> Bool {
        guard !isPeriodWrapped(level, containing: date) else { return false }
        let key = DutyManager.periodKey(level, containing: date)
        let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
        var all = settings.periodSummaries
        guard (all[key] ?? "") != trimmed else { return true }
        all[key] = trimmed.isEmpty ? nil : trimmed
        settings.periodSummaries = all
        return true
    }

    func markWrapped(_ level: SummaryLevel, containing date: Date) {
        switch level {
        case .week:
            lockSummaries(through: DutyManager.weekInterval(containing: date).end.addingTimeInterval(-3600))
        case .month:
            let key = DutyManager.monthKey(date)
            if (settings.monthWrappedThrough ?? "") < key { settings.monthWrappedThrough = key }
        case .year:
            let key = DutyManager.yearKey(date)
            if (settings.yearWrappedThrough ?? "") < key { settings.yearWrappedThrough = key }
        }
    }

    /// Week lines belonging to the month of `date`, oldest first. A week belongs
    /// to the month its Sunday falls in, so by the 1st every week of the month
    /// that just ended is complete.
    func weekSummaries(inMonthOf date: Date) -> [(monday: Date, text: String)] {
        let month = DutyManager.monthKey(date)
        return settings.periodSummaries.compactMap { key, text -> (monday: Date, text: String)? in
            guard key.hasPrefix("W:"),
                  let monday = DutyManager.summaryKeyFormatter.date(from: String(key.dropFirst(2))),
                  let sunday = Calendar.current.date(byAdding: .day, value: 6, to: monday),
                  DutyManager.monthKey(DutyManager.noon(ofWorkday: sunday)) == month else { return nil }
            return (monday, text)
        }.sorted { $0.monday < $1.monday }
    }

    /// Month lines of the year of `date`, as (month number, text), oldest first.
    func monthSummaries(inYearOf date: Date) -> [(month: Int, text: String)] {
        let prefix = "M:" + DutyManager.yearKey(date) + "-"
        return settings.periodSummaries.compactMap { key, text -> (month: Int, text: String)? in
            guard key.hasPrefix(prefix), let m = Int(key.dropFirst(prefix.count)) else { return nil }
            return (m, text)
        }.sorted { $0.month < $1.month }
    }

    /// A moment inside last month / last year if that period still awaits its wrap-up.
    func pendingWrap(_ level: SummaryLevel, now: Date = Date()) -> Date? {
        let today = DutyManager.noon(ofWorkday: DutyManager.workdayKey(for: now))
        let component: Calendar.Component = level == .year ? .year : .month
        guard level != .week, let prev = Calendar.current.date(byAdding: component, value: -1, to: today) else { return nil }
        return isPeriodWrapped(level, containing: prev) ? nil : prev
    }

    /// Summaries whose workday falls in `interval` (a 5am-shifted interval), oldest first.
    func summaries(in interval: DateInterval) -> [(day: Date, text: String)] {
        let cutoff = TimeInterval(DutyManager.dayCutoffHour * 3600)
        return settings.daySummaries.compactMap { key, text -> (day: Date, text: String)? in
            guard let day = DutyManager.summaryKeyFormatter.date(from: key) else { return nil }
            let probe = day.addingTimeInterval(cutoff)
            return probe >= interval.start && probe < interval.end ? (day, text) : nil
        }.sorted { $0.day < $1.day }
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
        closeStretch(at: date)  // safety net; callers label first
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
            closeStretch(at: date)
        } else {
            stretchStart = nil
            setBlock(kind: nil)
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
                    segs.append(WorkSegment(id: UUID(), start: start, end: out, kind: blockKind ?? .mixed, note: blockNote, plannedKind: blockKind))
                }
                stretchStart = nil
            }
            setBlock(kind: nil)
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
        closeStretch(at: date)  // safety net; callers label first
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

    // The block: what the running stretch was declared as up front
    var blockKind: WorkKind? {
        get { settings.activeBlockKind }
        set { settings.activeBlockKind = newValue }
    }

    var blockNote: String {
        get { settings.activeBlockNote }
        set { settings.activeBlockNote = newValue }
    }

    func setBlock(kind: WorkKind?, note: String = "") {
        blockKind = kind
        blockNote = note
    }

    // kind/note default to what the block was declared as. The block ends with
    // the stretch unless `keepBlock` (an interruption, not a decision to stop).
    @discardableResult
    func closeStretch(at date: Date = Date(), kind: WorkKind? = nil, note: String? = nil, keepBlock: Bool = false) -> WorkSegment? {
        let planned = blockKind
        let plannedNote = blockNote
        if !keepBlock { setBlock(kind: nil) }
        guard let start = stretchStart else { return nil }
        let segment = WorkSegment(id: UUID(), start: start, end: max(date, start),
                                  kind: kind ?? planned ?? .mixed, note: note ?? plannedNote, plannedKind: planned)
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
                closeStretch(at: heartbeat)
            }
        }
        // On duty but no stretch running (migration / recovery): start counting now
        if stretchStart == nil, isOnDuty, !isOnBreak {
            stretchStart = Date()
        }
    }
}
