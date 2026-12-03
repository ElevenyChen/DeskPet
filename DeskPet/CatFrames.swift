import Cocoa

struct CatFrames {

    // MARK: - Skins

    // A "skin" is a folder with the same <state>/[group/]N.png layout as the
    // built-in Sprites/. The built-in assets are the "default" skin; external
    // skins live in ~/Library/Application Support/DeskPet/Skins/<name>/ so
    // third-party artwork never has to enter the repo or the app bundle, and
    // adding one needs no rebuild.
    static let defaultSkinName = "default"

    private static let builtinSpritesDir: String? = {
        Bundle.main.resourcePath.map { $0 + "/Sprites" }
    }()

    static var skinsRootDir: String {
        let base = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask).first
            ?? URL(fileURLWithPath: NSHomeDirectory() + "/Library/Application Support")
        return base.appendingPathComponent("DeskPet/Skins").path
    }

    /// Creates the external skins folder if needed and returns its path.
    @discardableResult
    static func ensureSkinsRootDir() -> String {
        let dir = skinsRootDir
        let fm = FileManager.default
        try? fm.createDirectory(atPath: dir, withIntermediateDirectories: true)
        let readme = dir + "/README.txt"
        if !fm.fileExists(atPath: readme) {
            try? skinsReadme.write(toFile: readme, atomically: true, encoding: .utf8)
        }
        return dir
    }

    static let skinsReadme = """
    DeskPet Skins
    =============

    Each subfolder here is one skin. Pick it from the menu bar: Skin > <folder name>.
    Nothing here is part of the app, so you can drop in artwork you are not
    allowed to redistribute. No rebuild or restart is needed.

    LAYOUT
    ------
        <skin name>/
          skin.json            optional, see below
          idle/                REQUIRED - the skin is only listed if idle/ has frames
          lying_down/          lying down (dozing, no zzZ)
          sleeping/            optional - deep sleep poses (the app overlays zzZ);
                               without it sleeping reuses lying_down/ in the same pose
          walk_left/           side view walking left
          walk_right/          side view walking right
          reminder/            reminder / alert pose
          dragged/             picked up by the mouse
          attacking/           claw swipe after many clicks (falls back to "!")
          icon/0.png           optional, menu bar icon (Dock icon stays default)
          paw_print/0.png      optional, footprint while walking
          <anything else>/     EXTRA ACTIONS - played at random while idle

    Frames are 0.png, 1.png, 2.png ... (00.png / 000.png also work), up to 64
    per folder. A folder may instead hold subfolders ("action groups"), each
    with its own 0.png, 1.png ...; one group is picked at random each time.
    Any missing core folder falls back the way the built-in cat does.
    Small pixel-art frames are upscaled with crisp nearest-neighbor.

    skin.json (optional)
    --------------------
        {
          "aliases": {
            "sleep": "lying_down",      // your folder name -> core state it provides
            "celebrate": "reminder",
            "peek": "dragged",
            "running_left": "walk_left"
          },
          "extras": {
            "coding":  { "weight": 5, "duration": 15, "frameInterval": 0.5 },
            "loading": { "weight": 3, "duration": 10, "wiggle": true },
            "yawn":    { "when": "before_sleep", "frameInterval": 0.35 },
            "stretch": { "when": "after_sleep",  "frameInterval": 0.35 },
            "unused":  { "weight": 0 }
          },
          "states": { "idle": { "frameInterval": 0.1 } },   // per-core-state frame speed
          "rendering": "smooth",                             // or "pixel"; omit = automatic
          "scale": 0.6,                                      // window size multiplier
          "reminderScale": 2                                 // strong-reminder zoom (default 3)
        }

    - Core states: idle, lying_down, sleeping, walk_left, walk_right, reminder,
      dragged, attacking.
    - Every other folder with frames is an extra action even without skin.json
      (defaults: weight 2, duration 90 s, 0.5 s per frame, no wiggle).
    - weight: relative chance per 5-second idle tick (walking around is 6). 0 disables.
    - duration: seconds before the cat returns to idle (+/- 20% jitter).
    - frameInterval: seconds per frame.
    - wiggle: shuffle a little left/right while the action plays.
    - when: "idle" (default) plays at random while idle. "before_sleep" plays
      when the cat is about to fall asleep, "after_sleep" when it wakes up on
      its own; these are transitions, never picked at random. With several
      folders on the same "when", weight picks one.
    - loop: false plays the frames once and moves on (duration is ignored).
      Defaults to true for "idle" actions and false for transitions.
      A before_sleep folder may hold groups named like the lying_down groups
      (yawn/front/, yawn/side/) to match the pose the cat is lying in.
    - Folders named in "aliases" are core states, never extras.
    - states: per core state, "frameInterval" in seconds (GIF-derived frames
      usually want 0.1; the built-in cat uses 0.25-1.0).
    - rendering: "pixel" forces crisp nearest-neighbor upscaling, "smooth"
      forces interpolation. Omitted = nearest only when upscaled 2x or more.
    - scale: multiplies the cat window size for this skin (0.2 - 3). Frames that
      fill their canvas edge to edge look big next to the built-in cat; 0.5-0.7
      usually matches.
    - reminderScale: how much the cat grows during a strong reminder (1 - 5,
      default 3). Edge-to-edge frames usually want 2.
    - icon/0.png is used for the menu bar icon only; the Dock icon stays the app's own.
    """

    /// Directory of the skin currently selected in settings. Falls back to the
    /// built-in skin when the external folder has gone missing.
    private static var spritesDir: String? {
        let name = SettingsManager.shared.skinName
        if name != defaultSkinName {
            let dir = "\(skinsRootDir)/\(name)"
            var isDir: ObjCBool = false
            if FileManager.default.fileExists(atPath: dir, isDirectory: &isDir), isDir.boolValue {
                return dir
            }
        }
        return builtinSpritesDir
    }

    /// Default skin plus every external folder that has an idle/ folder with
    /// at least one frame (flat or in an action group).
    static func listSkins() -> [String] {
        var skins = [defaultSkinName]
        let fm = FileManager.default
        guard let names = try? fm.contentsOfDirectory(atPath: skinsRootDir) else { return skins }
        for name in names.sorted() where !name.hasPrefix(".") && name != defaultSkinName {
            let dir = "\(skinsRootDir)/\(name)"
            var isDir: ObjCBool = false
            guard fm.fileExists(atPath: dir, isDirectory: &isDir), isDir.boolValue else { continue }
            // idle/ may be provided under another name via skin.json aliases
            if resolveCoreDir(base: dir, canonical: "idle") != nil {
                skins.append(name)
            }
        }
        return skins
    }

    /// Folder with frames for core state `canonical` inside skin `base`:
    /// the canonical folder itself, else a skin.json alias that targets it.
    private static func resolveCoreDir(base: String, canonical: String) -> String? {
        let direct = "\(base)/\(canonical)"
        if hasFrames(in: direct) { return direct }
        if let aliases = manifest(for: base).aliases {
            for (folder, target) in aliases.sorted(by: { $0.key < $1.key }) where target == canonical {
                let candidate = "\(base)/\(folder)"
                if hasFrames(in: candidate) { return candidate }
            }
        }
        return nil
    }

    // Uncached existence check (listSkins runs on menu open; avoid decoding)
    private static func hasFrames(in dir: String) -> Bool {
        let fm = FileManager.default
        if framePath(in: dir, index: 0) != nil { return true }
        guard let contents = try? fm.contentsOfDirectory(atPath: dir) else { return false }
        for name in contents where !name.hasPrefix(".") {
            if framePath(in: "\(dir)/\(name)", index: 0) != nil { return true }
        }
        return false
    }

    // MARK: - Skin manifest (skin.json) — two-layer action library
    //
    // Layer 1, core states, are fixed in code (coreFolderNames) and a skin
    // provides them by folder name, or maps its own folder names onto them
    // via "aliases": {"sleep": "lying_down"}.
    // Layer 2, extras, are data: every other folder with frames becomes a
    // random idle-time action, optionally tuned under "extras".

    struct ExtraAction {
        let name: String                 // folder name under the skin root
        let weight: Int                  // relative chance per idle tick (walking = 6)
        let duration: TimeInterval       // seconds before returning to idle
        let frameInterval: TimeInterval  // seconds per frame
        let wiggle: Bool                 // shuffle left/right while playing (like the built-in "playing")
        let loop: Bool                   // false = play the frames once, then move on (duration unused)
        let trigger: Trigger             // when the behavior loop plays it
    }

    /// skin.json "when": random idle-time action, or a transition played
    /// right before falling asleep / right after waking up.
    enum Trigger: String {
        case idle
        case beforeSleep = "before_sleep"
        case afterSleep = "after_sleep"
    }

    private struct SkinManifest: Decodable {
        struct Extra: Decodable {
            var weight: Double?
            var duration: Double?
            var frameInterval: Double?
            var wiggle: Bool?
            var loop: Bool?
            var when: String?
        }
        struct State: Decodable {
            var frameInterval: Double?
        }
        var aliases: [String: String]?
        var extras: [String: Extra]?
        // Per core-state overrides, e.g. "states": {"idle": {"frameInterval": 0.1}}
        var states: [String: State]?
        // "pixel" forces nearest-neighbor upscaling, "smooth" forces interpolation;
        // omitted = automatic (nearest only when the frame is upscaled ≥ 2×)
        var rendering: String?
        // Multiplies the cat window size for this skin (0.2 ... 3); frames
        // that fill their canvas edge-to-edge usually want < 1
        var scale: Double?
        // How much the window grows for a strong reminder (default 3)
        var reminderScale: Double?
    }

    static let coreFolderNames: Set<String> = [
        "idle", "lying_down", "sleeping", "walk_left", "walk_right", "reminder", "dragged", "attacking", "clicked",
    ]
    // Not actions: single-image assets
    private static let reservedFolderNames: Set<String> = ["icon", "paw_print"]

    private static var manifestCache: [String: SkinManifest] = [:]
    private static var extrasCache: [String: [ExtraAction]] = [:]
    private static var stateDirCache: [String: String] = [:]

    private static func manifest(for skinDir: String) -> SkinManifest {
        if let m = manifestCache[skinDir] { return m }
        var m = SkinManifest()
        let path = skinDir + "/skin.json"
        if let data = FileManager.default.contents(atPath: path) {
            do {
                m = try JSONDecoder().decode(SkinManifest.self, from: data)
            } catch {
                NSLog("DeskPet: ignoring invalid skin.json at %@: %@", path, "\(error)")
            }
        }
        manifestCache[skinDir] = m
        return m
    }

    /// Extra actions the active skin offers: every top-level folder with
    /// frames that is neither a core state, a reserved folder, nor an alias
    /// source. Defaults: weight 2, duration 90s, 0.5s/frame, no wiggle,
    /// looping idle-time action. weight 0 in skin.json disables a folder.
    static func extraActions() -> [ExtraAction] {
        guard let base = spritesDir else { return [] }
        if let cached = extrasCache[base] { return cached }
        let m = manifest(for: base)
        let aliasSources = Set(m.aliases?.keys.map { $0 } ?? [])
        let fm = FileManager.default
        var result: [ExtraAction] = []
        if let names = try? fm.contentsOfDirectory(atPath: base) {
            for name in names.sorted() where !name.hasPrefix(".") {
                if coreFolderNames.contains(name) || reservedFolderNames.contains(name) || aliasSources.contains(name) {
                    continue
                }
                let dir = "\(base)/\(name)"
                var isDir: ObjCBool = false
                guard fm.fileExists(atPath: dir, isDirectory: &isDir), isDir.boolValue, hasFrames(in: dir) else { continue }
                let spec = m.extras?[name]
                let weight = Int((spec?.weight ?? 2).rounded())
                guard weight > 0 else { continue }
                let trigger = spec?.when.flatMap { Trigger(rawValue: $0.lowercased()) } ?? .idle
                result.append(ExtraAction(
                    name: name,
                    weight: weight,
                    duration: max(1, spec?.duration ?? 90),
                    frameInterval: max(0.05, spec?.frameInterval ?? 0.5),
                    wiggle: spec?.wiggle ?? false,
                    loop: spec?.loop ?? (trigger == .idle),
                    trigger: trigger
                ))
            }
        }
        extrasCache[base] = result
        return result
    }

    /// Extras the behavior loop picks from at random while the cat is idle.
    static func idleActions() -> [ExtraAction] {
        extraActions().filter { $0.trigger == .idle }
    }

    /// Transition to play for `trigger` (weighted pick when the skin has
    /// several), nil when the skin has none.
    static func transitionAction(_ trigger: Trigger) -> ExtraAction? {
        let candidates = extraActions().filter { $0.trigger == trigger }
        var roll = Int.random(in: 0..<max(1, candidates.reduce(0) { $0 + $1.weight }))
        for c in candidates {
            if roll < c.weight { return c }
            roll -= c.weight
        }
        return nil
    }

    /// Seconds per frame the skin asks for a core state, if skin.json says so.
    static func frameInterval(for state: CatState) -> TimeInterval? {
        guard let base = spritesDir, state != .custom, let states = manifest(for: base).states else { return nil }
        var spec = states[folderName(for: state)]
        // Sleeping on borrowed lying_down frames keeps that folder's speed
        if spec?.frameInterval == nil, state == .sleeping, sleepingSharesLyingFrames {
            spec = states["lying_down"]
        }
        guard let v = spec?.frameInterval, v > 0 else { return nil }
        return max(0.05, v)
    }

    /// True when the skin has no sleeping/ frames of its own, so sleeping
    /// shows lying_down/ (same folder, same action groups).
    static var sleepingSharesLyingFrames: Bool {
        guard let base = spritesDir else { return true }
        return resolveCoreDir(base: base, canonical: "sleeping") == nil
    }

    /// Window size multiplier the skin asks for (skin.json "scale"), default 1.
    static func skinScale() -> CGFloat {
        guard let base = spritesDir, let v = manifest(for: base).scale, v > 0 else { return 1 }
        return CGFloat(min(3, max(0.2, v)))
    }

    /// Strong-reminder enlargement factor (skin.json "reminderScale"), default 3.
    static func reminderScale() -> CGFloat {
        guard let base = spritesDir, let v = manifest(for: base).reminderScale, v > 0 else { return 3 }
        return CGFloat(min(5, max(1, v)))
    }

    /// true = force nearest-neighbor, false = force smooth, nil = automatic.
    static func pixelArtOverride() -> Bool? {
        guard let base = spritesDir, let r = manifest(for: base).rendering?.lowercased() else { return nil }
        switch r {
        case "pixel", "nearest": return true
        case "smooth", "linear": return false
        default: return nil
        }
    }

    /// Directory holding frames for `state` (or for the custom action
    /// `action` when state == .custom). Core states resolve to their canonical
    /// folder, else to a skin.json alias folder that targets it.
    private static func frameDir(for state: CatState, action: String?) -> String? {
        guard let base = spritesDir else { return nil }
        if state == .custom {
            guard let action = action else { return nil }
            return "\(base)/\(action)"
        }
        let canonical = folderName(for: state)
        let key = "\(base)|\(canonical)"
        if let cached = stateDirCache[key] { return cached }
        var dir = resolveCoreDir(base: base, canonical: canonical)
        if dir == nil, state == .sleeping {
            dir = resolveCoreDir(base: base, canonical: "lying_down")
        }
        let resolved = dir ?? "\(base)/\(canonical)"
        stateDirCache[key] = resolved
        return resolved
    }

    // MARK: - PNG Loading

    static func folderName(for state: CatState) -> String {
        switch state {
        case .idle, .watchingUser, .lookingOut: return "idle"
        case .lyingDown: return "lying_down"
        case .sleeping: return "sleeping"  // frameDir falls back to lying_down
        case .walkingRight: return "walk_right"
        case .walkingLeft: return "walk_left"
        case .reminder: return "reminder"
        case .dragged: return "dragged"
        case .clicked: return "clicked"
        case .attacking: return "attacking"
        case .custom: return "idle"  // real folder comes from the action name
        }
    }

    // Sprites never change while the app runs (adding files requires a clean
    // build anyway), so cache everything — the animation timer calls
    // pngFrames() every tick, and decoding PNGs from disk per frame was
    // burning constant CPU and churning RAM. Main-thread only, no locking.
    // Keys are absolute directory paths, so switching skins never collides.
    private static var frameCache: [String: [NSImage]?] = [:]
    private static var groupsCache: [String: [String]] = [:]
    private static var pawPrintCache: NSImage??

    // Source PNGs are 1536×1024 but the cat window is only ~160pt × catScale;
    // caching full-size decoded bitmaps cost ~300MB. Downsample at load to
    // what the screen actually needs and cache only the small version.
    private static var targetLongEdge: CGFloat {
        let screenScale = NSScreen.main?.backingScaleFactor ?? 2
        return max(320, 160 * CGFloat(SettingsManager.shared.catScale) * screenScale)
    }

    // Call when catScale or the skin changes so frames re-decode
    static func clearCache() {
        frameCache.removeAll()
        groupsCache.removeAll()
        pawPrintCache = nil
        manifestCache.removeAll()
        extrasCache.removeAll()
        stateDirCache.removeAll()
    }

    // Only shrinks: a frame already at or below the target (pixel-art skins
    // are ~100px) is returned untouched so nearest-neighbor upscaling in the
    // image view sees the original pixels.
    private static func downsampled(_ img: NSImage, longEdge: CGFloat) -> NSImage {
        let size = img.size
        let maxEdge = max(size.width, size.height)
        guard maxEdge > longEdge, size.width > 0, size.height > 0 else { return img }
        let k = longEdge / maxEdge
        let w = max(1, Int(size.width * k))
        let h = max(1, Int(size.height * k))
        guard let rep = NSBitmapImageRep(
            bitmapDataPlanes: nil, pixelsWide: w, pixelsHigh: h,
            bitsPerSample: 8, samplesPerPixel: 4, hasAlpha: true, isPlanar: false,
            colorSpaceName: .deviceRGB, bytesPerRow: 0, bitsPerPixel: 0
        ) else { return img }
        rep.size = NSSize(width: w, height: h)
        NSGraphicsContext.saveGraphicsState()
        NSGraphicsContext.current = NSGraphicsContext(bitmapImageRep: rep)
        NSGraphicsContext.current?.imageInterpolation = .high
        img.draw(in: NSRect(x: 0, y: 0, width: CGFloat(w), height: CGFloat(h)))
        NSGraphicsContext.restoreGraphicsState()
        let out = NSImage(size: NSSize(width: w, height: h))
        out.addRepresentation(rep)
        return out
    }

    /// Path of frame `index` in `dir`, accepting `3.png`, `03.png` or `003.png`.
    private static func framePath(in dir: String, index: Int) -> String? {
        let fm = FileManager.default
        for name in ["\(index).png", String(format: "%02d.png", index), String(format: "%03d.png", index)] {
            let path = "\(dir)/\(name)"
            if fm.fileExists(atPath: path) { return path }
        }
        return nil
    }

    private static let maxFramesPerFolder = 64

    private static func loadFrames(from dir: String) -> [NSImage]? {
        if let cached = frameCache[dir] { return cached }
        let edge = targetLongEdge
        var images: [NSImage] = []
        for i in 0..<maxFramesPerFolder {
            if let path = framePath(in: dir, index: i), let img = NSImage(contentsOfFile: path) {
                images.append(downsampled(img, longEdge: edge))
            } else {
                break
            }
        }
        let result: [NSImage]? = images.isEmpty ? nil : images
        frameCache[dir] = result
        return result
    }

    static func actionGroups(for state: CatState, action: String? = nil) -> [String] {
        guard let dir = frameDir(for: state, action: action) else { return [] }
        if let cached = groupsCache[dir] { return cached }
        let fm = FileManager.default
        var groups: [String] = []
        if let contents = try? fm.contentsOfDirectory(atPath: dir) {
            for name in contents {
                var isDir: ObjCBool = false
                let path = "\(dir)/\(name)"
                if fm.fileExists(atPath: path, isDirectory: &isDir), isDir.boolValue,
                   !name.hasPrefix(".") {
                    if loadFrames(from: path) != nil {
                        groups.append(name)
                    }
                }
            }
        }
        let sorted = groups.sorted()
        groupsCache[dir] = sorted
        return sorted
    }

    static func pngFrames(for state: CatState, group: String? = nil, action: String? = nil) -> [NSImage]? {
        guard let dir = frameDir(for: state, action: action) else { return nil }

        if let group = group {
            if let frames = loadFrames(from: "\(dir)/\(group)") { return frames }
        }

        let groups = actionGroups(for: state, action: action)
        if !groups.isEmpty {
            let picked = groups[Int.random(in: 0..<groups.count)]
            if let frames = loadFrames(from: "\(dir)/\(picked)") { return frames }
        }

        if let frames = loadFrames(from: dir) { return frames }

        if state == .clicked {
            return pngFrames(for: .reminder) ?? pngFrames(for: .idle)
        }
        if state == .attacking || state == .custom {
            return pngFrames(for: .idle)
        }
        return nil
    }

    static func randomGroup(for state: CatState, action: String? = nil) -> String? {
        let groups = actionGroups(for: state, action: action)
        guard !groups.isEmpty else { return nil }
        return groups[Int.random(in: 0..<groups.count)]
    }

    static func hasDedicatedSprites(for state: CatState) -> Bool {
        guard let dir = frameDir(for: state, action: nil) else { return false }
        if loadFrames(from: dir) != nil { return true }
        let groups = actionGroups(for: state)
        return !groups.isEmpty
    }

    // Single-image assets (paw print, icon) are optional per skin and fall
    // back to the built-in default skin.
    private static func singleImagePath(_ folder: String) -> String? {
        if let base = spritesDir, let p = framePath(in: "\(base)/\(folder)", index: 0) { return p }
        if let base = builtinSpritesDir, let p = framePath(in: "\(base)/\(folder)", index: 0) { return p }
        return nil
    }

    static func pawPrintImage() -> NSImage? {
        if let cached = pawPrintCache { return cached }
        let img = singleImagePath("paw_print")
            .flatMap { NSImage(contentsOfFile: $0) }
            .map { downsampled($0, longEdge: 128) }
        pawPrintCache = img
        return img
    }

    /// Menu bar icon: the active skin's icon/0.png, else the built-in one.
    static func customIcon() -> NSImage? {
        guard let path = singleImagePath("icon") else { return nil }
        return NSImage(contentsOfFile: path)
    }

    /// Built-in Sprites/icon/0.png regardless of skin (used for the Dock icon).
    static func builtinIcon() -> NSImage? {
        guard let base = builtinSpritesDir, let path = framePath(in: "\(base)/icon", index: 0) else { return nil }
        return NSImage(contentsOfFile: path)
    }

    // MARK: - Unicode Frames

    static func frames(for state: CatState) -> [String] {
        switch state {
        case .idle, .watchingUser, .lookingOut: return idle
        case .sleeping: return sleeping
        case .lyingDown: return lyingDown
        case .walkingRight: return walkRight
        case .walkingLeft: return walkLeft
        case .reminder: return reminder
        case .dragged: return dragged
        case .clicked: return clicked
        case .attacking: return attacking
        case .custom: return idle
        }
    }

    static let idle: [String] = [
"""
  /\\_/\\
 ( o.o )
  > ^ <
 /|   |\\
(_|   |_)
""",
"""
  /\\_/\\
 ( o.o )
  > ^ <
 /|   |\\
(_|   |_)~
""",
"""
  /\\_/\\
 ( -.- )
  > ^ <
 /|   |\\
(_|   |_)
""",
"""
  /\\_/\\
 ( o.o )
  > ^ <
 /|   |\\
~(_|  |_)
""",
    ]

    static let sleeping: [String] = [
"""
       /\\_/\\
  ____( -.- ) z
 |          |
 |__________|
""",
"""
       /\\_/\\
  ____( -.- ) zZ
 |          |
 |__________|
""",
"""
       /\\_/\\
  _--_( -.- ) zZz
 (          )
 |__________|
""",
"""
       /\\_/\\
  _--_( -.- ) zZ
 (          )
 |__________|
""",
"""
       /\\_/\\
  ____( -.- ) z
 |          |
 |__________|
""",
"""
       /\\_/\\
  ____( -.- )  z
 |          |
 |__________|
""",
    ]

    static let lyingDown: [String] = [
"""
       /\\_/\\
  ____( -.- )
 |          |~
 |__________|
""",
"""
       /\\_/\\
  ____( -.- )
~|          |
 |__________|
""",
"""
       /\\_/\\
  ____( u.u )
 |          |~
 |__________|
""",
"""
       /\\_/\\
  ____( -.- )
 |          |
~|__________|
""",
    ]

    static let walkRight: [String] = [
"""
   /\\_/\\
  ( o.o )\\_~~
  /   |   \\
 d    b   d b
""",
"""
   /\\_/\\
  ( o.o )\\_~
   |  |  |
   db    db
""",
"""
   /\\_/\\
  ( o.o )\\_~~
   \\   |   /
  d b  d    b
""",
"""
   /\\_/\\
  ( o.o )\\_~
   |  |  |
   db    db
""",
    ]

    static let walkLeft: [String] = [
"""
         /\\_/\\
    ~~_/( o.o )
      /   |   \\
    d b   d    b
""",
"""
        /\\_/\\
     ~_/( o.o )
       |  |  |
       db    db
""",
"""
         /\\_/\\
    ~~_/( o.o )
     \\   |   /
   d    b  d b
""",
"""
        /\\_/\\
     ~_/( o.o )
       |  |  |
       db    db
""",
    ]

    static let reminder: [String] = [
"""
  /\\_/\\  !
 ( °o° )
  > ^ <
 /|   |\\
(_|   |_)
""",
"""
  /\\_/\\ !!
 ( °□° )
  > ^ <
  |   |/
(_|   |_)
""",
"""
  /\\_/\\  !
 ( °o° )
  > ^ <
 \\|   |
(_|   |_)
""",
"""
  /\\_/\\ !!
 ( °□° )
  > ^ <
 /|   |\\
(_|   |_)
""",
    ]

    static let dragged: [String] = [
"""
   /\\_/\\
  ( >_< )
   |   |
   |   |
   |   |
   |   |
   |   |
   |   |
   d   b
""",
"""
   /\\_/\\
  ( >o< )
   |   |
   |   |
   |   |
   |   |
   |   |
   |   |
   d   b
""",
    ]

    static let clicked: [String] = [
"""
  /\\_/\\  !
 ( °o° )
  > ^ <
 /|   |\\
(_|   |_)
""",
"""
  /\\_/\\  !
 ( °□° )
  > ^ <
 /|   |\\
(_|   |_)
""",
    ]

    static let attacking: [String] = [
"""
  /\\_/\\  ☆
 ( >o< )つ
  > ^ <  /
 /|   |\\|
(_|   |_)
""",
"""
  /\\_/\\ ★
 ( >□< )つ≡≡
  > ^ <
 /|   |\\
(_|   |_)
""",
"""
  /\\_/\\   ☆
 ( >o< )つ/
  > ^ < |
 /|   |\\
(_|   |_)
""",
"""
  /\\_/\\  ★★
 ( >`< )つ≡
  > ^ <
  |   |/
(_|   |_)
""",
    ]

    static let pawPrint = " - -"

    // MARK: - Sound Loading

    // Sounds/ in the app bundle: audio files at the top level are the random
    // meow pool; a subfolder named like an extra action (Sounds/yawn/) holds
    // the sounds for that action, one picked at random each time it starts.
    private static let soundExtensions: Set<String> = ["aiff", "aif", "wav", "mp3", "m4a", "caf"]

    private static func loadSounds(in dir: String) -> [NSSound] {
        guard let files = try? FileManager.default.contentsOfDirectory(atPath: dir) else { return [] }
        var sounds: [NSSound] = []
        for file in files.sorted() {
            let ext = (file as NSString).pathExtension.lowercased()
            if soundExtensions.contains(ext), let s = NSSound(contentsOfFile: "\(dir)/\(file)", byReference: false) {
                sounds.append(s)
            }
        }
        return sounds
    }

    static func loadCustomSounds() -> [NSSound] {
        guard let res = Bundle.main.resourcePath else { return [] }
        return loadSounds(in: res + "/Sounds")
    }

    static func loadActionSounds(_ action: String) -> [NSSound] {
        guard let res = Bundle.main.resourcePath else { return [] }
        return loadSounds(in: res + "/Sounds/" + action)
    }
}
