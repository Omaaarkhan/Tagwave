import AppKit

/// Double-clicking empty space in the title bar or toolbar zooms, minimizes or does nothing, following
/// System Settings ▸ Desktop & Dock ▸ "Double-click a window's title bar to". SwiftUI's toolbar (title,
/// subtitle and item containers under a full-size content view) swallows these clicks, so the app handles
/// them itself. Clicks on toolbar controls (buttons, the view picker, the search field) pass through.
@MainActor
enum TitleBarDoubleClick {
    private static var monitor: Any?

    static func install() {
        guard monitor == nil else { return }
        monitor = NSEvent.addLocalMonitorForEvents(matching: .leftMouseDown) { event in
            guard event.clickCount == 2, let window = event.window, handle(event, in: window) else { return event }
            return nil
        }
    }

    /// Performs the double-click action when the click is on empty title bar or toolbar space.
    static func handle(_ event: NSEvent, in window: NSWindow) -> Bool {
        guard window.styleMask.contains(.titled), !window.styleMask.contains(.fullScreen),
              isInTitleBar(event.locationInWindow, of: window),
              let frameView = window.contentView?.superview else { return false }
        let hit = frameView.hitTest(frameView.convert(event.locationInWindow, from: nil))
        guard !isControl(hit) else { return false }
        switch action {
        case .zoom: window.zoom(nil)
        case .minimize: window.miniaturize(nil)
        case .none: break
        }
        return true
    }

    enum Action { case zoom, minimize, none }

    /// The user's setting. "Fill" (macOS 15+) has no public API, so it zooms, which also fills the screen.
    static var action: Action {
        let defaults = UserDefaults.standard
        switch defaults.string(forKey: "AppleActionOnDoubleClick") {
        case "Minimize": return .minimize
        case "None": return .none
        case "Maximize", "Fill": return .zoom
        default: return defaults.bool(forKey: "AppleMiniaturizeOnDoubleClick") ? .minimize : .zoom
        }
    }

    /// The band above the content layout rect: title bar plus unified toolbar.
    static func isInTitleBar(_ point: NSPoint, of window: NSWindow) -> Bool {
        let top = window.contentLayoutRect.maxY
        return point.y >= top && point.y <= window.frame.height
    }

    /// True for anything that should get the click itself: AppKit controls, toolbar items and text fields.
    static func isControl(_ view: NSView?) -> Bool {
        var current = view
        while let candidate = current {
            // The window title and subtitle are plain labels: double-clicking them should zoom, as in Finder.
            if let label = candidate as? NSTextField, !label.isEditable, !label.isSelectable {
                current = candidate.superview
                continue
            }
            if candidate is NSControl || candidate is NSText { return true }
            let name = String(describing: type(of: candidate))
            if ["ItemViewer", "Button", "SegmentedControl", "SearchField", "TextField", "PopUp", "Menu"].contains(where: name.contains) {
                return true
            }
            current = candidate.superview
        }
        return false
    }
}
