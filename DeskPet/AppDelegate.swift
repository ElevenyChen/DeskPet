import Cocoa

class AppDelegate: NSObject, NSApplicationDelegate {
    private var statusItem: NSStatusItem!
    private var catWindow: NSWindow!
    private var catTextField: NSTextField!
    private var catImageView: MouseTransparentImageView!
    private var usingPNG = false
    private let reminderManager = ReminderManager.shared
    private let alarmManager = AlarmManager.shared
    private let settings = SettingsManager.shared

    private var catState: CatState = .idle
    private var frameIndex = 0
    private var currentSpriteGroup: String?
    // Skin-defined extra action while catState == .custom (see CatFrames.extraActions)
    private var currentCustomAction: CatFrames.ExtraAction?
    private var customActionEndsAt: Date?
    // State a finished extra hands over to (.sleeping after a before_sleep transition)
    private var customActionNextState: CatState = .idle
    // lying_down group she was in when she started falling asleep
    private var sleepPoseHint: String?
    // How many behavior ticks the current idle / lying / sleeping spell
    // lasts; rolled once per spell (restTicks), cleared on every state change
    private var restLimit: Int?
    // Last two idle-time activities, skipped on the next pick for variety
    private var recentActivities: [String] = []
    private var currentActionName: String? { currentCustomAction?.name }
    private var zzzLabel: NSTextField!
    private var zzzTimer: Timer?
    private var exclamationLabel: NSTextField!
    private var animTimer: Timer?
    private var walkTimer: Timer?
    private var idleCounter = 0
    var isReminding = false
    var isAttacking: Bool { catState == .attacking }

    private var pawPrintWindows: [NSWindow] = []
    private var overlayWindow: NSWindow?
    private var originalCatWindowFrame: NSRect?
    private var activeHardReminderItem: ReminderItem?
    private var activeHardAlarmItem: AlarmItem?
    private var scaleTimer: Timer?
    private var walkAnimTimer: Timer?
    private var stateBeforeDrag: CatState?
    private var customSounds: [NSSound] = []
    // Sounds/<action>/ pools, loaded the first time that extra action plays
    private var actionSounds: [String: [NSSound]] = [:]
    private var clickCount = 0
    private var attackThreshold = Int.random(in: 5...15)
    private var playWiggleTimer: Timer?
    private var isRushing = false
    private let focusManager = FocusManager.shared
    private var focusStatusTimer: Timer?
    private var hardReminderShowsSnooze = true
    var isFocusOverlay = false
    private var idleCheckTimer: Timer?
    private var idleCandidateStart: Date?
    private var idleLongPromptShown = false
    private var idlePromptActive = false
    private var summaryEditorDays: [Date] = []
    private var summaryEditorDrafts: [Int: String] = [:]
    private var summaryEditorIndex = 0
    private weak var summaryEditorField: NSTextField?
    private var weeklyRecapDeferredAt: Date?
    private weak var statsEditButton: NSButton?
    private weak var statsDaysButton: NSButton?
    private var lastBreakNudgeAt: Date?
    private var hardReminderButtonTitle: String?
    private var pendingOverlayItem: ReminderItem?
    private var pendingOverlayScreen: NSScreen?
    private weak var skinSubmenu: NSMenu?
    private weak var dutyStatusMenuItem: NSMenuItem?
    private weak var dutyTodayMenuItem: NSMenuItem?
    private var workWindowTimer: Timer?
    private var promptedWindowStartDay: Date?
    private var promptedWindowEndDay: Date?
    private var statsWindow: NSWindow?
    private var statsTextView: NSTextView?
    private var statsSegment: NSSegmentedControl?
    private var focusHUDWindow: NSWindow?
    private var focusHUDLabel: NSTextField?
    private var focusHUDTimer: Timer?

    func applicationDidFinishLaunching(_ notification: Notification) {
        setupMenuBar()
        setupCatWindow()
        // Keep the focus HUD glued to the cat on every kind of movement
        // (walking, wiggle, rush, drag, reminder scale-up)
        NotificationCenter.default.addObserver(forName: NSWindow.didMoveNotification, object: catWindow, queue: .main) { [weak self] _ in
            self?.repositionFocusHUD()
            self?.layoutSoftBubbles()
        }
        NotificationCenter.default.addObserver(forName: NSWindow.didResizeNotification, object: catWindow, queue: .main) { [weak self] _ in
            self?.repositionFocusHUD()
            self?.layoutSoftBubbles()
        }
        reminderManager.delegate = self
        reminderManager.start()
        alarmManager.delegate = self
        alarmManager.start()
        focusManager.delegate = self
        focusManager.restoreOnLaunch()
        updateFocusMenuBar()
        focusStatusTimer = commonTimer(1, repeats: true) { [weak self] _ in
            self?.updateFocusMenuBar()
        }
        workWindowTimer = commonTimer(60, repeats: true) { [weak self] _ in
            self?.checkWorkWindow()
        }
        DutyManager.shared.reconcileStretchOnLaunch()
        DispatchQueue.main.asyncAfter(deadline: .now() + 1.5) { [weak self] in
            self?.checkStaleDutyOnLaunch()
        }
        idleCheckTimer = commonTimer(30, repeats: true) { [weak self] _ in
            self?.checkIdleState()
            self?.checkWrapUps()
        }
        if focusManager.currentSession != nil {
            showFocusHUD()
        }
        startBehaviorLoop()
        customSounds = CatFrames.loadCustomSounds()
        if let customIcon = CatFrames.builtinIcon() {
            NSApp.applicationIconImage = customIcon
        }
    }

    // MARK: - Menu Bar

    private func setupMenuBar() {
        statusItem = NSStatusBar.system.statusItem(withLength: NSStatusItem.variableLength)
        guard let button = statusItem.button else { return }
        if let icon = CatFrames.customIcon() ?? NSImage(named: "AppIcon") {
            icon.size = NSSize(width: 18, height: 18)
            button.image = icon
        } else {
            button.title = "🐱"
        }
        button.imagePosition = .imageLeft
        button.font = NSFont.monospacedDigitSystemFont(ofSize: 12, weight: .regular)
        statusItem.menu = buildMenu()
    }

    private var L: AppLanguage { settings.language }

    // Timers registered in .common mode keep firing while modal dialogs
    // (NSAlert.runModal) or menu tracking are active — otherwise every
    // animation freezes whenever a dialog is open.
    // Menu-bar apps aren't the active app, so a bare runModal can appear
    // behind other windows — activate and float every dialog.
    @discardableResult
    private func runAlertFront(_ alert: NSAlert) -> NSApplication.ModalResponse {
        NSApp.activate(ignoringOtherApps: true)
        alert.window.level = .floating
        return alert.runModal()
    }

    @discardableResult
    private func commonTimer(_ interval: TimeInterval, repeats: Bool, block: @escaping (Timer) -> Void) -> Timer {
        let timer = Timer.scheduledTimer(withTimeInterval: interval, repeats: repeats, block: block)
        RunLoop.main.add(timer, forMode: .common)
        return timer
    }

    private func buildMenu() -> NSMenu {
        let menu = NSMenu()
        menu.delegate = self
        let en = L == .english

        // ── Work state (state-first: clock in → tracking runs by itself) ──
        let duty = DutyManager.shared
        let dutyStatus = NSMenuItem(title: dutyStatusLine(), action: nil, keyEquivalent: "")
        dutyStatus.isEnabled = false
        menu.addItem(dutyStatus)
        dutyStatusMenuItem = dutyStatus
        let todayItem = NSMenuItem(title: todayWorkLine(), action: nil, keyEquivalent: "")
        todayItem.isEnabled = false
        menu.addItem(todayItem)
        dutyTodayMenuItem = todayItem
        menu.addItem(.separator())

        if duty.isOnDuty {
            if duty.isOnBreak {
                let backItem = NSMenuItem(title: "", action: #selector(endBreakFromMenu), keyEquivalent: "")
                backItem.attributedTitle = highlightedTitle(en ? "▶ Resume Working" : "▶ 回来继续工作")
                backItem.target = self
                menu.addItem(backItem)
            } else {
                let breakItem = NSMenuItem(title: en ? "☕️ Break (stepping away)" : "☕️ 休息 / 暂时离开", action: #selector(startBreakFromMenu), keyEquivalent: "")
                breakItem.target = self
                menu.addItem(breakItem)
                let switchItem = NSMenuItem(title: en ? "🔀 Switch Block..." : "🔀 切换区块...", action: #selector(switchBlockFromMenu), keyEquivalent: "")
                switchItem.target = self
                menu.addItem(switchItem)
                if focusManager.currentSession != nil {
                    let endFocus = NSMenuItem(title: en ? "🎯 End Deep Focus" : "🎯 结束 Deep Focus", action: #selector(endFocusFromMenu), keyEquivalent: "")
                    endFocus.target = self
                    menu.addItem(endFocus)
                } else {
                    let deepItem = NSMenuItem(title: en ? "🎯 Deep Focus..." : "🎯 Deep Focus（专注冲刺）...", action: #selector(openDeepFocus), keyEquivalent: "")
                    deepItem.target = self
                    menu.addItem(deepItem)
                }
            }
            let clockOutItem = NSMenuItem(title: "", action: #selector(clockOutFromMenu), keyEquivalent: "")
            clockOutItem.attributedTitle = highlightedTitle(en ? "⏹ Clock Out..." : "⏹ 下班打卡...")
            clockOutItem.target = self
            menu.addItem(clockOutItem)
        } else {
            let clockInItem = NSMenuItem(title: "", action: #selector(clockInFromMenu), keyEquivalent: "")
            clockInItem.attributedTitle = highlightedTitle(en ? "▶ Clock In (workday starts)" : "▶ 上班打卡（自动开始计时）")
            clockInItem.target = self
            menu.addItem(clockInItem)
        }
        let backfillItem = NSMenuItem(title: en ? "✍️ Backfill Punch..." : "✍️ 补打卡...", action: #selector(backfillPunchDialog), keyEquivalent: "")
        backfillItem.target = self
        menu.addItem(backfillItem)
        let summaryItem = NSMenuItem(title: en ? "📝 Today in One Line..." : "📝 今日一句...", action: #selector(editDaySummary), keyEquivalent: "")
        summaryItem.target = self
        menu.addItem(summaryItem)
        let statsItem = NSMenuItem(title: en ? "Work Stats..." : "工作统计...", action: #selector(openWorkStats), keyEquivalent: "")
        statsItem.target = self
        menu.addItem(statsItem)
        menu.addItem(.separator())

        let showHide = NSMenuItem(title: en ? "Show / Hide Cat" : "显示 / 隐藏猫咪", action: #selector(toggleCat), keyEquivalent: "")
        showHide.target = self
        menu.addItem(showHide)
        menu.addItem(.separator())

        let modeMenu = NSMenu()
        let modeItem = NSMenuItem(title: en ? "Mode" : "当前模式", action: nil, keyEquivalent: "")
        modeItem.submenu = modeMenu
        for mode in GlobalMode.allCases {
            let item = NSMenuItem(title: mode.displayName(lang: L), action: #selector(setMode(_:)), keyEquivalent: "")
            item.target = self
            item.tag = mode.rawValue
            item.state = settings.globalMode == mode ? .on : .off
            modeMenu.addItem(item)
        }
        menu.addItem(modeItem)
        menu.addItem(.separator())


        let reminderItem = NSMenuItem(title: en ? "Reminders" : "提醒", action: nil, keyEquivalent: "")
        let reminderMenu = NSMenu()
        reminderItem.submenu = reminderMenu
        for (index, item) in settings.reminders.enumerated() {
            let label = en ? "\(item.name) (\(item.intervalMinutes) min)" : "\(item.name)（\(item.intervalMinutes)分钟）"
            let mi = NSMenuItem(title: label, action: #selector(toggleReminderItem(_:)), keyEquivalent: "")
            mi.target = self
            mi.tag = index
            mi.state = item.enabled ? .on : .off
            reminderMenu.addItem(mi)
        }
        reminderMenu.addItem(.separator())
        let editItem = NSMenuItem(title: en ? "Edit Reminders..." : "编辑提醒...", action: #selector(openEditReminders), keyEquivalent: "")
        editItem.target = self
        reminderMenu.addItem(editItem)
        let addItem = NSMenuItem(title: en ? "Add Reminder..." : "添加提醒...", action: #selector(openAddReminder), keyEquivalent: "")
        addItem.target = self
        reminderMenu.addItem(addItem)
        menu.addItem(reminderItem)
        menu.addItem(.separator())

        let alarmItem = NSMenuItem(title: en ? "Alarms" : "闹钟", action: nil, keyEquivalent: "")
        let alarmMenu = NSMenu()
        alarmItem.submenu = alarmMenu
        for (index, alarm) in settings.alarms.enumerated() {
            let strengthLabel: String
            if let s = alarm.strengthOverride {
                strengthLabel = s == .hard ? (en ? "strong" : "强") : (en ? "soft" : "软")
            } else {
                strengthLabel = en ? "system" : "跟随系统"
            }
            let repeatLabel = ", " + alarm.weekdaysLabel(lang: L)
            let label = "\(alarm.name) \(alarm.timeString) [\(strengthLabel)\(repeatLabel)]"
            let mi = NSMenuItem(title: label, action: #selector(toggleAlarmItem(_:)), keyEquivalent: "")
            mi.target = self
            mi.tag = index
            mi.state = alarm.enabled ? .on : .off
            alarmMenu.addItem(mi)
        }
        alarmMenu.addItem(.separator())
        let editAlarmItem = NSMenuItem(title: en ? "Edit Alarms..." : "编辑闹钟...", action: #selector(openEditAlarms), keyEquivalent: "")
        editAlarmItem.target = self
        alarmMenu.addItem(editAlarmItem)
        let addAlarmItem = NSMenuItem(title: en ? "Add Alarm..." : "添加闹钟...", action: #selector(openAddAlarm), keyEquivalent: "")
        addAlarmItem.target = self
        alarmMenu.addItem(addAlarmItem)
        menu.addItem(alarmItem)
        menu.addItem(.separator())

        let alwaysOnTopItem = NSMenuItem(title: en ? "Always on Top" : "始终置顶", action: #selector(toggleAlwaysOnTop), keyEquivalent: "")
        alwaysOnTopItem.target = self
        alwaysOnTopItem.state = settings.alwaysOnTop ? .on : .off
        menu.addItem(alwaysOnTopItem)

        let walkItem = NSMenuItem(title: en ? "Allow Walking" : "允许走动", action: #selector(toggleWalking), keyEquivalent: "")
        walkItem.target = self
        walkItem.state = settings.walkingEnabled ? .on : .off
        menu.addItem(walkItem)

        let soundItem = NSMenuItem(title: en ? "Cat Sound" : "猫叫声音", action: #selector(toggleSound), keyEquivalent: "")
        soundItem.target = self
        soundItem.state = settings.soundEnabled ? .on : .off
        menu.addItem(soundItem)

        let loginItem = NSMenuItem(title: en ? "Launch at Login" : "开机自启动", action: #selector(toggleLaunchAtLogin), keyEquivalent: "")
        loginItem.target = self
        loginItem.state = settings.launchAtLogin ? .on : .off
        menu.addItem(loginItem)
        let windowItem = NSMenuItem(title: en ? "Preferred Work Window..." : "设置工作时间窗...", action: #selector(openWorkWindowSettings), keyEquivalent: "")
        windowItem.target = self
        menu.addItem(windowItem)
        menu.addItem(.separator())

        let scaleLabel = NSMenuItem(title: en ? "Cat Size" : "猫咪大小", action: nil, keyEquivalent: "")
        scaleLabel.isEnabled = false
        menu.addItem(scaleLabel)
        let sliderItem = NSMenuItem()
        let sliderView = NSView(frame: NSRect(x: 0, y: 0, width: 200, height: 30))
        let slider = NSSlider(frame: NSRect(x: 20, y: 5, width: 160, height: 20))
        slider.minValue = 0.5
        slider.maxValue = 3.0
        slider.doubleValue = settings.catScale
        slider.target = self
        slider.action = #selector(catScaleChanged(_:))
        slider.isContinuous = true
        slider.trackFillColor = .controlAccentColor
        sliderView.addSubview(slider)
        sliderItem.view = sliderView
        menu.addItem(sliderItem)

        let skinMenu = NSMenu()
        skinMenu.delegate = self
        let skinItem = NSMenuItem(title: en ? "Skin" : "皮肤", action: nil, keyEquivalent: "")
        skinItem.submenu = skinMenu
        populateSkinMenu(skinMenu)
        menu.addItem(skinItem)
        skinSubmenu = skinMenu
        menu.addItem(.separator())

        let langMenu = NSMenu()
        let langItem = NSMenuItem(title: en ? "Language" : "语言", action: nil, keyEquivalent: "")
        langItem.submenu = langMenu
        for lang in AppLanguage.allCases {
            let item = NSMenuItem(title: lang.displayName, action: #selector(setLanguage(_:)), keyEquivalent: "")
            item.target = self
            item.tag = lang.rawValue
            item.state = settings.language == lang ? .on : .off
            langMenu.addItem(item)
        }
        menu.addItem(langItem)
        menu.addItem(.separator())



        let testMenu = NSMenu()
        let testItem = NSMenuItem(title: en ? "Test" : "测试", action: nil, keyEquivalent: "")
        testItem.submenu = testMenu
        let testSoft = NSMenuItem(title: en ? "Test Soft Reminder" : "测试软提醒", action: #selector(testSoftReminder), keyEquivalent: "")
        testSoft.target = self
        testMenu.addItem(testSoft)
        let testHard = NSMenuItem(title: en ? "Test Strong Reminder" : "测试强提醒", action: #selector(testHardReminder), keyEquivalent: "")
        testHard.target = self
        testMenu.addItem(testHard)
        menu.addItem(testItem)
        menu.addItem(.separator())

        let quit = NSMenuItem(title: en ? "Quit" : "退出", action: #selector(quitApp), keyEquivalent: "q")
        quit.target = self
        menu.addItem(quit)

        return menu
    }

    private func refreshMenu() {
        statusItem.menu = buildMenu()
    }

    // MARK: - Cat Window

    private let defaultCatWindowSize = CGSize(width: 160, height: 110)
    private var catWindowSize = CGSize(width: 160, height: 110)

    private func setupCatWindow() {
        guard let screen = NSScreen.main else { return }
        // Start inside the same roaming margins the walk targets use, so the
        // cat never boots up parked in a corner or at a screen seam
        let vis = screen.visibleFrame
        let marginX = max(60, vis.width * 0.1)
        let marginY = max(40, vis.height * 0.1)
        let origin = NSPoint(
            x: vis.maxX - marginX - catWindowSize.width,
            y: vis.minY + marginY
        )

        catWindow = CatWindow(
            contentRect: NSRect(origin: origin, size: catWindowSize),
            styleMask: .borderless,
            backing: .buffered,
            defer: false
        )
        catWindow.isOpaque = false
        catWindow.backgroundColor = NSColor.white.withAlphaComponent(0.001)
        catWindow.level = settings.alwaysOnTop ? .floating : .normal
        catWindow.hasShadow = false
        catWindow.isMovableByWindowBackground = false
        catWindow.acceptsMouseMovedEvents = true
        catWindow.ignoresMouseEvents = false
        catWindow.collectionBehavior = [.canJoinAllSpaces, .stationary]

        let contentView = DraggableCatView(frame: NSRect(origin: .zero, size: catWindowSize))
        contentView.wantsLayer = true
        contentView.layer?.backgroundColor = NSColor.white.withAlphaComponent(0.001).cgColor
        contentView.appDelegate = self

        catTextField = MouseTransparentTextField(labelWithString: CatFrames.idle[0])
        catTextField.font = NSFont.monospacedSystemFont(ofSize: 14, weight: .regular)
        catTextField.textColor = .white
        catTextField.backgroundColor = .clear
        catTextField.drawsBackground = false
        catTextField.isBezeled = false
        catTextField.isEditable = false
        catTextField.isSelectable = false
        catTextField.maximumNumberOfLines = 0
        catTextField.frame = NSRect(x: 5, y: 5, width: 150, height: 100)
        catTextField.wantsLayer = true
        catTextField.layer?.shadowColor = NSColor.black.cgColor
        catTextField.layer?.shadowOffset = CGSize(width: 1, height: -1)
        catTextField.layer?.shadowRadius = 2
        catTextField.layer?.shadowOpacity = 0.8
        contentView.addSubview(catTextField)

        catImageView = MouseTransparentImageView(frame: NSRect(x: 5, y: 5, width: 150, height: 100))
        catImageView.imageScaling = .scaleProportionallyUpOrDown
        catImageView.isHidden = true
        contentView.addSubview(catImageView)

        zzzLabel = MouseTransparentTextField(labelWithString: "z")
        zzzLabel.font = NSFont.systemFont(ofSize: 18, weight: .bold)
        zzzLabel.textColor = .white
        zzzLabel.backgroundColor = .clear
        zzzLabel.drawsBackground = false
        zzzLabel.isBezeled = false
        zzzLabel.isEditable = false
        zzzLabel.isSelectable = false
        zzzLabel.wantsLayer = true
        zzzLabel.layer?.shadowColor = NSColor.black.cgColor
        zzzLabel.layer?.shadowOffset = CGSize(width: 1, height: -1)
        zzzLabel.layer?.shadowRadius = 2
        zzzLabel.layer?.shadowOpacity = 0.8
        zzzLabel.alphaValue = 0
        zzzLabel.frame = NSRect(x: 5, y: 80, width: 50, height: 25)
        contentView.addSubview(zzzLabel)

        exclamationLabel = MouseTransparentTextField(labelWithString: "!")
        exclamationLabel.font = NSFont.systemFont(ofSize: 24, weight: .heavy)
        exclamationLabel.textColor = .systemYellow
        exclamationLabel.backgroundColor = .clear
        exclamationLabel.drawsBackground = false
        exclamationLabel.isBezeled = false
        exclamationLabel.isEditable = false
        exclamationLabel.isSelectable = false
        exclamationLabel.wantsLayer = true
        exclamationLabel.layer?.shadowColor = NSColor.black.cgColor
        exclamationLabel.layer?.shadowOffset = CGSize(width: 1, height: -1)
        exclamationLabel.layer?.shadowRadius = 2
        exclamationLabel.layer?.shadowOpacity = 0.8
        exclamationLabel.alphaValue = 0
        exclamationLabel.frame = NSRect(x: 5, y: 80, width: 30, height: 30)
        contentView.addSubview(exclamationLabel)

        catWindow.contentView = contentView
        catWindow.orderFrontRegardless()

        checkForPNGSprites()
        catImageView.pixelArtOverride = CatFrames.pixelArtOverride()
        startFrameAnimation()
    }

    private func checkForPNGSprites() {
        currentSpriteGroup = CatFrames.randomGroup(for: .idle, action: currentActionName)
        if let frames = CatFrames.pngFrames(for: .idle, group: currentSpriteGroup, action: currentActionName), !frames.isEmpty {
            usingPNG = true
            catTextField.isHidden = true
            catImageView.isHidden = false
            catImageView.image = frames[0]
            resizeCatWindow(for: frames[0])
        }
    }

    private func resizeCatWindow(for image: NSImage) {
        let imgSize = image.size
        guard imgSize.width > 0, imgSize.height > 0 else { return }
        let scale = CGFloat(settings.catScale) * CatFrames.skinScale()
        let baseW: CGFloat = 160
        let baseH: CGFloat = 160
        let aspect = imgSize.width / imgSize.height
        var w: CGFloat
        var h: CGFloat
        if aspect >= 1 {
            w = baseW * scale
            h = w / aspect
        } else {
            h = baseH * scale
            w = h * aspect
        }
        let padding: CGFloat = 10
        catWindowSize = CGSize(width: w + padding, height: h + padding)
        let frame = catWindow.frame
        let newFrame = NSRect(
            x: frame.origin.x,
            y: frame.origin.y - (catWindowSize.height - frame.height),
            width: catWindowSize.width,
            height: catWindowSize.height
        )
        catWindow.setFrame(newFrame, display: true)
        catWindow.contentView?.frame = NSRect(origin: .zero, size: catWindowSize)
        let inset: CGFloat = 5
        let contentRect = NSRect(x: inset, y: inset, width: catWindowSize.width - inset * 2, height: catWindowSize.height - inset * 2)
        catTextField.frame = contentRect
        catImageView.frame = contentRect
    }

    // MARK: - Frame Animation

    private func startFrameAnimation() {
        animTimer?.invalidate()
        frameIndex = 0
        var interval: TimeInterval
        switch catState {
        case .sleeping: interval = 0.8
        case .lyingDown: interval = 1.0
        case .walkingLeft, .walkingRight: interval = isRushing ? 0.1 : 0.25
        case .reminder: interval = 0.4
        case .dragged: interval = 0.3
        case .clicked: interval = 0.4
        case .attacking: interval = 0.2
        case .custom: interval = currentCustomAction?.frameInterval ?? 0.5
        default: interval = 0.6
        }
        // A skin may run its own frame rate for a core state (skin.json "states")
        if usingPNG, catState != .custom, !(isRushing && (catState == .walkingLeft || catState == .walkingRight)),
           let skinInterval = CatFrames.frameInterval(for: catState) {
            interval = skinInterval
        }

        animTimer = commonTimer(interval, repeats: true) { [weak self] timer in
            guard let self = self else { timer.invalidate(); return }
            if self.usingPNG, let pf = CatFrames.pngFrames(for: self.catState, group: self.currentSpriteGroup, action: self.currentActionName), !pf.isEmpty {
                let nextFrame = self.frameIndex + 1
                if self.catState == .attacking && nextFrame >= pf.count {
                    timer.invalidate()
                    self.animTimer = nil
                    self.idleCounter = 0
                    self.setCatState(.idle)
                    return
                }
                // Play-once extras (transitions) end on their last frame
                if self.catState == .custom, self.currentCustomAction?.loop == false, nextFrame >= pf.count {
                    self.finishCustomAction()
                    return
                }
                self.frameIndex = nextFrame % pf.count
                self.catImageView.image = pf[self.frameIndex]
            } else {
                let frames = CatFrames.frames(for: self.catState)
                let nextFrame = self.frameIndex + 1
                if self.catState == .attacking && nextFrame >= frames.count {
                    timer.invalidate()
                    self.animTimer = nil
                    self.idleCounter = 0
                    self.setCatState(.idle)
                    return
                }
                if self.catState == .custom, self.currentCustomAction?.loop == false, nextFrame >= frames.count {
                    self.finishCustomAction()
                    return
                }
                self.frameIndex = nextFrame % frames.count
                self.catTextField.stringValue = frames[self.frameIndex]
            }
        }
    }

    func setCatState(_ state: CatState) {
        guard catState != state else { return }
        restLimit = nil
        let lyingGroup = catState == .lyingDown ? currentSpriteGroup : nil
        if state != .custom {
            currentCustomAction = nil
            customActionEndsAt = nil
            customActionNextState = .idle
        }
        catState = state
        frameIndex = 0
        currentSpriteGroup = CatFrames.randomGroup(for: state, action: currentActionName)
        // Sleeping on borrowed lying_down frames stays in the pose she was
        // lying in (also across a before_sleep transition) instead of
        // re-rolling the group; a skin's own sleeping/ poses are picked fresh.
        // A transition with a group named like the lying pose (yawn/side/)
        // plays that one.
        switch state {
        case .custom:
            if let group = lyingGroup {
                sleepPoseHint = group
                if CatFrames.actionGroups(for: .custom, action: currentActionName).contains(group) {
                    currentSpriteGroup = group
                }
            }
        case .sleeping:
            if CatFrames.sleepingSharesLyingFrames, let group = lyingGroup ?? sleepPoseHint,
               CatFrames.actionGroups(for: .sleeping).contains(group) {
                currentSpriteGroup = group
            }
            sleepPoseHint = nil
        default:
            sleepPoseHint = nil
        }
        if usingPNG, let pf = CatFrames.pngFrames(for: state, group: currentSpriteGroup, action: currentActionName), !pf.isEmpty {
            catImageView.image = pf[0]
            if state != .dragged {
                resizeCatWindow(for: pf[0])
            }
        } else {
            catTextField.stringValue = CatFrames.frames(for: state)[0]
        }
        if state == .sleeping {
            startZzzAnimation()
        } else {
            stopZzzAnimation()
        }
        if state == .custom && currentCustomAction?.wiggle == true {
            startPlayWiggle()
        } else {
            stopPlayWiggle()
        }
        let showBang = state == .attacking && !CatFrames.hasDedicatedSprites(for: .attacking)
        if showBang {
            showExclamation()
        } else {
            hideExclamation()
        }
        startFrameAnimation()
    }

    private func startZzzAnimation() {
        zzzTimer?.invalidate()
        var zzzStep = 0
        let zzzTexts = ["z", "zZ", "zZz"]
        zzzLabel.alphaValue = 1
        zzzLabel.stringValue = zzzTexts[0]
        zzzTimer = commonTimer(0.8, repeats: true) { [weak self] _ in
            guard let self = self else { return }
            zzzStep = (zzzStep + 1) % zzzTexts.count
            self.zzzLabel.stringValue = zzzTexts[zzzStep]
            let bounds = self.catWindow.frame.size
            let baseX = bounds.width * 0.7
            let baseY = bounds.height * 0.65
            let floatY = baseY + CGFloat(zzzStep) * 6
            self.zzzLabel.frame = NSRect(x: baseX, y: floatY, width: 50, height: 25)
            self.zzzLabel.alphaValue = zzzStep == 2 ? 0.6 : 1.0
        }
    }

    private func stopZzzAnimation() {
        zzzTimer?.invalidate()
        zzzTimer = nil
        zzzLabel.alphaValue = 0
    }

    // While playing, occasionally shuffle a little left or right so she looks
    // like a real cat chasing something rather than animating in place.
    // Only when walking is allowed; otherwise she plays in place.
    private func startPlayWiggle() {
        playWiggleTimer?.invalidate()
        guard settings.walkingEnabled else { return }
        playWiggleTimer = commonTimer(0.7, repeats: true) { [weak self] _ in
            guard let self = self, self.catState == .custom, self.settings.walkingEnabled,
                  let screen = NSScreen.main else { return }
            let vis = screen.visibleFrame
            let catSize = self.catWindow.frame.size
            let current = self.catWindow.frame.origin

            // Fresh coin flip each time: nudge a little left or right.
            let dir: CGFloat = Bool.random() ? 1 : -1
            let mag = CGFloat.random(in: 6...16)
            var newX = current.x + dir * mag
            newX = min(max(newX, vis.minX), vis.maxX - catSize.width)
            self.catWindow.setFrameOrigin(NSPoint(x: newX, y: current.y))
        }
    }

    private func stopPlayWiggle() {
        playWiggleTimer?.invalidate()
        playWiggleTimer = nil
    }

    private func showExclamation() {
        let bounds = catWindow.frame.size
        let x = bounds.width * 0.7
        let y = bounds.height * 0.7
        exclamationLabel.frame = NSRect(x: x, y: y, width: 30, height: 30)
        exclamationLabel.alphaValue = 1
    }

    private func hideExclamation() {
        exclamationLabel.alphaValue = 0
    }

    // MARK: - Behavior Loop (idle -> lying -> sleeping, occasional walk)

    private func startBehaviorLoop() {
        walkTimer = commonTimer(5, repeats: true) { [weak self] _ in
            guard let self = self, !self.isReminding else { return }
            if self.catState == .dragged || self.catState == .clicked || self.catState == .attacking { return }
            self.idleCounter += 1

            // Auto-end skin-defined extra actions once their duration is up
            if self.catState == .custom {
                if let end = self.customActionEndsAt, Date() >= end {
                    self.finishCustomAction()
                }
                return
            }

            // From idle: random activity
            if self.catState == .idle {
                var actions: [(name: String, weight: Int, action: () -> Void)] = []
                if self.settings.walkingEnabled {
                    actions.append((":walk", 6, { self.walkToRandomSpot() }))
                    actions.append((":rush", 2, { self.suddenRush() }))
                    if NSScreen.screens.count > 1 {
                        // rare: wander over to another display
                        actions.append((":screen", 1, { self.visitAnotherScreen() }))
                    }
                }
                // Skin-defined extras (built-in skin: playing / chasing_tail /
                // belly_up / grooming via Sprites/skin.json)
                for extra in CatFrames.idleActions() {
                    actions.append((extra.name, extra.weight, { self.startCustomAction(extra) }))
                }
                // Variety: don't repeat either of the last two activities
                // while there is something else to do
                let fresh = actions.filter { !self.recentActivities.contains($0.name) }
                if !fresh.isEmpty { actions = fresh }
                if !actions.isEmpty {
                    let totalWeight = actions.reduce(0) { $0 + $1.weight }
                    // 1-in-6 per tick while she is up
                    let roll = Int.random(in: 0..<totalWeight * 6)
                    var cumulative = 0
                    for (name, weight, action) in actions {
                        cumulative += weight
                        if roll < cumulative {
                            self.idleCounter = 0
                            self.recentActivities = Array((self.recentActivities + [name]).suffix(2))
                            action()
                            return
                        }
                    }
                }
            }

            // Pacing: an awake spell is ~3 activities of one to two minutes
            // each, then a long rest — roughly awake 36%, lying 26%, asleep 38%
            // (was 10 / 16 / 74 when the limits were re-rolled every tick).

            // Quiet for 30-50s → lie down (dozing, no zzZ)
            if self.catState == .idle && self.idleCounter >= self.restTicks(6...10) {
                self.idleCounter = 0
                self.setCatState(.lyingDown)
                return
            }

            // After 1.5-5 min lying → usually falls asleep (zzZ), sometimes
            // just gets back up
            if self.catState == .lyingDown && self.idleCounter >= self.restTicks(18...60) {
                self.idleCounter = 0
                if Int.random(in: 0..<10) < 7 {
                    self.playTransition(.beforeSleep, then: .sleeping)
                } else {
                    self.setCatState(.idle)
                }
                return
            }

            // Deep sleep (zzZ) lasts 4-10 min → wake up
            if self.catState == .sleeping && self.idleCounter >= self.restTicks(48...120) {
                self.idleCounter = 0
                self.playTransition(.afterSleep, then: .idle)
                return
            }
        }
    }

    private func restTicks(_ range: ClosedRange<Int>) -> Int {
        if let limit = restLimit { return limit }
        let limit = Int.random(in: range)
        restLimit = limit
        return limit
    }

    private func startCustomAction(_ extra: CatFrames.ExtraAction, then next: CatState = .idle) {
        currentCustomAction = extra
        // Play-once extras end on their last frame (startFrameAnimation);
        // the deadline is only a backstop for them
        customActionEndsAt = Date().addingTimeInterval(extra.loop ? extra.duration * Double.random(in: 0.8...1.2) : 120)
        customActionNextState = next
        // setCatState picks the action group, loads the folder's frames and
        // re-runs resizeCatWindow, so each extra gets its own aspect ratio
        setCatState(.custom)
        playActionSound(extra.name)
    }

    private func finishCustomAction() {
        let next = customActionNextState
        idleCounter = 0
        setCatState(next)
    }

    // Falling asleep and waking up go through the skin's before_sleep /
    // after_sleep extra (yawn, stretch) when it has one. Only the behavior
    // loop does this: the reminder mode and clocking in or out never change
    // what she is doing — the cat keeps her own schedule whatever the human
    // is doing.
    private func playTransition(_ trigger: CatFrames.Trigger, then next: CatState) {
        if let extra = CatFrames.transitionAction(trigger) {
            startCustomAction(extra, then: next)
        } else {
            setCatState(next)
        }
    }

    // MARK: - Walking

    // The screen the cat is currently on (it may have been dragged off main)
    private var catScreen: NSScreen? {
        let center = NSPoint(x: catWindow.frame.midX, y: catWindow.frame.midY)
        return NSScreen.screens.first { $0.frame.contains(center) } ?? NSScreen.main
    }

    // Where the cat may wander: its current screen inset by ~10% per side, so
    // it never parks at screen edges or the seam between displays where it's
    // easy to lose. Returns the range of valid window origins.
    private func roamingRect(for catSize: CGSize) -> NSRect? {
        guard let screen = catScreen else { return nil }
        return roamingRect(on: screen, for: catSize)
    }

    private func roamingRect(on screen: NSScreen, for catSize: CGSize) -> NSRect {
        let vis = screen.visibleFrame
        let marginX = max(60, vis.width * 0.1)
        let marginY = max(40, vis.height * 0.1)
        var rect = vis.insetBy(dx: marginX, dy: marginY)
        if rect.width <= catSize.width || rect.height <= catSize.height {
            rect = vis
        }
        return NSRect(x: rect.minX, y: rect.minY,
                      width: max(1, rect.width - catSize.width),
                      height: max(1, rect.height - catSize.height))
    }

    private func walkToRandomSpot() {
        let catSize = catWindow.frame.size
        guard let roam = roamingRect(for: catSize) else { return }
        walkTo(randomPointIn: roam)
    }

    // Occasional visit to another display: one continuous walk straight
    // through the seam into the other screen's roaming area, never stopping
    // on the boundary.
    private func visitAnotherScreen() {
        let catSize = catWindow.frame.size
        guard NSScreen.screens.count > 1, let current = catScreen,
              let dest = NSScreen.screens.filter({ $0 !== current }).randomElement() else {
            idleCounter = 0
            setCatState(.idle)
            return
        }
        walkTo(randomPointIn: roamingRect(on: dest, for: catSize))
    }

    private func walkTo(randomPointIn roam: NSRect) {
        let targetX = CGFloat.random(in: roam.minX...roam.maxX)
        let targetY = CGFloat.random(in: roam.minY...roam.maxY)
        let target = NSPoint(x: targetX, y: targetY)

        let goingRight = target.x > catWindow.frame.origin.x
        setCatState(goingRight ? .walkingRight : .walkingLeft)

        animateWalkTo(target, leavePawPrints: true) { [weak self] in
            self?.idleCounter = 0
            self?.setCatState(.idle)
        }
    }

    // A sudden excited dash: 1-3 fast bursts with a brief pause between them,
    // like a real cat getting the zoomies.
    private func suddenRush() {
        guard settings.walkingEnabled, NSScreen.main != nil else {
            idleCounter = 0
            setCatState(.idle)
            return
        }
        isRushing = true
        performRushSegment(remaining: Int.random(in: 1...3))
    }

    private func performRushSegment(remaining: Int) {
        let catSize = catWindow.frame.size
        guard remaining > 0, let roam = roamingRect(for: catSize) else {
            isRushing = false
            idleCounter = 0
            setCatState(.idle)
            return
        }
        let current = catWindow.frame.origin

        let dashDist = CGFloat.random(in: 200...440)
        let roomRight = roam.maxX - current.x
        let roomLeft = current.x - roam.minX
        let goRight: Bool
        if roomRight < dashDist * 0.4 {
            goRight = false
        } else if roomLeft < dashDist * 0.4 {
            goRight = true
        } else {
            goRight = Bool.random()
        }
        var targetX = goRight ? current.x + dashDist : current.x - dashDist
        targetX = min(max(targetX, roam.minX), roam.maxX)
        var targetY = current.y + CGFloat.random(in: -30...30)
        targetY = min(max(targetY, roam.minY), roam.maxY)
        let target = NSPoint(x: targetX, y: targetY)

        setCatState(goRight ? .walkingRight : .walkingLeft)
        animateWalkTo(target, leavePawPrints: true, fast: true) { [weak self] in
            guard let self = self else { return }
            self.setCatState(.idle)
            DispatchQueue.main.asyncAfter(deadline: .now() + Double.random(in: 0.2...0.55)) {
                // Abort the rush if the cat got dragged, reminded, or clicked mid-dash.
                guard self.isRushing, self.catState == .idle, !self.isReminding else {
                    self.isRushing = false
                    return
                }
                self.performRushSegment(remaining: remaining - 1)
            }
        }
    }

    private func animateWalkTo(_ target: NSPoint, leavePawPrints: Bool, fast: Bool = false, completion: @escaping () -> Void) {
        let current = catWindow.frame.origin
        let dx = target.x - current.x
        let dy = target.y - current.y
        let distance = sqrt(dx * dx + dy * dy)
        let speed = fast ? CGFloat.random(in: 9...14) : CGFloat.random(in: 2.5...8.0)
        let steps = max(Int(distance / speed), 1)
        let dirX = dx / distance
        let dirY = dy / distance
        var step = 0
        var pawCounter = 0
        let interval: TimeInterval = fast ? 0.016 : 0.025

        walkAnimTimer?.invalidate()
        walkAnimTimer = commonTimer(interval, repeats: true) { [weak self] timer in
            guard let self = self else { timer.invalidate(); return }
            step += 1
            if step >= steps {
                timer.invalidate()
                self.walkAnimTimer = nil
                self.catWindow.setFrameOrigin(target)
                completion()
                return
            }
            let t = CGFloat(step) / CGFloat(steps)
            // Rush: burst out fast, decelerate into an abrupt stop (ease-out).
            // Normal walk: smooth ease-in-out.
            let eased = fast
                ? 1 - pow(1 - t, 3)
                : (t < 0.5 ? 2 * t * t : 1 - pow(-2 * t + 2, 2) / 2)
            let traveled = eased * distance
            let newX = current.x + dirX * traveled
            let newY = current.y + dirY * traveled
            self.catWindow.setFrameOrigin(NSPoint(x: newX, y: newY))

            if leavePawPrints {
                pawCounter += 1
                if pawCounter % 15 == 0 {
                    self.dropPawPrint(at: NSPoint(x: newX + 80, y: newY + 5))
                }
            }
        }
    }

    // MARK: - Drag

    private var draggedWindowHeight: CGFloat {
        catWindowSize.height * 1.3
    }

    private func playRandomSound() {
        guard settings.soundEnabled, settings.globalMode != .superDND else { return }
        let sound: NSSound?
        if !customSounds.isEmpty {
            sound = customSounds.randomElement()
        } else {
            sound = NSSound(named: "Purr")
        }
        sound?.volume = 0.3
        sound?.play()
    }

    // An extra action with its own Sounds/<folder name>/ (yawn, stretch ...)
    // plays one of those when it starts; without one she stays quiet.
    private func playActionSound(_ action: String) {
        guard settings.soundEnabled, settings.globalMode != .superDND else { return }
        if actionSounds[action] == nil {
            actionSounds[action] = CatFrames.loadActionSounds(action)
        }
        guard let sound = actionSounds[action]?.randomElement() else { return }
        sound.volume = 0.3
        sound.play()
    }

    func onClicked() {
        if isReminding { return }
        guard catState != .attacking else { return }
        // Don't hijack an in-progress walk/rush with click logic.
        if catState == .walkingLeft || catState == .walkingRight { return }
        isRushing = false
        walkAnimTimer?.invalidate()
        walkAnimTimer = nil

        // ~18% chance she just gets startled and scurries off instead of engaging.
        if settings.walkingEnabled, Int.random(in: 0..<100) < 18 {
            clickCount = 0
            attackThreshold = Int.random(in: 5...15)
            playRandomSound()
            walkAwayShort()
            return
        }

        clickCount += 1

        if clickCount >= attackThreshold {
            clickCount = 0
            attackThreshold = Int.random(in: 5...15)
            playRandomSound()
            setCatState(.attacking)
            return
        }
    }

    // A short, quick scurry away from the cursor — used when a click startles her.
    private func walkAwayShort() {
        guard let screen = NSScreen.main else {
            setCatState(.idle)
            return
        }
        let vis = screen.visibleFrame
        let catSize = catWindow.frame.size
        let current = catWindow.frame.origin

        let dist = CGFloat.random(in: 120...260)
        let roomRight = (vis.maxX - catSize.width) - current.x
        let roomLeft = current.x - vis.minX
        let goRight: Bool
        if roomRight < dist {
            goRight = false
        } else if roomLeft < dist {
            goRight = true
        } else {
            goRight = Bool.random()
        }
        var targetX = goRight ? current.x + dist : current.x - dist
        targetX = min(max(targetX, vis.minX), vis.maxX - catSize.width)
        let target = NSPoint(x: targetX, y: current.y)

        setCatState(goRight ? .walkingRight : .walkingLeft)
        animateWalkTo(target, leavePawPrints: true, fast: true) { [weak self] in
            self?.idleCounter = 0
            self?.setCatState(.idle)
        }
    }

    func onDragStart() {
        if isReminding && isFocusOverlay {
            playRandomSound()
            walkAnimTimer?.invalidate()
            walkAnimTimer = nil
            scaleTimer?.invalidate()
            scaleTimer = nil
            return
        }
        stateBeforeDrag = catState
        isRushing = false
        walkAnimTimer?.invalidate()
        walkAnimTimer = nil
        playRandomSound()
        setCatState(.dragged)
        let frame = catWindow.frame
        let newFrame = NSRect(
            x: frame.origin.x,
            y: frame.origin.y - (draggedWindowHeight - catWindowSize.height),
            width: catWindowSize.width,
            height: draggedWindowHeight
        )
        catWindow.setFrame(newFrame, display: true)
        let inset: CGFloat = 5
        let contentRect = NSRect(x: inset, y: inset, width: newFrame.width - inset * 2, height: newFrame.height - inset * 2)
        catTextField.frame = contentRect
        catImageView.frame = contentRect
    }

    func onDragEnd() {
        if isReminding && isFocusOverlay {
            if overlayWindow == nil, let item = pendingOverlayItem, let screen = pendingOverlayScreen {
                // drag interrupted the scale-up — show the card where the cat was dropped
                if originalCatWindowFrame == nil { originalCatWindowFrame = catWindow.frame }
                setCatState(.reminder)
                showBlockingOverlay(item, screen: screen)
            } else if var original = originalCatWindowFrame {
                let current = catWindow.frame
                original.origin = NSPoint(
                    x: current.midX - original.width / 2,
                    y: current.midY - original.height / 2
                )
                originalCatWindowFrame = original
            }
            return
        }
        idleCounter = 0
        let wasWalking = stateBeforeDrag == .walkingLeft || stateBeforeDrag == .walkingRight
        stateBeforeDrag = nil

        let frame = catWindow.frame
        let newFrame = NSRect(
            x: frame.origin.x,
            y: frame.origin.y + (draggedWindowHeight - catWindowSize.height),
            width: catWindowSize.width,
            height: catWindowSize.height
        )
        catWindow.setFrame(newFrame, display: true)

        if wasWalking {
            walkToRandomSpot()
        } else {
            setCatState(.idle)
            layoutCatContent()
        }
    }

    // MARK: - Paw Prints

    private func dropPawPrint(at point: NSPoint) {
        let pawSize = NSSize(width: 30, height: 16)
        let pawWindow = NSWindow(
            contentRect: NSRect(origin: point, size: pawSize),
            styleMask: .borderless,
            backing: .buffered,
            defer: false
        )
        pawWindow.isOpaque = false
        pawWindow.backgroundColor = .clear
        // Same layer as the cat (it may be .normal when "always on top" is
        // off), and just beneath it so the prints stay under the paws
        pawWindow.level = catWindow.level
        pawWindow.hasShadow = false
        pawWindow.ignoresMouseEvents = true

        if let pawImg = CatFrames.pawPrintImage() {
            let imgView = NSImageView(frame: NSRect(origin: .zero, size: pawSize))
            imgView.image = pawImg
            pawWindow.contentView = imgView
        } else {
            let label = NSTextField(labelWithString: CatFrames.pawPrint)
            label.font = NSFont.monospacedSystemFont(ofSize: 10, weight: .regular)
            label.textColor = NSColor.white.withAlphaComponent(0.5)
            label.backgroundColor = .clear
            label.drawsBackground = false
            label.isBezeled = false
            label.frame = NSRect(origin: .zero, size: pawSize)
            pawWindow.contentView = label
        }

        pawWindow.order(.below, relativeTo: catWindow.windowNumber)
        pawPrintWindows.append(pawWindow)

        DispatchQueue.main.asyncAfter(deadline: .now() + 3) { [weak self] in
            NSAnimationContext.runAnimationGroup({ ctx in
                ctx.duration = 1.0
                pawWindow.animator().alphaValue = 0
            }, completionHandler: {
                pawWindow.orderOut(nil)
                self?.pawPrintWindows.removeAll { $0 === pawWindow }
            })
        }
    }

    // MARK: - Soft Reminder (stacked bubbles above the cat)

    // One pending soft bubble. Persistent bubbles stay until their button is
    // clicked; transient toasts (Deep Focus start) fade out on their own.
    private final class SoftBubble {
        let key: String
        var text: String
        let buttonTitle: String?
        var count = 1
        var window: NSWindow?
        init(key: String, text: String, buttonTitle: String?) {
            self.key = key
            self.text = text
            self.buttonTitle = buttonTitle
        }
        var displayText: String { count > 1 ? "\(text) ×\(count)" : text }
    }
    private var softBubbles: [SoftBubble] = []       // oldest first = closest to the cat
    private var softStackHidden = false              // while a hard reminder owns the screen
    private let maxSoftBubbles = 6

    // Soft reminders never freeze the cat or block other reminders: they queue
    // up as a stack of bubbles and each one waits for its own OK.
    private func showSoftReminder(_ item: ReminderItem, buttonTitle: String? = nil) {
        pushSoftBubble(key: item.id.uuidString, text: item.shortMessage,
                       buttonTitle: buttonTitle ?? "OK", autoDismissAfter: nil)
    }

    // Informational toast: no button, gone after `seconds`
    private func showSoftToast(_ text: String, seconds: TimeInterval = 8) {
        pushSoftBubble(key: UUID().uuidString, text: text, buttonTitle: nil, autoDismissAfter: seconds)
    }

    private func pushSoftBubble(key: String, text: String, buttonTitle: String?, autoDismissAfter: TimeInterval?) {
        if let existing = softBubbles.first(where: { $0.key == key }) {
            // Same reminder fired again while still pending → merge as ×N
            existing.count += 1
            existing.text = text
            detachBubbleWindow(existing.window)
            existing.window = makeBubbleWindow(for: existing)
            attachBubbleWindow(existing.window)
            layoutSoftBubbles()
            return
        }
        while softBubbles.count >= maxSoftBubbles {
            removeSoftBubble(softBubbles[0])
        }
        let bubble = SoftBubble(key: key, text: text, buttonTitle: buttonTitle)
        bubble.window = makeBubbleWindow(for: bubble)
        softBubbles.append(bubble)
        attachBubbleWindow(bubble.window)
        layoutSoftBubbles()
        if let secs = autoDismissAfter {
            DispatchQueue.main.asyncAfter(deadline: .now() + secs) { [weak self, weak bubble] in
                guard let self = self, let bubble = bubble else { return }
                self.removeSoftBubble(bubble)
            }
        }
    }

    private func makeBubbleWindow(for bubble: SoftBubble) -> NSWindow {
        let label = MouseTransparentTextField(labelWithString: bubble.displayText)
        label.font = .systemFont(ofSize: 13, weight: .medium)
        label.textColor = .black
        label.backgroundColor = .clear
        label.drawsBackground = false
        label.isBezeled = false
        label.alignment = .center
        label.sizeToFit()

        let bubbleH: CGFloat = 32
        let sidePad: CGFloat = 12
        var bubbleW = label.frame.width + sidePad * 2
        var button: NSButton?
        if let title = bubble.buttonTitle {
            let font = NSFont.systemFont(ofSize: 11, weight: .semibold)
            let titleW = (title as NSString).size(withAttributes: [.font: font]).width
            let btn = FirstMouseButton(title: title, target: self, action: #selector(softBubbleOK(_:)))
            btn.isBordered = false
            btn.wantsLayer = true
            btn.layer?.backgroundColor = NSColor.controlAccentColor.cgColor
            btn.layer?.cornerRadius = 10
            btn.attributedTitle = NSAttributedString(string: title, attributes: [
                .foregroundColor: NSColor.white, .font: font
            ])
            btn.frame = NSRect(x: 0, y: 6, width: ceil(titleW) + 18, height: 20)
            button = btn
            bubbleW = sidePad + label.frame.width + 8 + btn.frame.width + 6
        }

        let bw = SoftBubbleWindow(
            contentRect: NSRect(x: 0, y: 0, width: bubbleW, height: bubbleH),
            styleMask: .borderless,
            backing: .buffered,
            defer: false
        )
        bw.isOpaque = false
        // Not fully clear: a clear window is invisible to macOS hit-testing (see
        // the cat window), and the bubble has to take clicks for its button
        bw.backgroundColor = NSColor.white.withAlphaComponent(0.005)
        bw.level = .floating
        bw.hasShadow = false
        bw.ignoresMouseEvents = bubble.buttonTitle == nil
        bw.collectionBehavior = [.canJoinAllSpaces, .stationary]

        let bgView = NSView(frame: NSRect(x: 0, y: 0, width: bubbleW, height: bubbleH))
        bgView.wantsLayer = true
        bgView.layer?.backgroundColor = NSColor.white.withAlphaComponent(0.92).cgColor
        bgView.layer?.cornerRadius = 10

        label.frame = NSRect(x: sidePad, y: 5, width: label.frame.width, height: 22)
        bgView.addSubview(label)
        if let btn = button {
            btn.frame.origin.x = bubbleW - 6 - btn.frame.width
            bgView.addSubview(btn)
        }
        bw.contentView = bgView
        return bw
    }

    private func attachBubbleWindow(_ win: NSWindow?) {
        guard let win = win, !softStackHidden else { return }
        win.orderFrontRegardless()
        catWindow.addChildWindow(win, ordered: .above)
    }

    private func detachBubbleWindow(_ win: NSWindow?) {
        guard let win = win else { return }
        catWindow?.removeChildWindow(win)
        win.orderOut(nil)
    }

    @objc private func softBubbleOK(_ sender: NSButton) {
        guard let win = sender.window,
              let bubble = softBubbles.first(where: { $0.window === win }) else { return }
        removeSoftBubble(bubble)
    }

    private func removeSoftBubble(_ bubble: SoftBubble) {
        guard let idx = softBubbles.firstIndex(where: { $0 === bubble }) else { return }
        softBubbles.remove(at: idx)
        detachBubbleWindow(bubble.window)
        bubble.window = nil
        layoutSoftBubbles()
    }

    // Hard reminders take the whole screen; park the stack meanwhile and bring
    // it back (re-laid out) once the overlay is gone
    private func setSoftStackHidden(_ hidden: Bool) {
        guard hidden != softStackHidden else { return }
        softStackHidden = hidden
        if hidden {
            softBubbles.forEach { detachBubbleWindow($0.window) }
        } else {
            layoutSoftBubbles()
            softBubbles.forEach { attachBubbleWindow($0.window) }
        }
    }

    // Stack the bubbles above the cat (above the Deep Focus HUD when it shows),
    // oldest nearest the cat, newest on top. Falls back to stacking below the
    // cat when there is no room above, and keeps every bubble on screen
    // horizontally.
    private func layoutSoftBubbles() {
        guard !softBubbles.isEmpty, let catWindow = catWindow else { return }
        let catFrame = catWindow.frame
        let gap: CGFloat = 6
        var baseY = catFrame.maxY + gap
        if let hud = focusHUDWindow, focusManager.currentSession != nil {
            baseY = hud.frame.maxY + gap
        }
        let windows = softBubbles.compactMap { $0.window }
        let total = windows.reduce(CGFloat(0)) { $0 + $1.frame.height } + gap * CGFloat(max(0, windows.count - 1))
        let vis = (catScreen ?? NSScreen.main)?.visibleFrame
        var upward = true
        var y = baseY
        if let vis = vis, baseY + total > vis.maxY, catFrame.minY - gap - total >= vis.minY {
            upward = false
            y = catFrame.minY - gap
        }
        for win in windows {
            let size = win.frame.size
            var x = catFrame.midX - size.width / 2
            if let vis = vis {
                x = min(max(x, vis.minX + 4), max(vis.minX + 4, vis.maxX - size.width - 4))
            }
            let frame: NSRect
            if upward {
                frame = NSRect(x: x, y: y, width: size.width, height: size.height)
                y += size.height + gap
            } else {
                frame = NSRect(x: x, y: y - size.height, width: size.width, height: size.height)
                y -= size.height + gap
            }
            win.setFrame(frame, display: false)
        }
    }

    // MARK: - Hard Reminder

    private func showHardReminder(_ item: ReminderItem) {
        guard !isReminding else { return }
        setSoftStackHidden(true)
        isReminding = true
        activeHardReminderItem = item

        playRandomSound()

        guard let screen = NSScreen.main else {
            isReminding = false
            activeHardReminderItem = nil
            return
        }
        pendingOverlayItem = item
        pendingOverlayScreen = screen

        // Focus clock cards scale up right where the cat is — no walk to
        // center, so the cat never fights the drag or freezes mid-path
        if isFocusOverlay {
            setCatState(.reminder)
            originalCatWindowFrame = catWindow.frame
            animateScaleUp(screen: screen, item: item)
            return
        }

        let catSize = catWindow.frame.size
        let goingRight = screen.frame.midX > catWindow.frame.origin.x
        setCatState(goingRight ? .walkingRight : .walkingLeft)

        let centerTarget = NSPoint(
            x: screen.frame.midX - catSize.width / 2,
            y: screen.frame.midY + 20
        )

        animateWalkTo(centerTarget, leavePawPrints: true) { [weak self] in
            guard let self = self, self.isReminding else { return }
            self.setCatState(.reminder)
            self.originalCatWindowFrame = self.catWindow.frame
            self.animateScaleUp(screen: screen, item: item)
        }
    }

    private func animateScaleUp(screen: NSScreen, item: ReminderItem) {
        let targetScale: CGFloat = CatFrames.reminderScale()
        let steps = 8
        let originalFrame = catWindow.frame
        var step = 0

        scaleTimer = commonTimer(0.06, repeats: true) { [weak self] timer in
            guard let self = self, self.isReminding else { timer.invalidate(); return }
            step += 1
            if step >= steps {
                timer.invalidate()
                self.scaleTimer = nil
                let finalW = originalFrame.width * targetScale
                let finalH = originalFrame.height * targetScale
                let finalX = originalFrame.midX - finalW / 2
                let finalY = originalFrame.midY - finalH / 2
                self.catWindow.setFrame(NSRect(x: finalX, y: finalY, width: finalW, height: finalH), display: true)
                self.layoutCatContent()
                self.showBlockingOverlay(item, screen: screen)
                return
            }
            let t = CGFloat(step) / CGFloat(steps)
            let eased = t * t * (3 - 2 * t)
            let scale = 1.0 + (targetScale - 1.0) * eased
            let newW = originalFrame.width * scale
            let newH = originalFrame.height * scale
            let newX = originalFrame.midX - newW / 2
            let newY = originalFrame.midY - newH / 2
            self.catWindow.setFrame(NSRect(x: newX, y: newY, width: newW, height: newH), display: true)
            self.layoutCatContent()
        }
    }

    private func layoutCatContent() {
        let bounds = catWindow.contentView?.bounds ?? .zero
        let inset: CGFloat = 5
        let contentRect = NSRect(x: inset, y: inset, width: bounds.width - inset * 2, height: bounds.height - inset * 2)
        catTextField.frame = contentRect
        let fontSize = min(bounds.height / 8, bounds.width / 12)
        catTextField.font = NSFont.monospacedSystemFont(ofSize: max(fontSize, 14), weight: .regular)
        catImageView.frame = contentRect
        repositionFocusHUD()
    }

    private func restoreCatWindowSize() {
        guard let original = originalCatWindowFrame else {
            setCatState(.idle)
            return
        }
        scaleTimer?.invalidate()
        scaleTimer = nil

        let steps = 6
        let currentFrame = catWindow.frame
        var step = 0

        commonTimer(0.04, repeats: true) { [weak self] timer in
            guard let self = self else { timer.invalidate(); return }
            step += 1
            if step >= steps {
                timer.invalidate()
                self.catWindow.setFrame(original, display: true)
                self.originalCatWindowFrame = nil
                self.setCatState(.idle)
                return
            }
            let t = CGFloat(step) / CGFloat(steps)
            let eased = t * t * (3 - 2 * t)
            let newW = currentFrame.width + (original.width - currentFrame.width) * eased
            let newH = currentFrame.height + (original.height - currentFrame.height) * eased
            let newX = currentFrame.midX + (original.midX - currentFrame.midX) * eased - newW / 2
            let newY = currentFrame.midY + (original.midY - currentFrame.midY) * eased - newH / 2
            self.catWindow.setFrame(NSRect(x: newX, y: newY, width: newW, height: newH), display: true)
            self.layoutCatContent()
        }
    }

    private func showBlockingOverlay(_ item: ReminderItem, screen: NSScreen) {
        overlayWindow?.orderOut(nil)
        overlayWindow = nil

        let sf = screen.frame

        let overlay = OverlayWindow(
            contentRect: sf,
            styleMask: .borderless,
            backing: .buffered,
            defer: false
        )
        overlay.isOpaque = false
        overlay.backgroundColor = NSColor.black.withAlphaComponent(0.4)
        overlay.level = .floating
        overlay.collectionBehavior = [.canJoinAllSpaces, .stationary]
        overlay.ignoresMouseEvents = false

        let cv = NSView(frame: NSRect(origin: .zero, size: sf.size))
        cv.wantsLayer = true

        let cardW: CGFloat = 360
        let cardH: CGFloat = 180
        let catFrame = catWindow.frame
        let cardY = catFrame.origin.y - sf.origin.y - cardH - 20
        let cardX = catFrame.midX - sf.origin.x - cardW / 2

        let card = NSView(frame: NSRect(x: max(20, cardX), y: max(20, cardY), width: cardW, height: cardH))
        card.wantsLayer = true
        card.layer?.backgroundColor = NSColor.white.cgColor
        card.layer?.cornerRadius = 16
        card.shadow = NSShadow()
        card.layer?.shadowColor = NSColor.black.withAlphaComponent(0.3).cgColor
        card.layer?.shadowOffset = CGSize(width: 0, height: -2)
        card.layer?.shadowRadius = 10
        card.layer?.shadowOpacity = 1
        cv.addSubview(card)

        let msg = NSTextField(labelWithString: item.urgentMessage)
        msg.font = .systemFont(ofSize: item.urgentMessage.count > 12 ? 18 : 24, weight: .bold)
        msg.textColor = .black
        msg.backgroundColor = .clear
        msg.drawsBackground = false
        msg.isBezeled = false
        msg.alignment = .center
        msg.frame = NSRect(x: 20, y: cardH - 60, width: cardW - 40, height: 40)
        card.addSubview(msg)

        let btn = NSButton(title: hardReminderButtonTitle ?? (L == .english ? "Got it!" : "知道了！"), target: self, action: #selector(dismissHardReminder))
        btn.font = .systemFont(ofSize: 16, weight: .medium)
        btn.bezelStyle = .rounded
        btn.isBordered = false
        btn.wantsLayer = true
        btn.layer?.backgroundColor = NSColor(red: 0.2, green: 0.5, blue: 1.0, alpha: 1.0).cgColor
        btn.layer?.cornerRadius = 10
        btn.contentTintColor = .white
        btn.frame = NSRect(x: (cardW - 200) / 2, y: 55, width: 200, height: 40)
        card.addSubview(btn)

        let showSnooze = hardReminderShowsSnooze && (activeHardAlarmItem?.snoozeEnabled ?? true)
        if showSnooze {
            let laterBtn = NSButton(title: L == .english ? "Remind in 5 min" : "5分钟后再提醒", target: self, action: #selector(snoozeReminder))
            laterBtn.font = .systemFont(ofSize: 13)
            laterBtn.bezelStyle = .rounded
            laterBtn.isBordered = false
            laterBtn.wantsLayer = true
            laterBtn.layer?.backgroundColor = NSColor(white: 0.92, alpha: 1.0).cgColor
            laterBtn.layer?.cornerRadius = 8
            laterBtn.contentTintColor = .darkGray
            laterBtn.frame = NSRect(x: (cardW - 200) / 2, y: 14, width: 200, height: 30)
            card.addSubview(laterBtn)
        }

        overlay.contentView = cv
        overlay.orderFrontRegardless()
        overlay.makeKeyAndOrderFront(nil)
        overlayWindow = overlay

        // One level above the overlay: even if the overlay gets clicked and
        // raised within its own level, the cat stays on top and draggable
        catWindow.level = NSWindow.Level(rawValue: NSWindow.Level.floating.rawValue + 1)
        catWindow.orderFrontRegardless()
    }

    @objc func dismissHardReminderPublic() {
        dismissHardReminder()
    }

    @objc private func dismissHardReminder() {
        walkAnimTimer?.invalidate()
        walkAnimTimer = nil
        scaleTimer?.invalidate()
        scaleTimer = nil
        overlayWindow?.orderOut(nil)
        overlayWindow = nil
        activeHardReminderItem = nil
        activeHardAlarmItem = nil
        hardReminderShowsSnooze = true
        hardReminderButtonTitle = nil
        isFocusOverlay = false
        pendingOverlayItem = nil
        pendingOverlayScreen = nil
        catWindow.level = settings.alwaysOnTop ? .floating : .normal
        isReminding = false
        idleCounter = 0
        restoreCatWindowSize()
        setSoftStackHidden(false)
    }

    @objc private func snoozeReminder() {
        if let alarm = activeHardAlarmItem {
            dismissHardReminder()
            alarmManager.snooze(alarm)
        } else {
            let items = settings.reminders
            let snoozedItem = items.first(where: { $0.enabled })
            dismissHardReminder()
            if let item = snoozedItem {
                DispatchQueue.main.asyncAfter(deadline: .now() + 300) { [weak self] in
                    self?.showHardReminder(item)
                }
            }
        }
    }

    // MARK: - Reminder Entry

    func showReminder(_ item: ReminderItem, strength: ReminderStrength) {
        if strength == .soft {
            showSoftReminder(item)   // queues as a bubble, never dropped
        } else {
            guard !isReminding else { return }
            showHardReminder(item)
        }
    }

    // MARK: - Test

    @objc private func testSoftReminder() {
        let en = L == .english
        let item = settings.reminders.first ?? ReminderItem(id: UUID(), name: en ? "Test" : "测试", shortMessage: en ? "Soft reminder test~" : "测试软提醒~", urgentMessage: en ? "⚠️ Test!" : "⚠️ 测试！", intervalMinutes: 1, enabled: true)
        showSoftReminder(item)
    }

    @objc private func testHardReminder() {
        let en = L == .english
        let item = settings.reminders.first ?? ReminderItem(id: UUID(), name: en ? "Test" : "测试", shortMessage: en ? "Test~" : "测试~", urgentMessage: en ? "⚠️ Strong reminder test!" : "⚠️ 测试强提醒！", intervalMinutes: 1, enabled: true)
        showHardReminder(item)
    }

    // MARK: - Edit Reminders

    @objc private func openEditReminders() {
        let en = L == .english
        let items = settings.reminders
        guard !items.isEmpty else { return }

        let alert = NSAlert()
        alert.messageText = en ? "Edit Reminders" : "编辑提醒"
        alert.informativeText = en ? "Choose a reminder to edit:" : "选择要编辑的提醒项目："
        for item in items {
            alert.addButton(withTitle: item.name)
        }
        alert.addButton(withTitle: en ? "Delete Reminder..." : "删除提醒...")
        alert.addButton(withTitle: en ? "Cancel" : "取消")

        let response = runAlertFront(alert)
        let idx = response.rawValue - 1000
        if idx < items.count {
            editReminderDialog(items[idx])
        } else if idx == items.count {
            deleteReminderDialog()
        }
    }

    private func editReminderDialog(_ item: ReminderItem) {
        let en = L == .english
        let alert = NSAlert()
        alert.messageText = (en ? "Edit: " : "编辑: ") + item.name
        alert.addButton(withTitle: en ? "Save" : "保存")
        alert.addButton(withTitle: en ? "Cancel" : "取消")

        let container = NSView(frame: NSRect(x: 0, y: 0, width: 300, height: 160))
        let labels = en ? ["Name:", "Soft message:", "Strong message:", "Interval (min):"] : ["名称:", "软提示文字:", "硬提示文字:", "间隔(分钟):"]
        let values = [item.name, item.shortMessage, item.urgentMessage, "\(item.intervalMinutes)"]
        var fields: [NSTextField] = []

        for (i, label) in labels.enumerated() {
            let y = CGFloat(160 - (i + 1) * 36)
            let lbl = NSTextField(labelWithString: label)
            lbl.frame = NSRect(x: 0, y: y, width: en ? 110 : 90, height: 24)
            container.addSubview(lbl)
            let field = NSTextField(string: values[i])
            field.frame = NSRect(x: en ? 115 : 95, y: y, width: en ? 180 : 200, height: 24)
            container.addSubview(field)
            fields.append(field)
        }

        alert.accessoryView = container
        if runAlertFront(alert) == .alertFirstButtonReturn {
            var updated = item
            updated.name = fields[0].stringValue
            updated.shortMessage = fields[1].stringValue
            updated.urgentMessage = fields[2].stringValue
            updated.intervalMinutes = Int(fields[3].stringValue) ?? item.intervalMinutes
            settings.updateReminder(updated)
            reminderManager.rebuildTimers()
            refreshMenu()
        }
    }

    private func deleteReminderDialog() {
        let en = L == .english
        let items = settings.reminders
        let alert = NSAlert()
        alert.messageText = en ? "Delete Reminder" : "删除提醒"
        alert.informativeText = en ? "Choose a reminder to delete:" : "选择要删除的提醒："
        for item in items {
            alert.addButton(withTitle: (en ? "Delete " : "删除 ") + item.name)
        }
        alert.addButton(withTitle: en ? "Cancel" : "取消")

        let response = runAlertFront(alert)
        let idx = response.rawValue - 1000
        if idx < items.count {
            settings.removeReminder(id: items[idx].id)
            reminderManager.rebuildTimers()
            refreshMenu()
        }
    }

    @objc private func openAddReminder() {
        let en = L == .english
        let alert = NSAlert()
        alert.messageText = en ? "Add Reminder" : "添加新提醒"
        alert.addButton(withTitle: en ? "Add" : "添加")
        alert.addButton(withTitle: en ? "Cancel" : "取消")

        let container = NSView(frame: NSRect(x: 0, y: 0, width: 300, height: 160))
        let labels = en ? ["Name:", "Soft message:", "Strong message:", "Interval (min):"] : ["名称:", "软提示文字:", "硬提示文字:", "间隔(分钟):"]
        let defaults = ["", "", "", "30"]
        var fields: [NSTextField] = []

        for (i, label) in labels.enumerated() {
            let y = CGFloat(160 - (i + 1) * 36)
            let lbl = NSTextField(labelWithString: label)
            lbl.frame = NSRect(x: 0, y: y, width: en ? 110 : 90, height: 24)
            container.addSubview(lbl)
            let field = NSTextField(string: defaults[i])
            field.frame = NSRect(x: en ? 115 : 95, y: y, width: en ? 180 : 200, height: 24)
            field.placeholderString = labels[i].replacingOccurrences(of: ":", with: "")
            container.addSubview(field)
            fields.append(field)
        }

        alert.accessoryView = container
        if runAlertFront(alert) == .alertFirstButtonReturn {
            let name = fields[0].stringValue
            guard !name.isEmpty else { return }
            let item = ReminderItem(
                id: UUID(),
                name: name,
                shortMessage: fields[1].stringValue.isEmpty ? "\(name)~" : fields[1].stringValue,
                urgentMessage: fields[2].stringValue.isEmpty ? "⚠️ \(name)！" : fields[2].stringValue,
                intervalMinutes: Int(fields[3].stringValue) ?? 30,
                enabled: true
            )
            settings.addReminder(item)
            reminderManager.rebuildTimers()
            refreshMenu()
        }
    }

    // MARK: - Alarm UI

    @objc private func toggleAlarmItem(_ sender: NSMenuItem) {
        let items = settings.alarms
        guard sender.tag < items.count else { return }
        settings.toggleAlarm(id: items[sender.tag].id)
        alarmManager.rebuildAlarms()
        refreshMenu()
    }

    @objc private func openAddAlarm() {
        let en = L == .english
        let alert = NSAlert()
        alert.messageText = en ? "Add Alarm" : "添加闹钟"
        alert.addButton(withTitle: en ? "Add" : "添加")
        alert.addButton(withTitle: en ? "Cancel" : "取消")

        let container = NSView(frame: NSRect(x: 0, y: 0, width: 340, height: 230))

        let nameLabel = NSTextField(labelWithString: en ? "Name:" : "名称:")
        nameLabel.frame = NSRect(x: 0, y: 200, width: 90, height: 24)
        container.addSubview(nameLabel)
        let nameField = NSTextField(string: "")
        nameField.frame = NSRect(x: 95, y: 200, width: 240, height: 24)
        nameField.placeholderString = en ? "Alarm name" : "闹钟名称"
        container.addSubview(nameField)

        let msgLabel = NSTextField(labelWithString: en ? "Message:" : "提示文字:")
        msgLabel.frame = NSRect(x: 0, y: 168, width: 90, height: 24)
        container.addSubview(msgLabel)
        let msgField = NSTextField(string: "")
        msgField.frame = NSRect(x: 95, y: 168, width: 240, height: 24)
        msgField.placeholderString = en ? "Reminder message" : "提示文字"
        container.addSubview(msgField)

        let timeLabel = NSTextField(labelWithString: en ? "Time:" : "时间:")
        timeLabel.frame = NSRect(x: 0, y: 136, width: 90, height: 24)
        container.addSubview(timeLabel)
        let hourField = NSTextField(string: "09")
        hourField.frame = NSRect(x: 95, y: 136, width: 40, height: 24)
        container.addSubview(hourField)
        let colonLabel = NSTextField(labelWithString: ":")
        colonLabel.frame = NSRect(x: 138, y: 136, width: 10, height: 24)
        container.addSubview(colonLabel)
        let minField = NSTextField(string: "00")
        minField.frame = NSRect(x: 152, y: 136, width: 40, height: 24)
        container.addSubview(minField)

        let strengthLabel = NSTextField(labelWithString: en ? "Strength:" : "提醒强度:")
        strengthLabel.frame = NSRect(x: 0, y: 104, width: 90, height: 24)
        container.addSubview(strengthLabel)
        let strengthPopup = NSPopUpButton(frame: NSRect(x: 95, y: 102, width: 160, height: 28))
        strengthPopup.addItems(withTitles: en ? ["Follow system", "Soft", "Strong"] : ["跟随系统", "软提醒", "强提醒"])
        container.addSubview(strengthPopup)

        let daysLabel = NSTextField(labelWithString: en ? "Days:" : "重复:")
        daysLabel.frame = NSRect(x: 0, y: 72, width: 90, height: 24)
        container.addSubview(daysLabel)
        let dayOrder = [2, 3, 4, 5, 6, 7, 1]
        let dayTitles = en ? ["M", "T", "W", "T", "F", "S", "S"] : ["一", "二", "三", "四", "五", "六", "日"]
        var dayChecks: [NSButton] = []
        for (i, wd) in dayOrder.enumerated() {
            let cb = NSButton(checkboxWithTitle: dayTitles[i], target: nil, action: nil)
            cb.frame = NSRect(x: 95 + i * 34, y: 72, width: 34, height: 24)
            cb.state = .on
            cb.tag = wd
            container.addSubview(cb)
            dayChecks.append(cb)
        }

        let snoozeCheck = NSButton(checkboxWithTitle: en ? "Allow snooze (5 min)" : "允许贪睡（5分钟）", target: nil, action: nil)
        snoozeCheck.frame = NSRect(x: 95, y: 44, width: 240, height: 24)
        snoozeCheck.state = .on
        container.addSubview(snoozeCheck)

        alert.accessoryView = container
        if runAlertFront(alert) == .alertFirstButtonReturn {
            let name = nameField.stringValue
            guard !name.isEmpty else { return }
            let hour = max(0, min(23, Int(hourField.stringValue) ?? 9))
            let minute = max(0, min(59, Int(minField.stringValue) ?? 0))
            let strengthOverride: ReminderStrength?
            switch strengthPopup.indexOfSelectedItem {
            case 1: strengthOverride = .soft
            case 2: strengthOverride = .hard
            default: strengthOverride = nil
            }
            let selectedDays = dayChecks.filter { $0.state == .on }.map { $0.tag }.sorted()
            let alarm = AlarmItem(
                id: UUID(),
                name: name,
                message: msgField.stringValue.isEmpty ? "\(name)!" : msgField.stringValue,
                hour: hour,
                minute: minute,
                strengthOverride: strengthOverride,
                repeatDaily: selectedDays.count == 7,
                weekdays: selectedDays,
                snoozeEnabled: snoozeCheck.state == .on,
                enabled: true
            )
            settings.addAlarm(alarm)
            alarmManager.rebuildAlarms()
            refreshMenu()
        }
    }

    @objc private func openEditAlarms() {
        let en = L == .english
        let items = settings.alarms
        guard !items.isEmpty else { return }

        let alert = NSAlert()
        alert.messageText = en ? "Edit Alarms" : "编辑闹钟"
        alert.informativeText = en ? "Choose an alarm to edit:" : "选择要编辑的闹钟："
        for alarm in items {
            alert.addButton(withTitle: "\(alarm.name) \(alarm.timeString)")
        }
        alert.addButton(withTitle: en ? "Delete Alarm..." : "删除闹钟...")
        alert.addButton(withTitle: en ? "Cancel" : "取消")

        let response = runAlertFront(alert)
        let idx = response.rawValue - 1000
        if idx < items.count {
            editAlarmDialog(items[idx])
        } else if idx == items.count {
            deleteAlarmDialog()
        }
    }

    private func editAlarmDialog(_ alarm: AlarmItem) {
        let en = L == .english
        let alert = NSAlert()
        alert.messageText = (en ? "Edit: " : "编辑: ") + alarm.name
        alert.addButton(withTitle: en ? "Save" : "保存")
        alert.addButton(withTitle: en ? "Cancel" : "取消")

        let container = NSView(frame: NSRect(x: 0, y: 0, width: 340, height: 230))

        let nameLabel = NSTextField(labelWithString: en ? "Name:" : "名称:")
        nameLabel.frame = NSRect(x: 0, y: 200, width: 90, height: 24)
        container.addSubview(nameLabel)
        let nameField = NSTextField(string: alarm.name)
        nameField.frame = NSRect(x: 95, y: 200, width: 240, height: 24)
        container.addSubview(nameField)

        let msgLabel = NSTextField(labelWithString: en ? "Message:" : "提示文字:")
        msgLabel.frame = NSRect(x: 0, y: 168, width: 90, height: 24)
        container.addSubview(msgLabel)
        let msgField = NSTextField(string: alarm.message)
        msgField.frame = NSRect(x: 95, y: 168, width: 240, height: 24)
        container.addSubview(msgField)

        let timeLabel = NSTextField(labelWithString: en ? "Time:" : "时间:")
        timeLabel.frame = NSRect(x: 0, y: 136, width: 90, height: 24)
        container.addSubview(timeLabel)
        let hourField = NSTextField(string: String(format: "%02d", alarm.hour))
        hourField.frame = NSRect(x: 95, y: 136, width: 40, height: 24)
        container.addSubview(hourField)
        let colonLabel = NSTextField(labelWithString: ":")
        colonLabel.frame = NSRect(x: 138, y: 136, width: 10, height: 24)
        container.addSubview(colonLabel)
        let minField = NSTextField(string: String(format: "%02d", alarm.minute))
        minField.frame = NSRect(x: 152, y: 136, width: 40, height: 24)
        container.addSubview(minField)

        let strengthLabel = NSTextField(labelWithString: en ? "Strength:" : "提醒强度:")
        strengthLabel.frame = NSRect(x: 0, y: 104, width: 90, height: 24)
        container.addSubview(strengthLabel)
        let strengthPopup = NSPopUpButton(frame: NSRect(x: 95, y: 102, width: 160, height: 28))
        strengthPopup.addItems(withTitles: en ? ["Follow system", "Soft", "Strong"] : ["跟随系统", "软提醒", "强提醒"])
        if let s = alarm.strengthOverride {
            strengthPopup.selectItem(at: s == .soft ? 1 : 2)
        }
        container.addSubview(strengthPopup)

        let daysLabel = NSTextField(labelWithString: en ? "Days:" : "重复:")
        daysLabel.frame = NSRect(x: 0, y: 72, width: 90, height: 24)
        container.addSubview(daysLabel)
        let dayOrder = [2, 3, 4, 5, 6, 7, 1]
        let dayTitles = en ? ["M", "T", "W", "T", "F", "S", "S"] : ["一", "二", "三", "四", "五", "六", "日"]
        var dayChecks: [NSButton] = []
        for (i, wd) in dayOrder.enumerated() {
            let cb = NSButton(checkboxWithTitle: dayTitles[i], target: nil, action: nil)
            cb.frame = NSRect(x: 95 + i * 34, y: 72, width: 34, height: 24)
            cb.state = alarm.effectiveWeekdays.contains(wd) ? .on : .off
            cb.tag = wd
            container.addSubview(cb)
            dayChecks.append(cb)
        }

        let snoozeCheck = NSButton(checkboxWithTitle: en ? "Allow snooze (5 min)" : "允许贪睡（5分钟）", target: nil, action: nil)
        snoozeCheck.frame = NSRect(x: 95, y: 44, width: 240, height: 24)
        snoozeCheck.state = alarm.snoozeEnabled ? .on : .off
        container.addSubview(snoozeCheck)

        alert.accessoryView = container
        if runAlertFront(alert) == .alertFirstButtonReturn {
            var updated = alarm
            updated.name = nameField.stringValue
            updated.message = msgField.stringValue
            updated.hour = max(0, min(23, Int(hourField.stringValue) ?? alarm.hour))
            updated.minute = max(0, min(59, Int(minField.stringValue) ?? alarm.minute))
            switch strengthPopup.indexOfSelectedItem {
            case 1: updated.strengthOverride = .soft
            case 2: updated.strengthOverride = .hard
            default: updated.strengthOverride = nil
            }
            let selectedDays = dayChecks.filter { $0.state == .on }.map { $0.tag }.sorted()
            updated.repeatDaily = selectedDays.count == 7
            updated.weekdays = selectedDays
            updated.snoozeEnabled = snoozeCheck.state == .on
            settings.updateAlarm(updated)
            alarmManager.rebuildAlarms()
            refreshMenu()
        }
    }

    private func deleteAlarmDialog() {
        let en = L == .english
        let items = settings.alarms
        let alert = NSAlert()
        alert.messageText = en ? "Delete Alarm" : "删除闹钟"
        alert.informativeText = en ? "Choose an alarm to delete:" : "选择要删除的闹钟："
        for alarm in items {
            alert.addButton(withTitle: (en ? "Delete " : "删除 ") + alarm.name)
        }
        alert.addButton(withTitle: en ? "Cancel" : "取消")

        let response = runAlertFront(alert)
        let idx = response.rawValue - 1000
        if idx < items.count {
            settings.removeAlarm(id: items[idx].id)
            alarmManager.rebuildAlarms()
            refreshMenu()
        }
    }

    // MARK: - Deep Focus (可选专注冲刺 — 不再承担"算不算工作"的判断)

    private func updateFocusMenuBar() {
        guard let button = statusItem?.button else { return }
        let duty = DutyManager.shared
        let title: String
        if let session = focusManager.currentSession {
            let sec = max(0, Int(Date().timeIntervalSince(session.start)))
            let clock = String(format: "%02d:%02d", sec / 60, sec % 60)
            title = " 🎯\(clock)"
        } else if duty.isOnBreak {
            title = " ☕️"
        } else if duty.isOnDuty {
            // current block (emoji + time in it) | today's total
            let kind = duty.blockKind ?? .mixed
            title = " \(kind.emoji) \(compactMinutes(currentBlockMinutes())) | \(compactCoarseHours(todayActiveMinutes()))"
        } else {
            title = ""
        }
        // Assigning button.title redraws the status item; skip when unchanged
        if button.title != title { button.title = title }
    }

    private func compactCoarseHours(_ minutes: Int) -> String {
        if minutes < 30 { return "<0.5h" }
        let hours = Double(Int((Double(minutes) / 30.0).rounded())) / 2.0
        return hours == hours.rounded() ? "\(Int(hours))h" : "\(hours)h"
    }

    private func compactMinutes(_ minutes: Int) -> String {
        minutes < 60 ? "\(minutes)m" : "\(minutes / 60)h\(String(format: "%02d", minutes % 60))m"
    }

    private func currentBlockMinutes() -> Int {
        DutyManager.shared.stretchStart.map { max(0, Int(Date().timeIntervalSince($0) / 60)) } ?? 0
    }

    // "📚 研究 / 写作「改 intro」" — the declared block, Mixed when nothing was declared
    private func blockLabel(noteLimit: Int? = nil) -> String {
        let duty = DutyManager.shared
        let kind = duty.blockKind ?? .mixed
        var label = "\(kind.emoji) \(kind.displayName(lang: L))"
        var note = duty.blockNote
        if let limit = noteLimit, note.count > limit { note = String(note.prefix(limit)) + "…" }
        if !note.isEmpty { label += "「\(note)」" }
        return label
    }

    @objc private func openDeepFocus() {
        let en = L == .english
        let alert = NSAlert()
        alert.messageText = "🎯 Deep Focus"
        alert.informativeText = en
            ? "An optional sprint for rhythm — work counts either way."
            : "可选的专注冲刺，只帮你控制节奏——不开它工作也照样在计。"
        alert.addButton(withTitle: en ? "Start" : "开始")
        alert.addButton(withTitle: en ? "Cancel" : "取消")

        let container = NSView(frame: NSRect(x: 0, y: 0, width: 340, height: 66))
        let durLabel = NSTextField(labelWithString: en ? "Duration:" : "时长:")
        durLabel.frame = NSRect(x: 0, y: 36, width: 90, height: 24)
        container.addSubview(durLabel)
        let durations = [25, 40, 50, 90, 0]
        let durPopup = NSPopUpButton(frame: NSRect(x: 95, y: 34, width: 150, height: 28))
        for d in durations {
            durPopup.addItem(withTitle: d == 0 ? (en ? "Open (end manually)" : "不限（手动结束）") : (en ? "\(d) min" : "\(d) 分钟"))
        }
        durPopup.selectItem(at: 1)
        container.addSubview(durPopup)
        let customField = NSTextField(string: "")
        customField.placeholderString = en ? "custom (min)" : "自定义(分钟)"
        customField.frame = NSRect(x: 250, y: 36, width: 85, height: 24)
        container.addSubview(customField)
        let noteLabel = NSTextField(labelWithString: en ? "Note:" : "备注:")
        noteLabel.frame = NSRect(x: 0, y: 4, width: 90, height: 24)
        container.addSubview(noteLabel)
        let noteField = NSTextField(string: "")
        noteField.placeholderString = en ? "optional, e.g. revise intro" : "可选，例如：改 intro"
        noteField.frame = NSRect(x: 95, y: 4, width: 240, height: 24)
        container.addSubview(noteField)

        alert.accessoryView = container
        guard runAlertFront(alert) == .alertFirstButtonReturn else { return }

        var planned: Int?
        if let custom = Int(customField.stringValue), custom > 0 {
            planned = min(custom, 24 * 60)
        } else {
            let d = durations[max(0, durPopup.indexOfSelectedItem)]
            planned = d == 0 ? nil : d
        }
        guard ensureOnDutyForWork() else { return }
        let duty = DutyManager.shared
        if duty.isOnBreak {
            duty.endBreak()
            duty.stretchStart = Date()
        }
        focusManager.start(category: .deepWork, plannedMinutes: planned, note: noteField.stringValue)
        showFocusHUD()
        refreshMenu()
        updateFocusMenuBar()
        showFocusStartNotification()
    }

    @objc private func endFocusFromMenu() {
        guard let finished = focusManager.stop() else { return }
        hideFocusHUD()
        refreshMenu()
        updateFocusMenuBar()
        showFocusEndNotification(finished)
    }

    // Close the running stretch (Break / Clock-out). A block declared as
    // something specific only gets a one-key "as planned?" check; Mixed or
    // undeclared blocks are labeled after the fact.
    private func closeStretchWithPrompt() {
        let duty = DutyManager.shared
        guard let start = duty.stretchStart else { return }
        let minutes = Int(Date().timeIntervalSince(start) / 60)
        if let planned = duty.blockKind, planned != .mixed {
            if confirmBlockAsPlanned(planned, minutes: minutes) {
                duty.closeStretch()
            } else {
                let (kind, note) = askSegmentKind(minutes: minutes)
                duty.closeStretch(kind: kind, note: note)
            }
            return
        }
        let (kind, note) = askSegmentKind(minutes: minutes, note: duty.blockNote)
        duty.closeStretch(kind: kind, note: note)
    }

    // true = the block went as declared (Enter); false = it drifted
    private func confirmBlockAsPlanned(_ planned: WorkKind, minutes: Int) -> Bool {
        let en = L == .english
        let alert = NSAlert()
        alert.messageText = en
            ? "Did this block go as planned? (\(formatMinutes(minutes)))"
            : "这段按计划做了吗？（\(formatMinutes(minutes))）"
        alert.informativeText = (en ? "Planned: " : "计划：") + blockLabel()
        alert.addButton(withTitle: en ? "Yes" : "是的")
        alert.addButton(withTitle: en ? "Drifted..." : "跑偏了...")
        return runAlertFront(alert) == .alertFirstButtonReturn
    }

    // Sprint start is self-initiated → always light (meow + bubble), never the big overlay
    private func showFocusStartNotification() {
        guard let session = focusManager.currentSession else { return }
        guard settings.globalMode != .superDND else { return }
        let en = L == .english
        let text: String
        if let planned = session.plannedMinutes {
            text = en ? "🎯 Deep Focus: \(planned) min" : "🎯 Deep Focus \(planned) 分钟，开始！"
        } else {
            text = en ? "🎯 Deep Focus started" : "🎯 Deep Focus 开始！"
        }
        playRandomSound()
        showSoftToast(text)
    }

    // Time-up must be noticeable → follows the global mode (strong in normal)
    private func showFocusEndNotification(_ session: FocusSession) {
        if isReminding {
            DispatchQueue.main.asyncAfter(deadline: .now() + 15) { [weak self] in
                self?.showFocusEndNotification(session)
            }
            return
        }
        let en = L == .english
        let text = en ? "✅ Deep Focus done: \(formatMinutes(session.durationMinutes))" : "✅ Deep Focus 完成：\(formatMinutes(session.durationMinutes))"
        notifyFocus(text: text, buttonTitle: en ? "Nice!" : "收到！")
    }

    // Session start/end notifications follow the global mode:
    // normal = strong overlay, quiet = soft bubble + meow, super DND = fully silent
    private func notifyFocus(text: String, buttonTitle: String) {
        switch settings.globalMode {
        case .normal:
            showFocusOverlay(text: text, buttonTitle: buttonTitle)
        case .quiet:
            playRandomSound()
            let pseudo = ReminderItem(id: UUID(), name: "focus", shortMessage: text, urgentMessage: text, intervalMinutes: 0, enabled: true)
            showSoftReminder(pseudo, buttonTitle: buttonTitle)
        case .superDND:
            break
        }
    }

    private func showFocusOverlay(text: String, buttonTitle: String) {
        guard !isReminding else { return }
        hardReminderShowsSnooze = false
        hardReminderButtonTitle = buttonTitle
        isFocusOverlay = true
        let pseudo = ReminderItem(id: UUID(), name: "focus", shortMessage: text, urgentMessage: text, intervalMinutes: 0, enabled: true)
        showHardReminder(pseudo)
    }

    private func highlightedTitle(_ text: String) -> NSAttributedString {
        NSAttributedString(string: text, attributes: [
            .font: NSFont.boldSystemFont(ofSize: 13),
            .foregroundColor: NSColor.systemBlue,
        ])
    }

    private func todayActiveMinutes() -> Int {
        DutyManager.shared.activeWorkMinutes(on: Date())
    }

    private func todayWorkLine() -> String {
        let en = L == .english
        let duty = DutyManager.shared
        var line = (en ? "Today: " : "今日工作 ") + formatMinutes(todayActiveMinutes())
        if duty.isOnDuty {
            let periods = duty.periodsOn(day: Date())
            if let first = periods.first {
                let span = max(0, Int(Date().timeIntervalSince(first.onDuty) / 60))
                line += " · " + (en ? "on duty " : "在岗 ") + coarseHours(span)
            }
            if !duty.isOnBreak, let next = reminderManager.nextFireDate {
                let mins = max(0, Int(next.timeIntervalSinceNow / 60))
                line += en ? " · next break ~\(mins)m" : " · 下次提醒 ~\(mins)分"
            }
        }
        return line
    }

    // Status line: WORKING + today's active total, or break/off-duty state
    private func dutyStatusLine() -> String {
        let en = L == .english
        let duty = DutyManager.shared
        if duty.isOnDuty {
            if duty.isOnBreak {
                let mins = duty.openBreak.map { max(0, Int(Date().timeIntervalSince($0.start) / 60)) } ?? 0
                return en ? "🟡 On break · \(formatMinutes(mins))" : "🟡 休息中 · 已 \(formatMinutes(mins))"
            }
            return "🟢 " + blockLabel(noteLimit: 16) + (en ? " · this block " : " · 这段 ") + formatMinutes(currentBlockMinutes())
        }
        let periods = duty.periodsOn(day: Date())
        guard let first = periods.first else {
            return en ? "⚪️ OFF DUTY" : "⚪️ 今天还没上班"
        }
        let spanEnd = periods.compactMap { $0.offDuty }.max() ?? Date()
        let span = max(0, Int(spanEnd.timeIntervalSince(first.onDuty) / 60))
        let spanStr = (en ? "on duty " : "在岗 ") + coarseHours(span)
        if duty.finalClockOut(on: Date()) != nil {
            return en ? "⚪️ OFF DUTY (done for today) · \(spanStr)" : "⚪️ 已下班（今天结束）· \(spanStr)"
        }
        return en ? "⚪️ OFF DUTY (may return) · \(spanStr)" : "⚪️ 暂时下班 · \(spanStr)"
    }

    // Low-pressure display: round to half hours, exact minutes live in Work Stats
    private func coarseHours(_ minutes: Int) -> String {
        let en = L == .english
        if minutes < 30 { return en ? "<0.5h" : "不到半小时" }
        let hours = Double(Int((Double(minutes) / 30.0).rounded())) / 2.0
        if hours == hours.rounded() { return en ? "~\(Int(hours))h" : "约 \(Int(hours)) 小时" }
        return en ? "~\(hours)h" : "约 \(hours) 小时"
    }

    private func formatMinutes(_ m: Int) -> String {
        let en = L == .english
        let h = m / 60
        let mm = m % 60
        if h > 0 {
            if en { return mm > 0 ? "\(h)h \(mm)m" : "\(h)h" }
            return mm > 0 ? "\(h)小时\(mm)分" : "\(h)小时"
        }
        return en ? "\(mm)m" : "\(mm)分钟"
    }

    private func statsText(forTag tag: Int) -> (title: String, body: String) {
        let en = L == .english
        let cal = Calendar.current
        let now = Date()
        // All periods honor the 5am workday boundary (跨夜算前一天)
        let cutoff = TimeInterval(DutyManager.dayCutoffHour * 3600)
        func shifted(_ di: DateInterval) -> DateInterval {
            DateInterval(start: di.start.addingTimeInterval(cutoff), end: di.end.addingTimeInterval(cutoff))
        }
        let fallbackInterval = DutyManager.workdayInterval(containing: now)
        let interval: DateInterval
        let title: String
        switch tag {
        case 1:
            interval = DutyManager.weekInterval(containing: now)
            title = en ? "This Week" : "本周工作统计"
        case 2:
            interval = (cal.dateInterval(of: .month, for: now.addingTimeInterval(-cutoff)).map(shifted)) ?? fallbackInterval
            title = en ? "This Month" : "本月工作统计"
        case 3:
            interval = (cal.dateInterval(of: .year, for: now.addingTimeInterval(-cutoff)).map(shifted)) ?? fallbackInterval
            title = en ? "This Year" : "今年工作统计"
        default:
            interval = fallbackInterval
            title = en ? "Today" : "今日工作统计"
        }

        let duty = DutyManager.shared

        // Primary record: auto-tracked work segments (+ the running stretch)
        var segments = duty.segments.filter { interval.contains($0.start) }
        if let stretch = duty.stretchStart, interval.contains(stretch) {
            segments.append(WorkSegment(id: UUID(), start: stretch, end: now, kind: duty.blockKind ?? .mixed, note: en ? "(ongoing)" : "（进行中）", plannedKind: duty.blockKind))
        }
        segments.sort { $0.start < $1.start }
        let workMin = segments.reduce(0) { $0 + $1.durationMinutes }

        // Optional overlay tool: deep focus sessions
        var focus = settings.focusSessions.filter { $0.end != nil && interval.contains($0.start) }
        if let current = focusManager.currentSession, interval.contains(current.start) {
            focus.append(current)
        }
        focus.sort { $0.start < $1.start }
        let deepMin = focus.reduce(0) { $0 + $1.durationMinutes }

        let timeFmt = DateFormatter()
        timeFmt.dateFormat = "HH:mm"
        var lines: [String] = []

        // ── Layer 0: the line for this page's own period, then the lines one
        // level down (week → its days, month → its weeks, year → its months).
        // Days never travel past their week; weeks never past their month.
        if tag == 0 {
            let summary = duty.summary(on: now)
            if !summary.isEmpty {
                lines.append("📝 " + summary)
                lines.append("")
            }
        } else {
            let level: DutyManager.SummaryLevel = tag == 1 ? .week : (tag == 2 ? .month : .year)
            let own = duty.periodSummary(level, containing: now)
            if !own.isEmpty {
                let label = tag == 1 ? (en ? "This week" : "本周") : (tag == 2 ? (en ? "This month" : "本月") : (en ? "This year" : "今年"))
                lines.append("📝 \(label)\(en ? ": " : "：")\(own)")
            }
            let sub = summaryChildLines(level, containing: now)
            if !sub.isEmpty {
                lines.append(tag == 1 ? (en ? "Day by day:" : "每天：") : (tag == 2 ? (en ? "Week by week:" : "每周：") : (en ? "Month by month:" : "每月：")))
                lines.append(contentsOf: sub)
            }
            if !own.isEmpty || !sub.isEmpty { lines.append("") }
        }
        let ledgerLineCount = lines.count

        if tag == 0 {
            // ── Layer 1: boundary (今天的工作边界) ──
            let periods = duty.periodsOn(day: now)
            if let first = periods.first {
                let stillOn = periods.contains { $0.offDuty == nil }
                let lastClosed = periods.compactMap { p in p.offDuty.map { (time: $0, inferred: p.offDutyInferred) } }.max { $0.time < $1.time }
                let offStr: String
                let spanEnd: Date
                if stillOn {
                    offStr = en ? "still on duty" : "仍在上班"
                    spanEnd = now
                } else if let last = lastClosed {
                    offStr = timeFmt.string(from: last.time) + (last.inferred ? "~" : "")
                    spanEnd = last.time
                } else {
                    offStr = "—"
                    spanEnd = now
                }
                lines.append((en ? "On duty " : "上班 ") + timeFmt.string(from: first.onDuty) + " → " + (en ? "off duty " : "下班 ") + offStr)
                let span = max(0, Int(spanEnd.timeIntervalSince(first.onDuty) / 60))
                lines.append("Duty span: " + formatMinutes(span))
                lines.append((en ? "Active work: " : "实际工作：") + formatMinutes(workMin))
                if deepMin > 0 {
                    lines.append("🎯 Deep Focus: " + formatMinutes(deepMin) + (en ? " (\(focus.count)x)" : "（\(focus.count) 次）"))
                }
                let breakMin = duty.breaksOn(day: now).reduce(0) { $0 + max(0, Int((($1.end ?? now).timeIntervalSince($1.start)) / 60)) }
                lines.append((en ? "Break / personal: " : "休息/私人：") + formatMinutes(breakMin))
                if let longest = segments.map({ $0.durationMinutes }).max() {
                    lines.append((en ? "Longest continuous stretch: " : "最长连续在线：") + formatMinutes(longest))
                }
                if !segments.isEmpty {
                    let avg = workMin / segments.count
                    lines.append(en ? "Stretches: \(segments.count) · avg \(formatMinutes(avg))" : "工作段数：\(segments.count) · 平均 \(formatMinutes(avg))")
                }
                lines.append((en ? "Duty blocks: \(periods.count)" : "上班段数：\(periods.count) 段"))
                let reopensFinal = duty.reopensAfterFinal(on: now)
                if duty.finalClockOut(on: now) != nil || reopensFinal > 0 {
                    lines.append((en ? "Reopens after final clock-out: \(reopensFinal)" : "宣布下班后又开工：\(reopensFinal) 次"))
                }

                // ── Day shape bar ──
                let spanSec = spanEnd.timeIntervalSince(first.onDuty)
                if spanSec > 600 {
                    let buckets = 48
                    let step = spanSec / Double(buckets)
                    let breaksToday = duty.breaksOn(day: now)
                    var bar = ""
                    for k in 0..<buckets {
                        let t0 = first.onDuty.addingTimeInterval(Double(k) * step)
                        let t1 = t0.addingTimeInterval(step)
                        func overlaps(_ a: Date, _ b: Date?) -> Bool {
                            a < t1 && (b ?? now) > t0
                        }
                        if segments.contains(where: { overlaps($0.start, $0.end) }) {
                            bar += "█"
                        } else if breaksToday.contains(where: { overlaps($0.start, $0.end) }) {
                            bar += "▓"
                        } else if periods.contains(where: { overlaps($0.onDuty, $0.offDuty) }) {
                            bar += "░"
                        } else {
                            bar += "·"
                        }
                    }
                    lines.append("")
                    lines.append(timeFmt.string(from: first.onDuty) + " " + bar + " " + offStr)
                    lines.append(en ? "█ work  ▓ break  ░ other on-duty  · off duty" : "█ 工作  ▓ 休息  ░ 其他在岗  · 下班")
                }
                lines.append("")
            }
        } else {
            // ── Aggregated boundary stats (趋势) ──
            var days: [Date] = []
            var seen = Set<Date>()
            for p in duty.periods where interval.contains(p.onDuty) {
                let day = DutyManager.workdayKey(for: p.onDuty)
                if seen.insert(day).inserted { days.append(day) }
            }
            var spanSum = 0, spanDays = 0
            var offMinutesSum = 0, offDays = 0
            var reopenSum = 0
            var blocksSum = 0
            for day in days {
                // day is a workday key (00:00); probe inside its 5am window
                let probe = day.addingTimeInterval(cutoff)
                let periods = duty.periodsOn(day: probe)
                guard let first = periods.first else { continue }
                let stillOn = periods.contains { $0.offDuty == nil }
                let closedOffs = periods.compactMap { $0.offDuty }
                let isCurrentWorkday = day == DutyManager.workdayKey(for: now)
                let spanEnd: Date? = stillOn ? (isCurrentWorkday ? now : nil) : closedOffs.max()
                if let e = spanEnd {
                    spanSum += max(0, Int(e.timeIntervalSince(first.onDuty) / 60))
                    spanDays += 1
                }
                if !stillOn, let lastOff = closedOffs.max() {
                    let c = cal.dateComponents([.hour, .minute], from: lastOff)
                    offMinutesSum += (c.hour ?? 0) * 60 + (c.minute ?? 0)
                    offDays += 1
                }
                blocksSum += periods.count
                reopenSum += duty.reopensAfterFinal(on: probe)
            }
            if !days.isEmpty {
                lines.append((en ? "Duty days: \(days.count)" : "上班天数：\(days.count) 天"))
                lines.append((en ? "Avg active work: " : "平均实际工作：") + formatMinutes(workMin / days.count))
                if deepMin > 0 {
                    lines.append((en ? "Deep Focus total: " : "Deep Focus 总计：") + formatMinutes(deepMin))
                }
                if spanDays > 0 {
                    lines.append((en ? "Avg duty span: " : "平均 duty span：") + formatMinutes(spanSum / spanDays))
                }
                if offDays > 0 {
                    let avg = offMinutesSum / offDays
                    lines.append(String(format: en ? "Avg clock-out: %02d:%02d" : "平均下班时间：%02d:%02d", avg / 60, avg % 60))
                }
                lines.append((en ? "Duty blocks: \(blocksSum) total" : "上班段数：共 \(blocksSum) 段"))
                lines.append((en ? "Reopens after final clock-out: \(reopenSum) total" : "宣布下班后又开工：共 \(reopenSum) 次"))
                if !segments.isEmpty {
                    let longest = segments.map { $0.durationMinutes }.max() ?? 0
                    lines.append((en ? "Longest continuous stretch: " : "最长连续在线：") + formatMinutes(longest))
                }
                lines.append("")
            }
        }

        // ── Layer 2: what the work was (工作结构, 粗分类) ──
        if segments.isEmpty && focus.isEmpty {
            lines.append(en ? "Nothing tracked yet." : "还没有记录。")
        } else {
            if tag != 0 && lines.count == ledgerLineCount {
                lines.append((en ? "Active work: " : "实际工作：") + formatMinutes(workMin))
            }
            var kindMinutes: [Int: Int] = [:]
            var kindCounts: [Int: Int] = [:]
            for segment in segments {
                kindMinutes[segment.kind.rawValue, default: 0] += segment.durationMinutes
                kindCounts[segment.kind.rawValue, default: 0] += 1
            }
            for kind in WorkKind.allCases {
                guard let mins = kindMinutes[kind.rawValue], mins > 0 else { continue }
                let count = kindCounts[kind.rawValue] ?? 0
                if en {
                    lines.append("\(kind.emoji) \(kind.displayName(lang: L)): \(formatMinutes(mins)) (\(count)x)")
                } else {
                    lines.append("\(kind.emoji) \(kind.displayName(lang: L))：\(formatMinutes(mins))（\(count) 段）")
                }
            }
            // Blocks declared as something specific: how many stayed on plan
            // (closed segments only — the running one hasn't been confirmed yet)
            let declared = duty.segments.filter { interval.contains($0.start) && ($0.plannedKind ?? .mixed) != .mixed }
            if !declared.isEmpty {
                let drifted = declared.filter { $0.drifted }.count
                lines.append(en
                    ? "Declared blocks: \(declared.count - drifted) as planned · \(drifted) drifted"
                    : "预定区块：按计划 \(declared.count - drifted) 段 · 跑偏 \(drifted) 段")
            }
            lines.append("")
            lines.append(en ? "Log:" : "记录：")

            let dayTimeFmt = DateFormatter()
            dayTimeFmt.dateFormat = "MM-dd HH:mm"

            func segmentLine(_ segment: WorkSegment, withDate: Bool) -> String {
                let startStr = withDate ? dayTimeFmt.string(from: segment.start) : timeFmt.string(from: segment.start)
                let endStr = timeFmt.string(from: segment.end)
                var line = "\(startStr)–\(endStr)  \(segment.kind.emoji) \(segment.kind.displayName(lang: L))  \(formatMinutes(segment.durationMinutes))"
                if !segment.note.isEmpty { line += "  「\(segment.note)」" }
                if segment.drifted, let planned = segment.plannedKind {
                    line += en ? "  (planned \(planned.emoji))" : "  （计划 \(planned.emoji)）"
                }
                return line
            }

            if tag == 0 {
                for segment in segments {
                    lines.append(segmentLine(segment, withDate: false))
                }
                if !focus.isEmpty {
                    lines.append("")
                    lines.append("🎯 Deep Focus:")
                    for session in focus {
                        let endStr = session.end.map { timeFmt.string(from: $0) } ?? (en ? "now" : "现在")
                        var line = "\(timeFmt.string(from: session.start))–\(endStr)  \(formatMinutes(session.durationMinutes))"
                        if !session.note.isEmpty { line += "  「\(session.note)」" }
                        if session.end == nil { line += en ? "  (ongoing)" : "（进行中）" }
                        lines.append(line)
                    }
                }
            } else {
                let unit: Calendar.Component = (tag == 3) ? .month : .day
                var totals: [Date: Int] = [:]
                for segment in segments {
                    let key = DutyManager.workdayKey(for: segment.start)
                    let bucket: Date
                    if unit == .day {
                        bucket = key
                    } else {
                        guard let b = cal.dateInterval(of: unit, for: key)?.start else { continue }
                        bucket = b
                    }
                    totals[bucket, default: 0] += segment.durationMinutes
                }
                let bucketFmt = DateFormatter()
                bucketFmt.locale = Locale(identifier: en ? "en_US" : "zh_CN")
                bucketFmt.dateFormat = tag == 3 ? (en ? "MMM" : "M月") : "MM-dd EEE"
                for key in totals.keys.sorted() {
                    lines.append("\(bucketFmt.string(from: key))  \(en ? "work" : "工作") \(formatMinutes(totals[key] ?? 0))")
                }
                if tag == 1 {
                    lines.append("")
                    for segment in segments {
                        lines.append(segmentLine(segment, withDate: true))
                    }
                }
            }
        }

        return (title, lines.joined(separator: "\n"))
    }

    @objc private func openWorkStats() {
        let en = L == .english
        if statsWindow == nil {
            let win = NSWindow(
                contentRect: NSRect(x: 0, y: 0, width: 520, height: 440),
                styleMask: [.titled, .closable],
                backing: .buffered,
                defer: false
            )
            win.isReleasedWhenClosed = false
            win.level = .floating
            win.center()
            let content = NSView(frame: NSRect(x: 0, y: 0, width: 520, height: 440))
            let seg = NSSegmentedControl(
                labels: en ? ["Today", "Week", "Month", "Year"] : ["今日", "本周", "本月", "今年"],
                trackingMode: .selectOne,
                target: self,
                action: #selector(statsPeriodChanged(_:))
            )
            seg.selectedSegment = 0
            seg.frame = NSRect(x: 20, y: 402, width: 230, height: 26)
            content.addSubview(seg)
            statsSegment = seg
            let editButton = NSButton(title: "", target: self, action: #selector(editStatsSummary))
            editButton.bezelStyle = .rounded
            editButton.frame = NSRect(x: 255, y: 400, width: 135, height: 30)
            content.addSubview(editButton)
            statsEditButton = editButton
            // Week page only: go back and fix any day that isn't packed yet
            let daysButton = NSButton(title: en ? "Edit days..." : "补写每天...", target: self, action: #selector(editEarlierDays))
            daysButton.bezelStyle = .rounded
            daysButton.frame = NSRect(x: 390, y: 400, width: 115, height: 30)
            content.addSubview(daysButton)
            statsDaysButton = daysButton
            let scroll = NSScrollView(frame: NSRect(x: 20, y: 20, width: 480, height: 372))
            scroll.hasVerticalScroller = true
            scroll.borderType = .bezelBorder
            scroll.autoresizingMask = [.width, .height]
            let tv = NSTextView(frame: NSRect(x: 0, y: 0, width: 465, height: 372))
            tv.isEditable = false
            tv.font = NSFont.monospacedSystemFont(ofSize: 12, weight: .regular)
            tv.minSize = NSSize(width: 0, height: 372)
            tv.maxSize = NSSize(width: CGFloat.greatestFiniteMagnitude, height: CGFloat.greatestFiniteMagnitude)
            tv.isVerticallyResizable = true
            tv.autoresizingMask = [.width]
            tv.textContainer?.widthTracksTextView = true
            scroll.documentView = tv
            content.addSubview(scroll)
            statsTextView = tv
            win.contentView = content
            statsWindow = win
        }
        refreshStatsWindow()
        NSApp.activate(ignoringOtherApps: true)
        statsWindow?.makeKeyAndOrderFront(nil)
    }

    @objc private func statsPeriodChanged(_ sender: NSSegmentedControl) {
        refreshStatsWindow()
    }

    private func refreshStatsWindow() {
        guard let win = statsWindow, let tv = statsTextView, let seg = statsSegment else { return }
        let result = statsText(forTag: max(0, seg.selectedSegment))
        win.title = result.title
        let en = L == .english
        let titles = en
            ? ["📝 Today's line...", "📝 This week's line...", "📝 This month's line...", "📝 This year's line..."]
            : ["📝 写今日一句...", "📝 写本周一句...", "📝 写本月一句...", "📝 写今年一句..."]
        statsEditButton?.title = titles[min(3, max(0, seg.selectedSegment))]
        statsDaysButton?.isHidden = seg.selectedSegment != 1
        tv.string = result.body
    }

    // MARK: - Focus HUD (猫头上的专注状态)

    private func showFocusHUD() {
        hideFocusHUD()
        let win = NSWindow(
            contentRect: NSRect(x: 0, y: 0, width: 230, height: 46),
            styleMask: .borderless,
            backing: .buffered,
            defer: false
        )
        win.isOpaque = false
        win.backgroundColor = .clear
        win.level = .floating
        win.hasShadow = false
        win.ignoresMouseEvents = true
        win.collectionBehavior = [.canJoinAllSpaces]
        let card = NSView(frame: NSRect(x: 0, y: 0, width: 230, height: 46))
        card.wantsLayer = true
        card.layer?.backgroundColor = NSColor.white.withAlphaComponent(0.92).cgColor
        card.layer?.cornerRadius = 10
        let label = NSTextField(labelWithString: "")
        label.font = .monospacedDigitSystemFont(ofSize: 11, weight: .medium)
        label.textColor = .black
        label.backgroundColor = .clear
        label.drawsBackground = false
        label.isBezeled = false
        label.alignment = .center
        label.maximumNumberOfLines = 2
        label.lineBreakMode = .byTruncatingTail
        label.frame = NSRect(x: 6, y: 4, width: 218, height: 38)
        card.addSubview(label)
        win.contentView = card
        catWindow.addChildWindow(win, ordered: .above)
        focusHUDWindow = win
        focusHUDLabel = label
        focusHUDTimer = commonTimer(1, repeats: true) { [weak self] _ in
            self?.updateFocusHUD()
        }
        updateFocusHUD()
    }

    private func hideFocusHUD() {
        focusHUDTimer?.invalidate()
        focusHUDTimer = nil
        if let win = focusHUDWindow {
            catWindow?.removeChildWindow(win)
            win.orderOut(nil)
        }
        focusHUDWindow = nil
        focusHUDLabel = nil
    }

    private func repositionFocusHUD() {
        guard let win = focusHUDWindow else { return }
        let catFrame = catWindow.frame
        let size = win.frame.size
        win.setFrame(NSRect(x: catFrame.midX - size.width / 2, y: catFrame.maxY + 6, width: size.width, height: size.height), display: false)
    }

    private func updateFocusHUD() {
        guard let session = focusManager.currentSession else {
            hideFocusHUD()
            return
        }
        guard focusHUDWindow != nil, let label = focusHUDLabel else { return }
        let en = L == .english
        let elapsedSec = max(0, Int(Date().timeIntervalSince(session.start)))
        let timeStr: String
        if let planned = session.plannedMinutes {
            let remain = max(0, planned * 60 - elapsedSec)
            timeStr = (en ? "left " : "剩 ") + String(format: "%02d:%02d", remain / 60, remain % 60)
        } else {
            timeStr = (en ? "elapsed " : "已 ") + String(format: "%02d:%02d", elapsedSec / 60, elapsedSec % 60)
        }
        var text = "🎯 Deep Focus · \(timeStr)"
        if !session.note.isEmpty { text += "\n「\(session.note)」" }
        label.stringValue = text
        repositionFocusHUD()
    }

    // MARK: - Duty (上/下班 envelope)

    private func ensureOnDutyForWork() -> Bool {
        let duty = DutyManager.shared
        if duty.isOnDuty { return true }
        if duty.hasClockedOutToday && !duty.hasFinalClockOutToday {
            // stepped out earlier, coming back is a normal new duty block
            duty.clockIn()
            return true
        }
        let en = L == .english
        let alert = NSAlert()
        if duty.hasFinalClockOutToday {
            alert.messageText = en ? "You said you were done for today." : "你已经宣布今天结束了。"
            alert.informativeText = en ? "Work anyway? This counts as reopening after your final clock-out." : "还是要工作吗？这会记为「宣布下班后又开工」。"
            alert.addButton(withTitle: en ? "Start anyway" : "重新开工")
        } else {
            alert.messageText = en ? "Start workday?" : "开始今天的上班？"
            alert.informativeText = en ? "This records today's on-duty time." : "确认后记录今天的上班时间。"
            alert.addButton(withTitle: en ? "Clock in" : "上班打卡")
        }
        alert.addButton(withTitle: en ? "Cancel" : "取消")
        guard runAlertFront(alert) == .alertFirstButtonReturn else { return false }
        duty.clockIn()
        return true
    }

    @objc private func clockInFromMenu() {
        let duty = DutyManager.shared
        guard !duty.isOnDuty else { return }
        let en = L == .english
        if duty.hasFinalClockOutToday {
            let alert = NSAlert()
            alert.messageText = en ? "You said you were done for today." : "你已经宣布今天结束了。"
            alert.informativeText = en ? "Clock in again? This counts as reopening after your final clock-out." : "重新上班吗？这会记为「宣布下班后又开工」。"
            alert.addButton(withTitle: en ? "Clock in" : "重新上班")
            alert.addButton(withTitle: en ? "Cancel" : "取消")
            guard runAlertFront(alert) == .alertFirstButtonReturn else { return }
        }
        clockInWithIntent(title: en ? "Clock in — what is this block for?" : "上班打卡——这段时间主要做什么？")
    }

    // Clock in with the block declared up front; false = cancelled, nothing recorded
    @discardableResult
    private func clockInWithIntent(title: String, cancelTitle: String? = nil) -> Bool {
        let en = L == .english
        guard let (kind, note) = askBlockIntent(title: title, confirmTitle: en ? "Clock in" : "上班打卡", cancelTitle: cancelTitle) else { return false }
        let duty = DutyManager.shared
        duty.clockIn()
        duty.setBlock(kind: kind, note: note)
        playRandomSound()
        refreshMenu()
        updateFocusMenuBar()
        announceBlock()
        return true
    }

    // Up-front declaration: what is this block for? Mixed preselected (Enter
    // confirms), digit keys pick a kind. nil = cancelled.
    private func askBlockIntent(title: String, confirmTitle: String, cancelTitle: String? = nil) -> (WorkKind, String)? {
        let en = L == .english
        let alert = NSAlert()
        alert.messageText = title
        alert.informativeText = en
            ? "One kind of work per block. Press 1–5 to pick, Enter to start; use Switch Block when you move on."
            : "一段只干一类事。按 1–5 直接选，回车开始；中途要换就点「切换区块」。"
        alert.addButton(withTitle: confirmTitle)
        let cancel = alert.addButton(withTitle: cancelTitle ?? (en ? "Cancel" : "取消"))
        cancel.keyEquivalent = "\u{1b}"

        let kinds = WorkKind.plannable
        let rowH: CGFloat = 24
        let picker = BlockPickerView(frame: NSRect(x: 0, y: 0, width: 300, height: CGFloat(kinds.count) * rowH + 34))
        for (i, kind) in kinds.enumerated() {
            let radio = NSButton(radioButtonWithTitle: "\(i + 1)   \(kind.emoji) \(kind.displayName(lang: L))",
                                 target: picker, action: #selector(BlockPickerView.radioClicked(_:)))
            radio.tag = i
            radio.frame = NSRect(x: 0, y: picker.frame.height - CGFloat(i + 1) * rowH, width: 300, height: rowH)
            radio.state = i == 0 ? .on : .off
            picker.addSubview(radio)
            picker.radios.append(radio)
        }
        let noteField = NSTextField(string: "")
        noteField.placeholderString = en ? "what exactly? (optional)" : "具体做什么（可选）"
        noteField.frame = NSRect(x: 0, y: 0, width: 300, height: 24)
        picker.addSubview(noteField)
        picker.noteField = noteField
        picker.cancelButton = cancel
        alert.accessoryView = picker
        // The picker (not the note field) takes the keys first, so 1–5 select
        alert.window.initialFirstResponder = picker

        guard runAlertFront(alert) == .alertFirstButtonReturn else { return nil }
        return (kinds[picker.selectedIndex], noteField.stringValue.trimmingCharacters(in: .whitespaces))
    }

    // Light toast so the declared block is seen once on the cat, then lives in the menu bar
    private func announceBlock() {
        guard settings.globalMode != .superDND else { return }
        showSoftToast((L == .english ? "This block: " : "这段：") + blockLabel(noteLimit: 16))
    }

    // Moving on to something else is an explicit act: the old block is logged
    // as declared and a new one starts now
    @objc private func switchBlockFromMenu() {
        let duty = DutyManager.shared
        guard duty.isOnDuty, !duty.isOnBreak else { return }
        let en = L == .english
        guard let (kind, note) = askBlockIntent(title: en ? "Switch block — what's next?" : "切换区块——接下来做什么？", confirmTitle: en ? "Switch" : "切换") else { return }
        if kind == duty.blockKind && note == duty.blockNote { return }
        if let start = duty.stretchStart, Date().timeIntervalSince(start) < 60 {
            // declared a moment ago → a correction, not a new block
        } else {
            duty.closeStretch()
            duty.stretchStart = Date()
        }
        duty.setBlock(kind: kind, note: note)
        refreshMenu()
        updateFocusMenuBar()
        announceBlock()
    }

    // Light post-hoc labeling — Mixed preselected, Enter confirms
    private func askSegmentKind(minutes: Int, note: String = "") -> (WorkKind, String) {
        let en = L == .english
        let alert = NSAlert()
        alert.messageText = en ? "What was this mostly? (\(formatMinutes(minutes)))" : "这一段主要在干什么？（\(formatMinutes(minutes))）"
        alert.informativeText = en ? "Rough is fine — Enter for Mixed, or pick TBD and fill later." : "粗略就行——直接回车默认 Mixed，懒得想就选待定。"
        alert.addButton(withTitle: en ? "Log" : "记录")
        let container = NSView(frame: NSRect(x: 0, y: 0, width: 300, height: 62))
        let popup = NSPopUpButton(frame: NSRect(x: 0, y: 34, width: 300, height: 26))
        for kind in WorkKind.allCases {
            popup.addItem(withTitle: "\(kind.emoji) \(kind.displayName(lang: L))")
        }
        container.addSubview(popup)
        let noteField = NSTextField(string: note)
        noteField.placeholderString = en ? "note (optional)" : "备注（可选）"
        noteField.frame = NSRect(x: 0, y: 0, width: 300, height: 24)
        container.addSubview(noteField)
        alert.accessoryView = container
        _ = runAlertFront(alert)
        let idx = max(0, min(popup.indexOfSelectedItem, WorkKind.allCases.count - 1))
        return (WorkKind.allCases[idx], noteField.stringValue)
    }

    @objc private func startBreakFromMenu() {
        let duty = DutyManager.shared
        guard duty.isOnDuty, !duty.isOnBreak else { return }
        if focusManager.currentSession != nil {
            _ = focusManager.stop()
            hideFocusHUD()
        }
        closeStretchWithPrompt()
        duty.startBreak()
        refreshMenu()
        updateFocusMenuBar()
    }

    @objc private func endBreakFromMenu() {
        let en = L == .english
        let duty = DutyManager.shared
        guard duty.isOnBreak else { return }
        // "Back to work" the morning after: that break belongs to a day that
        // was never clocked out. Settle it; today starts with a fresh clock-in.
        if duty.staleOpenPeriod() != nil {
            checkStaleDutyOnLaunch()
            return
        }
        guard let (kind, note) = askBlockIntent(title: en ? "Back to work — what is this block for?" : "回来工作——这段时间主要做什么？", confirmTitle: en ? "Resume" : "开始") else { return }
        duty.endBreak()
        duty.stretchStart = Date()
        duty.setBlock(kind: kind, note: note)
        refreshMenu()
        updateFocusMenuBar()
        announceBlock()
    }

    // MARK: - Backfill punch (补打卡)

    // HH:mm (minutes since midnight) → Date in the current workday;
    // times before the 5am cutoff belong to the small hours after midnight
    private func dateInCurrentWorkday(minutes: Int) -> Date {
        let window = DutyManager.workdayInterval(containing: Date())
        let midnight = Calendar.current.startOfDay(for: window.start)
        var date = midnight.addingTimeInterval(TimeInterval(minutes * 60))
        if minutes < DutyManager.dayCutoffHour * 60 { date = date.addingTimeInterval(86400) }
        return date
    }

    private func backfillTimeError(_ message: String) {
        let alert = NSAlert()
        alert.messageText = L == .english ? "Can't use that time" : "这个时间不行"
        alert.informativeText = message
        alert.addButton(withTitle: "OK")
        runAlertFront(alert)
    }

    // One dialog, both ends: the user punches whenever they remember, so
    // neither time is locked against the other beyond "out ≥ in" — and even
    // that is fixed in place, with both fields still on screen.
    @objc private func backfillPunchDialog() {
        let en = L == .english
        let duty = DutyManager.shared
        let timeFmt = DateFormatter()
        timeFmt.dateFormat = "HH:mm"
        // Yesterday's block still open → settle it first; otherwise this dialog
        // would be editing yesterday's block with today's times
        checkStaleDutyOnLaunch()
        let today = duty.periodsOn(day: Date())
        let target = duty.openPeriod ?? today.last

        var inText = target.map { timeFmt.string(from: $0.onDuty) }
            ?? String(format: "%02d:%02d", settings.workWindowStart / 60, settings.workWindowStart % 60)
        var outText = target?.offDuty.map { timeFmt.string(from: $0) } ?? ""
        var isFinal = target?.offDutyFinal ?? true

        while true {
            let alert = NSAlert()
            alert.messageText = en ? "Backfill punch" : "补打卡"
            var info: String
            if let t = target {
                info = en
                    ? "Editing the block that started at \(timeFmt.string(from: t.onDuty))\(t.offDuty == nil ? " (still on duty)" : "")."
                    : "修改的是 \(timeFmt.string(from: t.onDuty)) 开始的这段上班\(t.offDuty == nil ? "（还在班上）" : "")。"
            } else {
                info = en ? "No punch today yet — enter when you actually started." : "今天还没打卡——填实际开始的时间。"
            }
            info += en
                ? "\nEither time may move earlier or later. Leave clock-out blank if you're still working. Time pulled earlier counts as work; anything after the clock-out is trimmed."
                : "\n两个时间都可以改早或改晚；还在上班就把下班留空。往前补的时段记为工作，下班之后多记的会裁掉。"
            alert.informativeText = info
            alert.addButton(withTitle: en ? "Save" : "保存")
            alert.addButton(withTitle: en ? "Cancel" : "取消")

            let container = NSView(frame: NSRect(x: 0, y: 0, width: 280, height: 86))
            let inLabel = NSTextField(labelWithString: en ? "Clock-in" : "上班")
            inLabel.frame = NSRect(x: 0, y: 60, width: 70, height: 20)
            let inField = NSTextField(string: inText)
            inField.placeholderString = "HH:mm"
            inField.frame = NSRect(x: 76, y: 58, width: 90, height: 24)
            let outLabel = NSTextField(labelWithString: en ? "Clock-out" : "下班")
            outLabel.frame = NSRect(x: 0, y: 32, width: 70, height: 20)
            let outField = NSTextField(string: outText)
            outField.placeholderString = en ? "blank = still working" : "留空 = 还在上班"
            outField.frame = NSRect(x: 76, y: 30, width: 180, height: 24)
            let finalBox = NSButton(checkboxWithTitle: en ? "Final clock-out for today" : "这是今天最后一次下班", target: nil, action: nil)
            finalBox.state = isFinal ? .on : .off
            finalBox.frame = NSRect(x: 0, y: 2, width: 280, height: 20)
            container.addSubview(inLabel)
            container.addSubview(inField)
            container.addSubview(outLabel)
            container.addSubview(outField)
            container.addSubview(finalBox)
            alert.accessoryView = container
            alert.window.initialFirstResponder = inField

            guard runAlertFront(alert) == .alertFirstButtonReturn else { return }
            inText = inField.stringValue.trimmingCharacters(in: .whitespaces)
            outText = outField.stringValue.trimmingCharacters(in: .whitespaces)
            isFinal = finalBox.state == .on

            guard let inMin = parseHHMM(inText) else {
                backfillTimeError(en ? "Clock-in: use HH:mm, e.g. 09:15" : "上班时间请用 HH:mm 格式，例如 09:15")
                continue
            }
            let clockIn = dateInCurrentWorkday(minutes: inMin)
            guard clockIn <= Date() else {
                backfillTimeError(en ? "Clock-in \(inText) hasn't happened yet." : "上班时间 \(inText) 还没到呢。")
                continue
            }
            var clockOut: Date? = nil
            if !outText.isEmpty {
                guard let outMin = parseHHMM(outText) else {
                    backfillTimeError(en ? "Clock-out: use HH:mm, e.g. 18:30" : "下班时间请用 HH:mm 格式，例如 18:30")
                    continue
                }
                let out = dateInCurrentWorkday(minutes: outMin)
                guard out <= Date() else {
                    backfillTimeError(en ? "Clock-out \(outText) hasn't happened yet." : "下班时间 \(outText) 还没到呢。")
                    continue
                }
                guard out >= clockIn else {
                    backfillTimeError(en
                        ? "Clock-out \(outText) is before clock-in \(inText). Adjust either one."
                        : "下班 \(outText) 比上班 \(inText) 还早，改一下其中一个就行。")
                    continue
                }
                clockOut = out
            }

            if clockOut != nil, focusManager.currentSession != nil {
                _ = focusManager.stop(at: clockOut!)
                hideFocusHUD()
            }
            _ = duty.applyBackfill(clockIn: clockIn, clockOut: clockOut, final: isFinal)
            refreshMenu()
            updateFocusMenuBar()
            return
        }
    }

    // MARK: - Day summary (今日一句)

    // One line on what today was mostly about. Pre-filled with what's already
    // there, so a second clock-out the same day edits instead of overwriting.
    private func daySummaryField() -> NSTextField {
        let en = L == .english
        let field = NSTextField(string: DutyManager.shared.summary(on: Date()))
        field.placeholderString = en
            ? "Today in one line (optional) — e.g. submitted the manuscript"
            : "今天主要做了什么？一句话（可选）例：交了稿件"
        field.frame = NSRect(x: 0, y: 0, width: 320, height: 24)
        return field
    }

    // Menu + stats "Today" page: always today's line. Earlier days are edited
    // from the stats "Week" page or the Monday wrap-up.
    @objc private func editDaySummary() {
        let en = L == .english
        let alert = NSAlert()
        alert.messageText = en ? "Today in one line" : "今日一句"
        alert.informativeText = en
            ? "What was today mostly about? Anything counts — work, a finished craft, a real rest."
            : "今天主要做了什么？什么都算——工作、做完的手工、好好休息。"
        alert.addButton(withTitle: en ? "Save" : "保存")
        alert.addButton(withTitle: en ? "Cancel" : "取消")
        let field = daySummaryField()
        alert.accessoryView = field
        alert.window.initialFirstResponder = field
        guard runAlertFront(alert) == .alertFirstButtonReturn else { return }
        DutyManager.shared.setSummary(field.stringValue, on: Date())
        refreshStatsWindow()
    }

    @objc private func editEarlierDays() {
        runSummaryEditor(days: DutyManager.shared.editableSummaryDays())
        refreshStatsWindow()
    }

    // Stats window button: edits the line of whichever page is showing
    @objc private func editStatsSummary() {
        switch statsSegment?.selectedSegment ?? 0 {
        case 1: editPeriodSummary(.week)
        case 2: editPeriodSummary(.month)
        case 3: editPeriodSummary(.year)
        default: editDaySummary()
        }
    }

    private func editPeriodSummary(_ level: DutyManager.SummaryLevel) {
        let en = L == .english
        let duty = DutyManager.shared
        let now = Date()
        let alert = NSAlert()
        switch level {
        case .week:
            alert.messageText = en ? "This week in one line" : "本周一句"
            alert.informativeText = en ? "It stays editable until next Monday's wrap-up." : "下周一打包之前都可以改。"
        case .month:
            alert.messageText = en ? "This month in one line" : "本月一句"
            alert.informativeText = en ? "It stays editable until the wrap-up on the 1st." : "下个月 1 号打包之前都可以改。"
        case .year:
            alert.messageText = en ? "This year in one line" : "今年一句"
            alert.informativeText = en ? "It stays editable until the New Year wrap-up." : "明年元旦打包之前都可以改。"
        }
        alert.addButton(withTitle: en ? "Save" : "保存")
        alert.addButton(withTitle: en ? "Cancel" : "取消")
        let field = NSTextField(string: duty.periodSummary(level, containing: now))
        field.frame = NSRect(x: 0, y: 0, width: 320, height: 24)
        alert.accessoryView = field
        alert.window.initialFirstResponder = field
        guard runAlertFront(alert) == .alertFirstButtonReturn else { return }
        duty.setPeriodSummary(field.stringValue, level, containing: now)
        refreshStatsWindow()
    }

    // The lines one level below a period: a week's days, a month's weeks, a year's months
    private func summaryChildLines(_ level: DutyManager.SummaryLevel, containing date: Date) -> [String] {
        let en = L == .english
        let duty = DutyManager.shared
        switch level {
        case .week:
            let fmt = DateFormatter()
            fmt.locale = Locale(identifier: en ? "en_US" : "zh_CN")
            fmt.dateFormat = "MM-dd EEE"
            return duty.summaries(in: DutyManager.weekInterval(containing: date)).map { "\(fmt.string(from: $0.day))  \($0.text)" }
        case .month:
            let fmt = DateFormatter()
            fmt.dateFormat = "MM-dd"
            return duty.weekSummaries(inMonthOf: date).map { entry in
                let sunday = Calendar.current.date(byAdding: .day, value: 6, to: entry.monday) ?? entry.monday
                return "\(fmt.string(from: entry.monday))~\(fmt.string(from: sunday))  \(entry.text)"
            }
        case .year:
            return duty.monthSummaries(inYearOf: date).map { en ? "\(DateFormatter().shortMonthSymbols[$0.month - 1])  \($0.text)" : "\($0.month)月  \($0.text)" }
        }
    }

    private func summaryDayTitle(_ day: Date) -> String {
        let en = L == .english
        let fmt = DateFormatter()
        fmt.locale = Locale(identifier: en ? "en_US" : "zh_CN")
        fmt.dateFormat = en ? "EEE MMM d" : "M月d日 EEE"
        let day = DutyManager.workdayKey(for: day)
        var title = fmt.string(from: day)
        let today = DutyManager.workdayKey(for: Date())
        if day == today {
            title += en ? " (today)" : "（今天）"
        } else if let y = Calendar.current.date(byAdding: .day, value: -1, to: today), day == y {
            title += en ? " (yesterday)" : "（昨天）"
        }
        return title
    }

    // Pick a day (newest first), write or change its line. Switching days keeps
    // what was typed; Save writes every day touched. Days already closed by a
    // weekly recap never show up here.
    private func runSummaryEditor(days: [Date]) {
        let en = L == .english
        let duty = DutyManager.shared
        guard !days.isEmpty else { return }
        let alert = NSAlert()
        alert.messageText = en ? "One line per day" : "每天一句"
        alert.informativeText = en
            ? "What was the day mostly about? Anything counts — work, a finished craft, a real rest.\nA week closes after its Monday recap."
            : "那天主要做了什么？什么都算——工作、做完的手工、好好休息。\n每周一回顾之后，上一周就定稿不能再改。"
        alert.addButton(withTitle: en ? "Save" : "保存")
        alert.addButton(withTitle: en ? "Cancel" : "取消")
        let container = NSView(frame: NSRect(x: 0, y: 0, width: 320, height: 58))
        let popup = NSPopUpButton(frame: NSRect(x: 0, y: 32, width: 320, height: 26), pullsDown: false)
        for day in days {
            let mark = duty.summary(on: day).isEmpty ? "" : "  ✓"
            popup.addItem(withTitle: summaryDayTitle(day) + mark)
        }
        popup.target = self
        popup.action = #selector(summaryEditorDayChanged(_:))
        container.addSubview(popup)
        let field = NSTextField(string: duty.summary(on: days[0]))
        field.placeholderString = en ? "e.g. submitted the manuscript" : "例：交了稿件"
        field.frame = NSRect(x: 0, y: 0, width: 320, height: 24)
        container.addSubview(field)
        summaryEditorDays = days
        summaryEditorDrafts = [:]
        summaryEditorIndex = 0
        summaryEditorField = field
        alert.accessoryView = container
        alert.window.initialFirstResponder = field
        guard runAlertFront(alert) == .alertFirstButtonReturn else { return }
        summaryEditorDrafts[summaryEditorIndex] = field.stringValue
        for (index, text) in summaryEditorDrafts where days.indices.contains(index) {
            duty.setSummary(text, on: days[index])
        }
    }

    @objc private func summaryEditorDayChanged(_ sender: NSPopUpButton) {
        guard let field = summaryEditorField else { return }
        summaryEditorDrafts[summaryEditorIndex] = field.stringValue
        summaryEditorIndex = sender.indexOfSelectedItem
        guard summaryEditorDays.indices.contains(summaryEditorIndex) else { return }
        field.stringValue = summaryEditorDrafts[summaryEditorIndex]
            ?? DutyManager.shared.summary(on: summaryEditorDays[summaryEditorIndex])
    }

    // MARK: - Wrap-ups (周一打包上周 / 1 号打包上月 / 元旦打包去年)

    // Each wrap-up shows the lines one level down, takes one line for the
    // period itself, and freezes both. Order matters: last week is packed
    // before last month, last month before last year.
    private func checkWrapUps() {
        let duty = DutyManager.shared
        guard !idlePromptActive, !isReminding, NSApp.modalWindow == nil else { return }
        if let deferred = weeklyRecapDeferredAt, Date().timeIntervalSince(deferred) < 3600 { return }

        if let week = duty.pendingRecapWeek() {
            let inside = week.start.addingTimeInterval(3600)
            // Nothing happened that week (app unused): close it quietly
            let hadDuty = duty.periods.contains { $0.onDuty >= week.start && $0.onDuty < week.end }
            if duty.summaries(in: week).isEmpty && !hadDuty && duty.periodSummary(.week, containing: inside).isEmpty {
                duty.markWrapped(.week, containing: inside)
            } else if !runWrapUp(.week, containing: inside) {
                return
            }
        }
        for level in [DutyManager.SummaryLevel.month, .year] {
            guard let inside = duty.pendingWrap(level) else { continue }
            if summaryChildLines(level, containing: inside).isEmpty && duty.periodSummary(level, containing: inside).isEmpty {
                duty.markWrapped(level, containing: inside)
            } else if !runWrapUp(level, containing: inside) {
                return
            }
        }
    }

    // false = "later" (nothing frozen; ask again in an hour)
    private func runWrapUp(_ level: DutyManager.SummaryLevel, containing inside: Date) -> Bool {
        idlePromptActive = true
        defer { idlePromptActive = false }
        let en = L == .english
        let duty = DutyManager.shared
        let cal = Calendar.current
        let day = DutyManager.workdayKey(for: inside)
        var draft = duty.periodSummary(level, containing: inside)
        while true {
            let children = summaryChildLines(level, containing: inside)
            let alert = NSAlert()
            let placeholder: String
            var body: String
            switch level {
            case .week:
                alert.messageText = en ? "Wrap up last week" : "打包上周"
                body = children.isEmpty ? (en ? "No daily lines were written last week." : "上周没有留下每天的记录。") : children.joined(separator: "\n")
                body += en
                    ? "\n\nPut the week in one line. Once packed, last week's days and this line are final."
                    : "\n\n用一句话收下这一周。打包之后，上周每天的记录和这一句都定稿，不能再改。"
                placeholder = en ? "Last week in one line (optional)" : "上周用一句话说（可选）"
            case .month:
                let m = cal.component(.month, from: day)
                alert.messageText = en ? "Wrap up last month" : "打包上个月（\(m)月）"
                body = children.isEmpty ? (en ? "No weekly lines for that month." : "这个月没有留下每周的记录。") : children.joined(separator: "\n")
                body += en
                    ? "\n\nPut the month in one line. Once packed, it is final."
                    : "\n\n用一句话收下这个月。打包之后就定稿，不能再改。"
                placeholder = en ? "Last month in one line (optional)" : "上个月用一句话说（可选）"
            case .year:
                let y = cal.component(.year, from: day)
                alert.messageText = en ? "Wrap up \(y)" : "打包 \(y) 年"
                body = children.isEmpty ? (en ? "No monthly lines for that year." : "这一年没有留下每月的记录。") : children.joined(separator: "\n")
                body += en
                    ? "\n\nPut the year in one line. Once packed, it is final."
                    : "\n\n用一句话收下这一年。打包之后就定稿，不能再改。"
                placeholder = en ? "The year in one line (optional)" : "这一年用一句话说（可选）"
            }
            alert.informativeText = body
            alert.addButton(withTitle: en ? "Pack it" : "打包收下")
            if level == .week {
                alert.addButton(withTitle: en ? "Fill in days first..." : "先补写每天...")
            }
            alert.addButton(withTitle: en ? "Later" : "稍后再看")
            let field = NSTextField(string: draft)
            field.placeholderString = placeholder
            field.frame = NSRect(x: 0, y: 0, width: 340, height: 24)
            alert.accessoryView = field
            alert.window.initialFirstResponder = field
            let response = runAlertFront(alert)
            draft = field.stringValue
            if response == .alertFirstButtonReturn {
                duty.setPeriodSummary(draft, level, containing: inside)
                duty.markWrapped(level, containing: inside)
                weeklyRecapDeferredAt = nil
                refreshStatsWindow()
                return true
            }
            if level == .week && response == .alertSecondButtonReturn {
                let days = DutyManager.workdays(in: DutyManager.weekInterval(containing: inside))
                runSummaryEditor(days: days.reversed().filter { !duty.isSummaryLocked($0) })
                continue
            }
            // Keep what was typed so "later" doesn't lose it
            duty.setPeriodSummary(draft, level, containing: inside)
            weeklyRecapDeferredAt = Date()
            return false
        }
    }

    @objc private func clockOutFromMenu() {
        let en = L == .english
        let duty = DutyManager.shared
        guard duty.isOnDuty else { return }
        let active = todayActiveMinutes()
        let segCount = duty.segmentsOn(day: Date()).count + (duty.stretchStart != nil ? 1 : 0)
        let alert = NSAlert()
        alert.messageText = en ? "Clock out?" : "下班打卡？"
        var infoText = en
            ? "Today: \(formatMinutes(active)) across \(segCount) stretches."
            : "今天：\(formatMinutes(active)) · \(segCount) 段。"
        infoText += en ? "\nIs this your final clock-out today?" : "\n这是今天最后一次下班吗？"
        alert.informativeText = infoText
        alert.addButton(withTitle: en ? "Done for today" : "今天到此结束")
        alert.addButton(withTitle: en ? "Stepping out (may return)" : "暂时下班（可能还回来）")
        alert.addButton(withTitle: en ? "Cancel" : "取消")
        let summaryField = daySummaryField()
        alert.accessoryView = summaryField
        alert.window.initialFirstResponder = summaryField
        let isFinal: Bool
        switch runAlertFront(alert) {
        case .alertFirstButtonReturn: isFinal = true
        case .alertSecondButtonReturn: isFinal = false
        default: return
        }
        duty.setSummary(summaryField.stringValue, on: Date())
        _ = focusManager.stop()
        hideFocusHUD()
        closeStretchWithPrompt()
        duty.clockOut(final: isFinal)
        refreshMenu()
        updateFocusMenuBar()
        playRandomSound()
        if isFinal {
            // 收工: show today's report instead of an animation
            statsSegment?.selectedSegment = 0
            openWorkStats()
        }
    }

    // MARK: - Idle detection & overwork nudges

    private func systemIdleSeconds() -> TimeInterval {
        let types: [CGEventType] = [.mouseMoved, .keyDown, .leftMouseDown, .rightMouseDown, .scrollWheel, .leftMouseDragged]
        return types.map { CGEventSource.secondsSinceLastEventType(.combinedSessionState, eventType: $0) }.min() ?? 0
    }

    private func checkIdleState() {
        let duty = DutyManager.shared
        guard duty.isOnDuty else {
            idleCandidateStart = nil
            idleLongPromptShown = false
            return
        }
        settings.workHeartbeat = Date()
        guard !idlePromptActive, !isReminding else { return }

        let idle = systemIdleSeconds()
        if !duty.isOnBreak {
            if idle >= 30 * 60 {
                if idleCandidateStart == nil {
                    idleCandidateStart = Date().addingTimeInterval(-idle)
                }
                if idle >= 2 * 3600 && !idleLongPromptShown, let start = idleCandidateStart {
                    idleLongPromptShown = true
                    promptLongIdle(since: start)
                }
            } else if let start = idleCandidateStart {
                idleCandidateStart = nil
                idleLongPromptShown = false
                let minutes = Int(Date().timeIntervalSince(start) / 60)
                if minutes >= 30 {
                    promptIdleClassification(since: start, minutes: minutes)
                }
            }
        } else if duty.staleOpenPeriod() != nil {
            // Went on break last night and never clocked out; now it's a new
            // workday. Once the user is back at the keyboard, settle yesterday
            // first instead of asking "still on break?" about a 10-hour break.
            if idle < 120 { checkStaleDutyOnLaunch() }
        } else if let currentBreak = duty.openBreak {
            // On break, but the keyboard/mouse look busy → probably forgot to resume
            let breakMin = Int(Date().timeIntervalSince(currentBreak.start) / 60)
            let nudgedRecently = lastBreakNudgeAt.map { Date().timeIntervalSince($0) < 30 * 60 } ?? false
            if breakMin >= 30, idle < 120, !nudgedRecently {
                lastBreakNudgeAt = Date()
                promptBreakActivity(minutes: breakMin)
            }
        }
    }

    private func promptBreakActivity(minutes: Int) {
        idlePromptActive = true
        defer { idlePromptActive = false }
        let en = L == .english
        NSApp.activate(ignoringOtherApps: true)
        let alert = NSAlert()
        alert.messageText = en ? "Still on break?" : "还在休息吗？"
        alert.informativeText = en
            ? "You've been on break for \(formatMinutes(minutes)), but the keyboard/mouse look busy — forgot to resume?"
            : "已经休息 \(formatMinutes(minutes)) 了，但键鼠一直在动——是不是忘了点「回来工作」？"
        alert.addButton(withTitle: en ? "I've been working (count it as work)" : "其实一直在工作（这段算工作）")
        alert.addButton(withTitle: en ? "Resume from now" : "现在回来工作")
        alert.addButton(withTitle: en ? "Still on break" : "还在休息")
        let duty = DutyManager.shared
        switch runAlertFront(alert) {
        case .alertFirstButtonReturn:
            duty.convertOpenBreakToWork()
        case .alertSecondButtonReturn:
            endBreakFromMenu()
        default:
            break
        }
        refreshMenu()
        updateFocusMenuBar()
    }

    // Came back after 30+ min away: was that a break, or slow work (waiting on a model)?
    private func promptIdleClassification(since start: Date, minutes: Int) {
        idlePromptActive = true
        defer { idlePromptActive = false }
        let en = L == .english
        NSApp.activate(ignoringOtherApps: true)
        let alert = NSAlert()
        alert.messageText = en ? "Away for \(formatMinutes(minutes))" : "刚才离开了 \(formatMinutes(minutes))"
        alert.informativeText = en ? "Count it as a break, or were you still working (waiting, reading)?" : "这段算休息，还是其实在工作（等模型、看材料）？"
        alert.addButton(withTitle: en ? "It was a break" : "算休息")
        alert.addButton(withTitle: en ? "I was working" : "在工作")
        let response = runAlertFront(alert)
        guard response == .alertFirstButtonReturn else { return }
        let duty = DutyManager.shared
        if focusManager.currentSession != nil {
            _ = focusManager.stop(at: start)
            hideFocusHUD()
        }
        // An interruption, not a decision to stop: the declared block carries on
        if let stretch = duty.stretchStart, stretch < start {
            duty.closeStretch(at: start, keepBlock: true)
        } else {
            duty.stretchStart = nil
        }
        duty.insertBreak(from: start, to: Date())
        duty.stretchStart = Date()
        refreshMenu()
        updateFocusMenuBar()
    }

    // Gone 2h+: offer to end the day, but never auto clock-out
    private func promptLongIdle(since start: Date) {
        idlePromptActive = true
        defer { idlePromptActive = false }
        let en = L == .english
        let timeFmt = DateFormatter()
        timeFmt.dateFormat = "HH:mm"
        NSApp.activate(ignoringOtherApps: true)
        let alert = NSAlert()
        alert.messageText = en ? "Looks like you've been gone a while." : "你似乎离开很久了。"
        alert.informativeText = en
            ? "No activity for 2h+. End the workday? Clock-out would be recorded as \(timeFmt.string(from: start))."
            : "已经 2 小时以上没有活动。结束今天吗？下班时间会记为 \(timeFmt.string(from: start))。"
        alert.addButton(withTitle: en ? "Clock out (done for today)" : "下班（今天结束）")
        alert.addButton(withTitle: en ? "It was a break, I'm back" : "算休息，我回来了")
        alert.addButton(withTitle: en ? "Still working" : "还在工作")
        let duty = DutyManager.shared
        switch runAlertFront(alert) {
        case .alertFirstButtonReturn:
            if focusManager.currentSession != nil {
                _ = focusManager.stop(at: start)
                hideFocusHUD()
            }
            if let stretch = duty.stretchStart, stretch < start {
                duty.closeStretch(at: start)
            } else {
                duty.stretchStart = nil
            }
            duty.clockOut(at: start, final: true)
        case .alertSecondButtonReturn:
            if focusManager.currentSession != nil {
                _ = focusManager.stop(at: start)
                hideFocusHUD()
            }
            if let stretch = duty.stretchStart, stretch < start {
                duty.closeStretch(at: start, keepBlock: true)
            } else {
                duty.stretchStart = nil
            }
            duty.insertBreak(from: start, to: Date())
            duty.stretchStart = Date()
        default:
            break
        }
        idleCandidateStart = nil
        idleLongPromptShown = false
        refreshMenu()
        updateFocusMenuBar()
    }


    // Also runs mid-session: the app often stays open overnight, so "forgot to
    // clock out" can't only be a launch-time check.
    private func checkStaleDutyOnLaunch() {
        let duty = DutyManager.shared
        guard let stale = duty.staleOpenPeriod() else { return }
        idlePromptActive = true
        defer { idlePromptActive = false }
        let en = L == .english
        let cal = Calendar.current
        let staleWindow = DutyManager.workdayInterval(containing: stale.onDuty)
        let segmentEnds = settings.workSegments
            .filter { staleWindow.contains($0.start) }
            .map { $0.end }
        let sessionEnds = settings.focusSessions
            .filter { staleWindow.contains($0.start) }
            .compactMap { $0.end }
        let fallback = (segmentEnds + sessionEnds).max() ?? stale.onDuty
        let timeFmt = DateFormatter()
        timeFmt.dateFormat = "HH:mm"
        let dayFmt = DateFormatter()
        dayFmt.locale = Locale(identifier: en ? "en_US" : "zh_CN")
        dayFmt.dateFormat = "MM-dd"
        NSApp.activate(ignoringOtherApps: true)
        let alert = NSAlert()
        alert.messageText = en ? "You didn't clock out on \(dayFmt.string(from: stale.onDuty))." : "\(dayFmt.string(from: stale.onDuty)) 忘记下班打卡了。"
        alert.informativeText = en
            ? "On duty since \(timeFmt.string(from: stale.onDuty)), no clock-out recorded."
            : "当天 \(timeFmt.string(from: stale.onDuty)) 上班，没有记录下班时间。"
        alert.addButton(withTitle: en ? "Use last session end (\(timeFmt.string(from: fallback)))" : "用最后一段工作结束时间（\(timeFmt.string(from: fallback))）")
        alert.addButton(withTitle: en ? "Set time manually..." : "手动输入...")
        let response = runAlertFront(alert)
        if response == .alertFirstButtonReturn {
            duty.close(id: stale.id, at: fallback, inferred: true)
        } else {
            let manual = NSAlert()
            manual.messageText = en ? "Clock-out time (HH:mm)" : "下班时间（HH:mm）"
            manual.addButton(withTitle: en ? "Save" : "保存")
            manual.addButton(withTitle: en ? "Cancel" : "取消")
            let field = NSTextField(string: timeFmt.string(from: fallback))
            field.frame = NSRect(x: 0, y: 0, width: 100, height: 24)
            manual.accessoryView = field
            if runAlertFront(manual) == .alertFirstButtonReturn,
               let parsed = parseHHMM(field.stringValue) {
                // HH:mm within the logical workday: times before 5am belong to the next calendar day
                let midnight = cal.startOfDay(for: staleWindow.start)
                var date = midnight.addingTimeInterval(TimeInterval(parsed * 60))
                if parsed < DutyManager.dayCutoffHour * 60 { date = date.addingTimeInterval(86400) }
                duty.close(id: stale.id, at: date, inferred: false)
            } else {
                duty.close(id: stale.id, at: fallback, inferred: true)
            }
        }
        refreshMenu()
        updateFocusMenuBar()
    }

    private func parseHHMM(_ str: String) -> Int? {
        let parts = str.split(separator: ":")
        guard parts.count == 2, let h = Int(parts[0]), let m = Int(parts[1]),
              (0...23).contains(h), (0...59).contains(m) else { return nil }
        return h * 60 + m
    }

    @objc private func openWorkWindowSettings() {
        let en = L == .english
        let alert = NSAlert()
        alert.messageText = en ? "Preferred Work Window" : "工作时间窗"
        alert.informativeText = en
            ? "A reference window, never automatic: at the start the cat asks \"Start workday?\"; at the end it asks whether to clock out. Nothing is recorded without your confirmation."
            : "只是参考窗口，不会自动打卡：到点提醒「开始上班？」，超时提醒「还没下班哦」，都需要你确认。"
        alert.addButton(withTitle: en ? "Save" : "保存")
        alert.addButton(withTitle: en ? "Cancel" : "取消")
        let container = NSView(frame: NSRect(x: 0, y: 0, width: 300, height: 92))
        let enableCheck = NSButton(checkboxWithTitle: en ? "Enable window reminders" : "启用时间窗提醒", target: nil, action: nil)
        enableCheck.frame = NSRect(x: 0, y: 64, width: 280, height: 24)
        enableCheck.state = settings.workWindowEnabled ? .on : .off
        container.addSubview(enableCheck)
        func mm(_ v: Int) -> String { String(format: "%02d:%02d", v / 60, v % 60) }
        let startLabel = NSTextField(labelWithString: en ? "Start:" : "开始:")
        startLabel.frame = NSRect(x: 0, y: 34, width: 60, height: 24)
        container.addSubview(startLabel)
        let startField = NSTextField(string: mm(settings.workWindowStart))
        startField.frame = NSRect(x: 65, y: 34, width: 70, height: 24)
        container.addSubview(startField)
        let endLabel = NSTextField(labelWithString: en ? "End:" : "结束:")
        endLabel.frame = NSRect(x: 145, y: 34, width: 60, height: 24)
        container.addSubview(endLabel)
        let endField = NSTextField(string: mm(settings.workWindowEnd))
        endField.frame = NSRect(x: 210, y: 34, width: 70, height: 24)
        container.addSubview(endField)
        alert.accessoryView = container
        guard runAlertFront(alert) == .alertFirstButtonReturn else { return }
        settings.workWindowEnabled = enableCheck.state == .on
        if let v = parseHHMM(startField.stringValue) { settings.workWindowStart = v }
        if let v = parseHHMM(endField.stringValue) { settings.workWindowEnd = v }
        refreshMenu()
    }

    private func checkWorkWindow() {
        guard settings.workWindowEnabled, !isReminding else { return }
        let cal = Calendar.current
        let now = Date()
        let comps = cal.dateComponents([.hour, .minute], from: now)
        let nowMin = (comps.hour ?? 0) * 60 + (comps.minute ?? 0)
        let today = cal.startOfDay(for: now)
        let duty = DutyManager.shared
        let en = L == .english
        if nowMin >= settings.workWindowStart && nowMin < settings.workWindowStart + 5
            && promptedWindowStartDay != today && !duty.isOnDuty && !duty.hasClockedOutToday {
            promptedWindowStartDay = today
            // Clocks in only if confirmed
            clockInWithIntent(title: en ? "Work window started — clock in? What is this block for?" : "到工作时间了，开始上班？这段主要做什么？",
                              cancelTitle: en ? "Not yet" : "先不")
        }
        if nowMin >= settings.workWindowEnd && nowMin < settings.workWindowEnd + 5
            && promptedWindowEndDay != today && duty.isOnDuty {
            promptedWindowEndDay = today
            NSApp.activate(ignoringOtherApps: true)
            clockOutFromMenu()
        }
    }

    // MARK: - Actions

    @objc private func toggleCat() {
        if catWindow.isVisible { catWindow.orderOut(nil) }
        else { catWindow.orderFrontRegardless() }
    }

    @objc private func setMode(_ sender: NSMenuItem) {
        guard let mode = GlobalMode(rawValue: sender.tag) else { return }
        settings.globalMode = mode
        refreshMenu()
    }

    @objc private func toggleReminderItem(_ sender: NSMenuItem) {
        let items = settings.reminders
        guard sender.tag < items.count else { return }
        settings.toggleReminder(id: items[sender.tag].id)
        reminderManager.rebuildTimers()
        refreshMenu()
    }

    @objc private func toggleAlwaysOnTop() {
        settings.alwaysOnTop.toggle()
        catWindow.level = settings.alwaysOnTop ? .floating : .normal
        for paw in pawPrintWindows { paw.level = catWindow.level }
        refreshMenu()
    }

    @objc private func toggleWalking() {
        settings.walkingEnabled.toggle()
        refreshMenu()
    }

    @objc private func toggleSound() {
        settings.soundEnabled.toggle()
        refreshMenu()
    }

    @objc private func toggleLaunchAtLogin() {
        settings.launchAtLogin.toggle()
        refreshMenu()
    }

    @objc private func catScaleChanged(_ sender: NSSlider) {
        settings.catScale = sender.doubleValue
        // Cached frames were downsampled for the old scale; re-decode at the new one
        CatFrames.clearCache()
        if usingPNG, let pf = CatFrames.pngFrames(for: catState, group: currentSpriteGroup, action: currentActionName), !pf.isEmpty {
            resizeCatWindow(for: pf[0])
        }
    }

    // MARK: - Skins

    private func populateSkinMenu(_ skinMenu: NSMenu) {
        let en = L == .english
        skinMenu.removeAllItems()
        let current = settings.skinName
        for name in CatFrames.listSkins() {
            let title = name == CatFrames.defaultSkinName ? (en ? "Default (built-in)" : "默认（内置）") : name
            let item = NSMenuItem(title: title, action: #selector(selectSkin(_:)), keyEquivalent: "")
            item.target = self
            item.representedObject = name
            item.state = name == current ? .on : .off
            skinMenu.addItem(item)
        }
        skinMenu.addItem(.separator())
        let openItem = NSMenuItem(title: en ? "Open Skins Folder…" : "打开皮肤文件夹…", action: #selector(openSkinsFolder), keyEquivalent: "")
        openItem.target = self
        skinMenu.addItem(openItem)
    }

    @objc private func selectSkin(_ sender: NSMenuItem) {
        guard let name = sender.representedObject as? String, name != settings.skinName else { return }
        settings.skinName = name
        applySkinChange()
        refreshMenu()
    }

    @objc private func openSkinsFolder() {
        let dir = CatFrames.ensureSkinsRootDir()
        NSWorkspace.shared.activateFileViewerSelecting([URL(fileURLWithPath: dir)])
    }

    // Reload frames for the current state from the newly selected skin, the
    // same way catScaleChanged re-decodes, and re-run the window layout since
    // another skin may have a different aspect ratio (or no PNGs at all).
    private func applySkinChange() {
        CatFrames.clearCache()
        if catState == .custom {
            idleCounter = 0
            setCatState(.idle)
        }
        currentSpriteGroup = CatFrames.randomGroup(for: catState, action: currentActionName)
        frameIndex = 0
        if let pf = CatFrames.pngFrames(for: catState, group: currentSpriteGroup, action: currentActionName), !pf.isEmpty {
            usingPNG = true
            catTextField.isHidden = true
            catImageView.isHidden = false
            catImageView.image = pf[0]
            // During a hard reminder the window is deliberately enlarged;
            // leave that frame alone and let dismiss restore it.
            if originalCatWindowFrame == nil && catState != .dragged {
                resizeCatWindow(for: pf[0])
            }
        } else {
            usingPNG = false
            catImageView.image = nil
            catImageView.isHidden = true
            catTextField.isHidden = false
            catTextField.stringValue = CatFrames.frames(for: catState)[0]
            if originalCatWindowFrame == nil && catState != .dragged {
                catWindow.setContentSize(defaultCatWindowSize)
                catWindowSize = defaultCatWindowSize
                layoutCatContent()
            }
        }
        catImageView.pixelArtOverride = CatFrames.pixelArtOverride()
        catImageView.needsDisplay = true
        startFrameAnimation()
        refreshAppIcons()
    }

    // Only the menu bar icon follows the skin; the Dock icon stays the app's own
    private func refreshAppIcons() {
        if let icon = CatFrames.customIcon() ?? NSImage(named: "AppIcon") {
            icon.size = NSSize(width: 18, height: 18)
            statusItem.button?.image = icon
        }
    }

    @objc private func setLanguage(_ sender: NSMenuItem) {
        guard let lang = AppLanguage(rawValue: sender.tag) else { return }
        settings.language = lang
        statsWindow?.orderOut(nil)
        statsWindow = nil
        statsTextView = nil
        statsSegment = nil
        refreshMenu()
    }

    @objc private func quitApp() {
        NSApp.terminate(nil)
    }
}

extension AppDelegate: ReminderManagerDelegate {
    func reminderTriggered(_ item: ReminderItem, strength: ReminderStrength) {
        showReminder(item, strength: strength)
    }
}

extension AppDelegate: AlarmManagerDelegate {
    func alarmTriggered(_ alarm: AlarmItem, strength: ReminderStrength) {
        let pseudo = ReminderItem(
            id: alarm.id,
            name: alarm.name,
            shortMessage: alarm.message,
            urgentMessage: "⏰ \(alarm.message)",
            intervalMinutes: 0,
            enabled: true
        )
        if strength == .hard {
            guard !isReminding else { return }
            activeHardAlarmItem = alarm
            showHardReminder(pseudo)
        } else {
            showSoftReminder(pseudo)
        }
    }
}


// Accessory view of the block picker. It is the dialog's first responder so
// digit keys / arrows choose a kind; Tab moves on to the note field.
private final class BlockPickerView: NSView {
    var radios: [NSButton] = []
    weak var noteField: NSTextField?
    weak var cancelButton: NSButton?

    override var acceptsFirstResponder: Bool { true }

    var selectedIndex: Int { radios.firstIndex { $0.state == .on } ?? 0 }

    func select(_ index: Int) {
        guard radios.indices.contains(index) else { return }
        for (i, radio) in radios.enumerated() { radio.state = i == index ? .on : .off }
    }

    @objc func radioClicked(_ sender: NSButton) { select(sender.tag) }

    override func keyDown(with event: NSEvent) {
        switch event.keyCode {
        case 36, 76:  // Return / keypad Enter
            window?.defaultButtonCell?.performClick(self)
        case 48:      // Tab
            window?.makeFirstResponder(noteField)
        case 53:      // Esc
            cancelButton?.performClick(self)
        case 125:     // ↓
            select(min(selectedIndex + 1, radios.count - 1))
        case 126:     // ↑
            select(max(selectedIndex - 1, 0))
        default:
            if let n = Int(event.charactersIgnoringModifiers ?? ""), (1...radios.count).contains(n) {
                select(n - 1)
            } else {
                super.keyDown(with: event)
            }
        }
    }
}

extension AppDelegate: NSMenuDelegate {
    func menuWillOpen(_ menu: NSMenu) {
        if let skinMenu = skinSubmenu, menu === skinMenu {
            // External skins can be dropped in while the app runs — rescan
            populateSkinMenu(skinMenu)
            return
        }
        dutyStatusMenuItem?.title = dutyStatusLine()
        dutyTodayMenuItem?.title = todayWorkLine()
        updateFocusMenuBar()
    }
}

extension AppDelegate: FocusManagerDelegate {
    func focusSessionTimeUp(_ session: FocusSession) {
        hideFocusHUD()
        refreshMenu()
        updateFocusMenuBar()
        showFocusEndNotification(session)
    }
}
