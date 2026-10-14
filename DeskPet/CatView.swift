import Cocoa

class CatWindow: NSWindow {
    override var canBecomeKey: Bool { true }
    override var canBecomeMain: Bool { true }
}

class DraggableCatView: NSView {
    weak var appDelegate: AppDelegate?
    private var isDragging = false
    private var lastScreenPoint: NSPoint = .zero
    private var mouseDownPoint: NSPoint = .zero
    private var dragConfirmed = false
    private static let dragThreshold: CGFloat = 4

    override var acceptsFirstResponder: Bool { true }
    override var isOpaque: Bool { false }

    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }

    override func hitTest(_ point: NSPoint) -> NSView? {
        return bounds.contains(point) ? self : nil
    }

    override func mouseDown(with event: NSEvent) {
        // Focus cards aren't must-act reminders — the cat stays draggable.
        // (Soft bubbles never set isReminding, so they don't lock the cat.)
        if appDelegate?.isReminding == true && appDelegate?.isFocusOverlay != true { return }
        if appDelegate?.isAttacking == true { return }
        isDragging = true
        dragConfirmed = false
        lastScreenPoint = NSEvent.mouseLocation
        mouseDownPoint = lastScreenPoint
    }

    override func mouseDragged(with event: NSEvent) {
        guard isDragging, let window = self.window else { return }
        let current = NSEvent.mouseLocation

        if !dragConfirmed {
            let dx = current.x - mouseDownPoint.x
            let dy = current.y - mouseDownPoint.y
            if sqrt(dx * dx + dy * dy) < DraggableCatView.dragThreshold { return }
            dragConfirmed = true
            appDelegate?.onDragStart()
        }

        let dx = current.x - lastScreenPoint.x
        let dy = current.y - lastScreenPoint.y
        let origin = window.frame.origin
        window.setFrameOrigin(NSPoint(x: origin.x + dx, y: origin.y + dy))
        lastScreenPoint = current
    }

    override func mouseUp(with event: NSEvent) {
        guard isDragging else { return }
        isDragging = false
        if dragConfirmed {
            appDelegate?.onDragEnd()
        } else {
            appDelegate?.onClicked()
        }
    }
}

class MouseTransparentTextField: NSTextField {
    override func hitTest(_ point: NSPoint) -> NSView? { nil }
    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { false }
}

// Draws the image proportionally fitted and centered in bounds. Small
// (pixel-art) frames are upscaled with nearest-neighbor so pixels stay crisp;
// frames larger than the backing-pixel target keep smooth interpolation.
// Custom draw is required: layer-backed NSImageView otherwise sets the image
// straight onto the layer (updateLayer) and ignores interpolation settings.
class MouseTransparentImageView: NSImageView {
    override func hitTest(_ point: NSPoint) -> NSView? { nil }
    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { false }
    override var wantsUpdateLayer: Bool { false }
    /// nil = automatic (nearest-neighbor only when upscaling ≥ 2×, i.e. real
    /// pixel art); skins can force it either way via skin.json "rendering".
    var pixelArtOverride: Bool? { didSet { needsDisplay = true } }

    private func pixelLongEdge(of image: NSImage) -> CGFloat {
        if let rep = image.representations.compactMap({ $0 as? NSBitmapImageRep }).first,
           rep.pixelsWide > 0, rep.pixelsHigh > 0 {
            return CGFloat(max(rep.pixelsWide, rep.pixelsHigh))
        }
        if let rep = image.representations.first, rep.pixelsWide > 0, rep.pixelsHigh > 0 {
            return CGFloat(max(rep.pixelsWide, rep.pixelsHigh))
        }
        return max(image.size.width, image.size.height)
    }

    override func draw(_ dirtyRect: NSRect) {
        guard let image = image, image.size.width > 0, image.size.height > 0 else { return }
        let b = bounds
        guard b.width > 0, b.height > 0 else { return }
        let aspect = image.size.width / image.size.height
        var w = b.width
        var h = w / aspect
        if h > b.height {
            h = b.height
            w = h * aspect
        }
        let dest = NSRect(x: b.midX - w / 2, y: b.midY - h / 2, width: w, height: h)

        let backingScale = window?.backingScaleFactor ?? 2
        let targetPixels = max(w, h) * backingScale
        let isPixelArt = pixelArtOverride ?? (pixelLongEdge(of: image) * 2 <= targetPixels)

        NSGraphicsContext.saveGraphicsState()
        NSGraphicsContext.current?.imageInterpolation = isPixelArt ? .none : .high
        image.draw(in: dest, from: .zero, operation: .sourceOver, fraction: 1, respectFlipped: true, hints: nil)
        NSGraphicsContext.restoreGraphicsState()
    }
}

class OverlayWindow: NSWindow {
    override var canBecomeKey: Bool { true }
    override var canBecomeMain: Bool { true }

    override func keyDown(with event: NSEvent) {
        if event.keyCode == 53 {
            (NSApp.delegate as? AppDelegate)?.dismissHardReminderPublic()
        } else {
            super.keyDown(with: event)
        }
    }
}

// Soft reminder bubble: borderless, floats above the cat, and must be able to
// take the OK click without the app being active
class SoftBubbleWindow: NSWindow {
    override var canBecomeKey: Bool { true }
    override var canBecomeMain: Bool { false }
}

// Button that reacts to the very first click on an inactive window
class FirstMouseButton: NSButton {
    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }
}
