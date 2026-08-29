import Cocoa

struct CatFrames {

    // MARK: - PNG Loading

    private static let spritesDir: String? = {
        Bundle.main.resourcePath.map { $0 + "/Sprites" }
    }()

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

    // Call when catScale changes so frames re-decode at the new target size
    static func clearCache() {
        frameCache.removeAll()
        groupsCache.removeAll()
        pawPrintCache = nil
    }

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

    private static func loadFrames(from dir: String) -> [NSImage]? {
        if let cached = frameCache[dir] { return cached }
        let edge = targetLongEdge
        var images: [NSImage] = []
        for i in 0..<20 {
            if let img = NSImage(contentsOfFile: "\(dir)/\(i).png") {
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

    static func pawPrintImage() -> NSImage? {
        if let cached = pawPrintCache { return cached }
        guard let base = spritesDir else { return nil }
        let img = NSImage(contentsOfFile: "\(base)/paw_print/0.png")
            .map { downsampled($0, longEdge: 128) }
        pawPrintCache = img
        return img
    }

    static func customIcon() -> NSImage? {
        guard let base = spritesDir else { return nil }
        return NSImage(contentsOfFile: "\(base)/icon/0.png")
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
