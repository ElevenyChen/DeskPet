import Foundation
import ServiceManagement

class SettingsManager {
    static let shared = SettingsManager()

    private let defaults = UserDefaults.standard
    private let remindersKey = "customReminders"
    private let alarmsKey = "customAlarms"

    // In-memory caches for the JSON-backed lists. Timers hit these getters
    // every second (menu bar title, idle checks), and decoding the whole
    // history from UserDefaults each time wastes CPU and churns memory.
    // Main-thread only; setters keep cache and defaults in sync.
    private var remindersCache: [ReminderItem]?
    private var alarmsCache: [AlarmItem]?
    private var focusSessionsCache: [FocusSession]?
    private var breakPeriodsCache: [BreakPeriod]?
    private var workSegmentsCache: [WorkSegment]?
    private var dutyPeriodsCache: [DutyPeriod]?

    var globalMode: GlobalMode {
        get { GlobalMode(rawValue: defaults.integer(forKey: "globalMode")) ?? .normal }
        set { defaults.set(newValue.rawValue, forKey: "globalMode") }
    }

    var soundEnabled: Bool {
        get { defaults.object(forKey: "soundEnabled") as? Bool ?? true }
        set { defaults.set(newValue, forKey: "soundEnabled") }
    }

    var language: AppLanguage {
        get { AppLanguage(rawValue: defaults.integer(forKey: "appLanguage")) ?? .chinese }
        set { defaults.set(newValue.rawValue, forKey: "appLanguage") }
    }

    var alwaysOnTop: Bool {
        get { defaults.object(forKey: "alwaysOnTop") as? Bool ?? true }
        set { defaults.set(newValue, forKey: "alwaysOnTop") }
    }

    var walkingEnabled: Bool {
        get { defaults.object(forKey: "walkingEnabled") as? Bool ?? true }
        set { defaults.set(newValue, forKey: "walkingEnabled") }
    }

    var catScale: Double {
        get {
            let v = defaults.double(forKey: "catScale")
            return v > 0 ? v : 1.0
        }
        set { defaults.set(newValue, forKey: "catScale") }
    }

    // Name of the active sprite skin: "default" = built-in Sprites/, anything
    // else = ~/Library/Application Support/DeskPet/Skins/<name>/
    var skinName: String {
        get {
            let v = defaults.string(forKey: "skinName") ?? ""
            return v.isEmpty ? "default" : v
        }
        set { defaults.set(newValue, forKey: "skinName") }
    }

    var launchAtLogin: Bool {
        get { SMAppService.mainApp.status == .enabled }
        set {
            do {
                if newValue {
                    try SMAppService.mainApp.register()
                } else {
                    try SMAppService.mainApp.unregister()
                }
            } catch {
                print("Launch at login error: \(error)")
            }
        }
    }

    // MARK: - Custom Reminders

    var reminders: [ReminderItem] {
        get {
            if let cached = remindersCache { return cached }
            let items: [ReminderItem]
            if let data = defaults.data(forKey: remindersKey),
               let decoded = try? JSONDecoder().decode([ReminderItem].self, from: data) {
                items = decoded
            } else {
                items = ReminderItem.defaults
            }
            remindersCache = items
            return items
        }
        set {
            remindersCache = newValue
            if let data = try? JSONEncoder().encode(newValue) {
                defaults.set(data, forKey: remindersKey)
            }
        }
    }

    func addReminder(_ item: ReminderItem) {
        var list = reminders
        list.append(item)
        reminders = list
    }

    func updateReminder(_ item: ReminderItem) {
        var list = reminders
        if let idx = list.firstIndex(where: { $0.id == item.id }) {
            list[idx] = item
            reminders = list
        }
    }

    func removeReminder(id: UUID) {
        var list = reminders
        list.removeAll { $0.id == id }
        reminders = list
    }

    func toggleReminder(id: UUID) {
        var list = reminders
        if let idx = list.firstIndex(where: { $0.id == id }) {
            list[idx].enabled.toggle()
            reminders = list
        }
    }

    func effectiveStrength(for strength: ReminderStrength) -> ReminderStrength? {
        switch globalMode {
        case .normal: return strength
        case .quiet: return .soft
        case .superDND: return nil
        }
    }

    // MARK: - Alarms

    var alarms: [AlarmItem] {
        get {
            if let cached = alarmsCache { return cached }
            let items = defaults.data(forKey: alarmsKey)
                .flatMap { try? JSONDecoder().decode([AlarmItem].self, from: $0) } ?? []
            alarmsCache = items
            return items
        }
        set {
            alarmsCache = newValue
            if let data = try? JSONEncoder().encode(newValue) {
                defaults.set(data, forKey: alarmsKey)
            }
        }
    }

    func addAlarm(_ item: AlarmItem) {
        var list = alarms
        list.append(item)
        alarms = list
    }

    func updateAlarm(_ item: AlarmItem) {
        var list = alarms
        if let idx = list.firstIndex(where: { $0.id == item.id }) {
            list[idx] = item
            alarms = list
        }
    }

    func removeAlarm(id: UUID) {
        var list = alarms
        list.removeAll { $0.id == id }
        alarms = list
    }

    func toggleAlarm(id: UUID) {
        var list = alarms
        if let idx = list.firstIndex(where: { $0.id == id }) {
            list[idx].enabled.toggle()
            alarms = list
        }
    }

    func effectiveAlarmStrength(for alarm: AlarmItem) -> ReminderStrength? {
        if globalMode == .superDND { return nil }
        if let override = alarm.strengthOverride { return override }
        return globalMode.strength
    }

    // MARK: - Focus Sessions

    var focusSessions: [FocusSession] {
        get {
            if let cached = focusSessionsCache { return cached }
            let items = defaults.data(forKey: "focusSessions")
                .flatMap { try? JSONDecoder().decode([FocusSession].self, from: $0) } ?? []
            focusSessionsCache = items
            return items
        }
        set {
            focusSessionsCache = newValue
            if let data = try? JSONEncoder().encode(newValue) {
                defaults.set(data, forKey: "focusSessions")
            }
        }
    }

    func appendFocusSession(_ session: FocusSession) {
        var list = focusSessions
        list.append(session)
        focusSessions = list
        exportWorkLog()
    }

    private struct WorkLogExport: Codable {
        let segments: [WorkSegment]
        let deepFocus: [FocusSession]
        let daySummaries: [String: String]
        let periodSummaries: [String: String]
    }

    // Mirror the log to ~/Library/Application Support/DeskPet/worklog.json —
    // outside the repo, so it never gets committed or pushed.
    private func exportWorkLog() {
        let fm = FileManager.default
        guard let base = fm.urls(for: .applicationSupportDirectory, in: .userDomainMask).first else { return }
        let dir = base.appendingPathComponent("DeskPet", isDirectory: true)
        try? fm.createDirectory(at: dir, withIntermediateDirectories: true)
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
        encoder.dateEncodingStrategy = .iso8601
        let export = WorkLogExport(segments: workSegments, deepFocus: focusSessions, daySummaries: daySummaries, periodSummaries: periodSummaries)
        if let data = try? encoder.encode(export) {
            try? data.write(to: dir.appendingPathComponent("worklog.json"))
        }
    }

    var breakPeriods: [BreakPeriod] {
        get {
            if let cached = breakPeriodsCache { return cached }
            let items = defaults.data(forKey: "breakPeriods")
                .flatMap { try? JSONDecoder().decode([BreakPeriod].self, from: $0) } ?? []
            breakPeriodsCache = items
            return items
        }
        set {
            breakPeriodsCache = newValue
            if let data = try? JSONEncoder().encode(newValue) {
                defaults.set(data, forKey: "breakPeriods")
            }
        }
    }

    // Preferred work window: a reference for gentle prompts, never automatic clock-in/out
    var workWindowEnabled: Bool {
        get { defaults.object(forKey: "workWindowEnabled") as? Bool ?? false }
        set { defaults.set(newValue, forKey: "workWindowEnabled") }
    }

    var workWindowStart: Int {  // minutes since midnight
        get { defaults.object(forKey: "workWindowStart") as? Int ?? 570 }
        set { defaults.set(newValue, forKey: "workWindowStart") }
    }

    var workWindowEnd: Int {
        get { defaults.object(forKey: "workWindowEnd") as? Int ?? 1080 }
        set { defaults.set(newValue, forKey: "workWindowEnd") }
    }

    // Updated every minute while a focus session runs; lets a relaunch tell
    // "just restarted mid-session" apart from "stale session from yesterday"
    var focusHeartbeat: Date? {
        get { defaults.object(forKey: "focusHeartbeat") as? Date }
        set {
            if let date = newValue {
                defaults.set(date, forKey: "focusHeartbeat")
            } else {
                defaults.removeObject(forKey: "focusHeartbeat")
            }
        }
    }

    // ── State-first tracking: auto-accumulated work segments ──

    var workSegments: [WorkSegment] {
        get {
            if let cached = workSegmentsCache { return cached }
            let items = defaults.data(forKey: "workSegments")
                .flatMap { try? JSONDecoder().decode([WorkSegment].self, from: $0) } ?? []
            workSegmentsCache = items
            return items
        }
        set {
            workSegmentsCache = newValue
            if let data = try? JSONEncoder().encode(newValue) {
                defaults.set(data, forKey: "workSegments")
            }
        }
    }

    func appendWorkSegment(_ segment: WorkSegment) {
        var list = workSegments
        list.append(segment)
        workSegments = list
        exportWorkLog()
    }

    // Start of the currently-running active stretch (nil = on break / off duty)
    var activeStretchStart: Date? {
        get { defaults.object(forKey: "activeStretchStart") as? Date }
        set {
            if let date = newValue {
                defaults.set(date, forKey: "activeStretchStart")
            } else {
                defaults.removeObject(forKey: "activeStretchStart")
            }
        }
    }

    // What the running stretch was declared as up front (nil = nothing declared)
    var activeBlockKind: WorkKind? {
        get { (defaults.object(forKey: "activeBlockKind") as? Int).flatMap { WorkKind(rawValue: $0) } }
        set {
            if let kind = newValue {
                defaults.set(kind.rawValue, forKey: "activeBlockKind")
            } else {
                defaults.removeObject(forKey: "activeBlockKind")
            }
        }
    }

    var activeBlockNote: String {
        get { defaults.string(forKey: "activeBlockNote") ?? "" }
        set { defaults.set(newValue, forKey: "activeBlockNote") }
    }

    // Updated every ~30s while on duty; lets a relaunch close dangling stretches sanely
    var workHeartbeat: Date? {
        get { defaults.object(forKey: "workHeartbeat") as? Date }
        set {
            if let date = newValue {
                defaults.set(date, forKey: "workHeartbeat")
            } else {
                defaults.removeObject(forKey: "workHeartbeat")
            }
        }
    }

    // One sentence per workday ("yyyy-MM-dd" of the 5am-boundary workday) —
    // the record of what got done, written at clock-out.
    var daySummaries: [String: String] {
        get { defaults.dictionary(forKey: "daySummaries") as? [String: String] ?? [:] }
        set {
            defaults.set(newValue, forKey: "daySummaries")
            exportWorkLog()
        }
    }

    // One sentence per week / month / year, written at wrap-up (or any time
    // while that period is still current). Keys: "W:yyyy-MM-dd" (the week's
    // Monday), "M:yyyy-MM", "Y:yyyy".
    var periodSummaries: [String: String] {
        get { defaults.dictionary(forKey: "periodSummaries") as? [String: String] ?? [:] }
        set {
            defaults.set(newValue, forKey: "periodSummaries")
            exportWorkLog()
        }
    }

    // Last month ("yyyy-MM") / year ("yyyy") that has been wrapped up and frozen.
    var monthWrappedThrough: String? {
        get { defaults.string(forKey: "monthWrappedThrough") }
        set { defaults.set(newValue, forKey: "monthWrappedThrough") }
    }

    var yearWrappedThrough: String? {
        get { defaults.string(forKey: "yearWrappedThrough") }
        set { defaults.set(newValue, forKey: "yearWrappedThrough") }
    }

    // Last workday ("yyyy-MM-dd") whose summary is frozen — set when a weekly
    // recap is accepted; everything up to and including it is read-only.
    var summaryLockedThrough: String? {
        get { defaults.string(forKey: "summaryLockedThrough") }
        set { defaults.set(newValue, forKey: "summaryLockedThrough") }
    }

    var dutyPeriods: [DutyPeriod] {
        get {
            if let cached = dutyPeriodsCache { return cached }
            let items = defaults.data(forKey: "dutyPeriods")
                .flatMap { try? JSONDecoder().decode([DutyPeriod].self, from: $0) } ?? []
            dutyPeriodsCache = items
            return items
        }
        set {
            dutyPeriodsCache = newValue
            if let data = try? JSONEncoder().encode(newValue) {
                defaults.set(data, forKey: "dutyPeriods")
            }
        }
    }

    var activeFocusSession: FocusSession? {
        get {
            guard let data = defaults.data(forKey: "activeFocusSession"),
                  let item = try? JSONDecoder().decode(FocusSession.self, from: data) else {
                return nil
            }
            return item
        }
        set {
            if let session = newValue, let data = try? JSONEncoder().encode(session) {
                defaults.set(data, forKey: "activeFocusSession")
            } else {
                defaults.removeObject(forKey: "activeFocusSession")
            }
        }
    }
}
