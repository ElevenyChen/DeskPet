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
        try? FileManager.default.createDirectory(atPath: dir, withIntermediateDirectories: true)
        return dir
    }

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
            let idleDir = "\(skinsRootDir)/\(name)/idle"
            var isDir: ObjCBool = false
            guard fm.fileExists(atPath: idleDir, isDirectory: &isDir), isDir.boolValue else { continue }
            if hasFrames(in: idleDir) {
                skins.append(name)
            }
        }
        return skins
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

    // MARK: - PNG Loading

    static func folderName(for state: CatState) -> String {
        switch state {
        case .idle, .watchingUser, .lookingOut: return "idle"
        case .sleeping, .lyingDown: return "lying_down"
        case .walkingRight: return "walk_right"
        case .walkingLeft: return "walk_left"
        case .reminder: return "reminder"
        case .dragged: return "dragged"
        case .clicked: return "clicked"
        case .attacking: return "attacking"
        case .playing: return "playing"
        case .chasingTail: return "chasing_tail"
        case .bellyUp: return "belly_up"
        case .grooming: return "grooming"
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

    static func actionGroups(for state: CatState) -> [String] {
        guard let base = spritesDir else { return [] }
        let dir = "\(base)/\(folderName(for: state))"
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

    static func pngFrames(for state: CatState, group: String? = nil) -> [NSImage]? {
        guard let base = spritesDir else { return nil }
        let dir = "\(base)/\(folderName(for: state))"

        if let group = group {
            if let frames = loadFrames(from: "\(dir)/\(group)") { return frames }
        }

        let groups = actionGroups(for: state)
        if !groups.isEmpty {
            let picked = groups[Int.random(in: 0..<groups.count)]
            if let frames = loadFrames(from: "\(dir)/\(picked)") { return frames }
        }

        if let frames = loadFrames(from: dir) { return frames }

        if state == .clicked {
            return pngFrames(for: .reminder) ?? pngFrames(for: .idle)
        }
        if state == .attacking || state == .playing || state == .chasingTail || state == .bellyUp || state == .grooming {
            return pngFrames(for: .idle)
        }
        return nil
    }

    static func randomGroup(for state: CatState) -> String? {
        let groups = actionGroups(for: state)
        guard !groups.isEmpty else { return nil }
        return groups[Int.random(in: 0..<groups.count)]
    }

    static func hasDedicatedSprites(for state: CatState) -> Bool {
        guard let base = spritesDir else { return false }
        let dir = "\(base)/\(folderName(for: state))"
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

    static func customIcon() -> NSImage? {
        guard let path = singleImagePath("icon") else { return nil }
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
        case .playing: return playing
        case .chasingTail: return chasingTail
        case .bellyUp: return bellyUp
        case .grooming: return grooming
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

    static let playing: [String] = [
"""
  /\\_/\\   o
 ( ^.^ ) /
  > ^ </
 /|   |\\
(_|   |_)
""",
"""
  /\\_/\\
 ( ^o^ )  o
  > ^ <  /
 /|   |\\
(_|   |_)
""",
"""
  /\\_/\\ o
 ( ^.^ )/
  > ^ <
 /|   |\\
(_|   |_)
""",
"""
  /\\_/\\
 ( >w< )
  > ^ <  o
 /|   |\\ |
(_|   |_)
""",
    ]

    static let chasingTail: [String] = [
"""
  /\\_/\\
 ( @.@ )~
  > ^ <
 /|   |\\
(_|   |_)
""",
"""
     /\\_/\\
  ~-( @.@ )
     > ^ <
    /|   |\\
   (_|   |_)
""",
"""
  /\\_/\\
 ( @o@ )-~
  > ^ <
 /|   |\\
(_|   |_)
""",
"""
       /\\_/\\
  ~~( @.@ )
      > ^ <
     /|   |\\
    (_|   |_)
""",
    ]

    static let bellyUp: [String] = [
"""
         /\\_/\\
    ____( ^.^ )
   |  \\ __ /  |~
   | /      \\ |
   |__________|
""",
"""
         /\\_/\\
    ____( >w< )
  ~|  \\ __ /  |
   | /      \\ |
   |__________|
""",
"""
         /\\_/\\
    ____( ^o^ )
   |  \\ __ /  |~
   | /      \\ |
   |__________|
""",
"""
         /\\_/\\
    ____( -.- )
  ~|  \\ __ /  |
   | /      \\ |
   |__________|
""",
    ]

    static let grooming: [String] = [
"""
  /\\_/\\
 ( -.- )
  > ^ <
 /| _ |\\
(_|/ \\|_)
""",
"""
  /\\_/\\
 ( -.-)>
  > ^ < |
 /|   |\\|
(_|   |_)
""",
"""
  /\\_/\\
 ( u.u )
  > ^ <
 /| _ |\\
(_|/ \\|_)
""",
"""
  /\\_/\\
 (>-.- )
 | > ^ <
 |/|   |\\
(_|   |_)
""",
    ]

    static let pawPrint = " - -"

    // MARK: - Sound Loading

    static func loadCustomSounds() -> [NSSound] {
        guard let res = Bundle.main.resourcePath else { return [] }
        let soundsDir = res + "/Sounds"
        let fm = FileManager.default
        guard let files = try? fm.contentsOfDirectory(atPath: soundsDir) else { return [] }
        let exts = ["aiff", "wav", "mp3", "m4a", "caf"]
        var sounds: [NSSound] = []
        for file in files.sorted() {
            let ext = (file as NSString).pathExtension.lowercased()
            if exts.contains(ext), let s = NSSound(contentsOfFile: "\(soundsDir)/\(file)", byReference: false) {
                sounds.append(s)
            }
        }
        return sounds
    }
}
