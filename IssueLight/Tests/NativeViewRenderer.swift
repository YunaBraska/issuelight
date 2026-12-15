import AppKit
import SwiftUI

@MainActor
enum NativeViewRenderer {
    static func click<Content: View>(
        _ point: CGPoint,
        in view: Content,
        size: CGSize
    ) {
        click([point], in: view, size: size)
    }

    static func click<Content: View>(
        _ points: [CGPoint],
        in view: Content,
        size: CGSize
    ) {
        interact(points.flatMap { [(.leftMouseDown, $0), (.leftMouseUp, $0)] }, in: view, size: size)
    }

    static func drag<Content: View>(from start: CGPoint, to end: CGPoint, in view: Content, size: CGSize, clickCount: Int = 1) {
        interact([(.leftMouseDown, start), (.leftMouseDragged, end), (.leftMouseUp, end)], in: view, size: size, clickCount: clickCount)
    }

    static func showsResizeCursor<Content: View>(at point: CGPoint, in view: Content, size: CGSize) -> Bool {
        withWindow(for: view, size: size) { window in
            guard let handle = window.contentView?.hitTest(point),
                  handle.accessibilityRole() == .slider,
                  let event = mouseEvent(.mouseMoved, point: point, window: window, clickCount: 0) else {
                return false
            }
            let previousCursor = NSCursor.current
            defer { previousCursor.set() }
            handle.mouseMoved(with: event)
            return NSCursor.current == .resizeLeftRight
        }
    }

    private static func interact<Content: View>(
        _ events: [(NSEvent.EventType, CGPoint)],
        in view: Content,
        size: CGSize,
        clickCount: Int = 1
    ) {
        withWindow(for: view, size: size) { send(events, to: $0, clickCount: clickCount) }
    }

    private static func send(_ events: [(NSEvent.EventType, CGPoint)], to window: NSWindow, clickCount: Int = 1) {
        for (type, point) in events {
            if let event = mouseEvent(type, point: point, window: window, clickCount: clickCount) {
                window.sendEvent(event)
            }
            RunLoop.main.run(until: Date(timeIntervalSinceNow: 0.1))
        }
    }

    private static func mouseEvent(_ type: NSEvent.EventType, point: CGPoint, window: NSWindow, clickCount: Int) -> NSEvent? {
        NSEvent.mouseEvent(
            with: type,
            location: point,
            modifierFlags: [],
            timestamp: ProcessInfo.processInfo.systemUptime,
            windowNumber: window.windowNumber,
            context: nil,
            eventNumber: 0,
            clickCount: clickCount,
            pressure: type == .leftMouseUp ? 0 : 1
        )
    }

    private static func withWindow<Content: View, Result>(
        for view: Content, size: CGSize, run: (NSWindow) -> Result
    ) -> Result {
        let hostingController = NSHostingController(
            rootView: view.frame(width: size.width, height: size.height)
        )
        let hostingView = hostingController.view
        hostingView.frame = NSRect(origin: .zero, size: size)
        hostingView.appearance = NSAppearance(named: .aqua)
        let window = NSWindow(
            contentRect: NSRect(origin: .zero, size: size),
            styleMask: [.titled],
            backing: .buffered,
            defer: false
        )
        window.contentViewController = hostingController
        window.setContentSize(size)
        window.setFrameOrigin(NSPoint(x: -20_000, y: -20_000))
        window.orderFrontRegardless()
        window.makeKey()
        defer { window.orderOut(nil) }
        RunLoop.main.run(until: Date(timeIntervalSinceNow: 0.25))
        hostingView.layoutSubtreeIfNeeded()
        return run(window)
    }

    static func exerciseWindow<Content: View>(
        for view: Content,
        size: CGSize
    ) -> Bool {
        let hostingController = NSHostingController(
            rootView: view.frame(width: size.width, height: size.height)
        )
        let hostingView = hostingController.view
        hostingView.frame = NSRect(origin: .zero, size: size)
        hostingView.appearance = NSAppearance(named: .aqua)
        let window = NSWindow(
            contentRect: NSRect(origin: .zero, size: size),
            styleMask: [.titled],
            backing: .buffered,
            defer: false
        )
        window.contentViewController = hostingController
        window.setContentSize(size)
        window.setFrameOrigin(NSPoint(x: -20_000, y: -20_000))
        window.orderFrontRegardless()
        RunLoop.main.run(until: Date(timeIntervalSinceNow: 0.25))
        hostingView.layoutSubtreeIfNeeded()
        if let holdValue = ProcessInfo.processInfo.environment["ISSUELIGHT_UI_HOLD_SECONDS"],
           let holdSeconds = TimeInterval(holdValue),
           holdSeconds > 0 {
            RunLoop.main.run(until: Date(timeIntervalSinceNow: holdSeconds))
        }
        let renderedExpectedSize = hostingView.bounds.size == size
        window.orderOut(nil)
        return renderedExpectedSize
    }

    static func fittingSize<Content: View>(
        for view: Content,
        maximumSize: CGSize
    ) -> CGSize {
        NSHostingController(rootView: view).sizeThatFits(in: maximumSize)
    }

    static func pngData<Content: View>(
        for view: Content,
        size: CGSize,
        afterClicking points: [CGPoint] = []
    ) throws -> Data {
        let renderedView = ZStack {
            Color(nsColor: .windowBackgroundColor)
            view
        }
        .frame(width: size.width, height: size.height)
        let hostingController = NSHostingController(rootView: renderedView)
        let hostingView = hostingController.view
        hostingView.frame = NSRect(origin: .zero, size: size)
        hostingView.appearance = NSAppearance(named: .aqua)
        let window = NSWindow(
            contentRect: NSRect(origin: .zero, size: size),
            styleMask: [.titled],
            backing: .buffered,
            defer: false
        )
        window.contentViewController = hostingController
        window.setContentSize(size)
        window.setFrameOrigin(NSPoint(x: -20_000, y: -20_000))
        window.orderFrontRegardless()
        window.makeFirstResponder(nil)
        RunLoop.main.run(until: Date(timeIntervalSinceNow: 0.25))
        hostingView.layoutSubtreeIfNeeded()
        if !points.isEmpty {
            window.makeKey()
            send(points.flatMap { [(.leftMouseDown, $0), (.leftMouseUp, $0)] }, to: window)
        }
        RunLoop.main.run(until: Date(timeIntervalSinceNow: 0.1))
        guard let bitmap = hostingView.bitmapImageRepForCachingDisplay(in: hostingView.bounds) else {
            window.orderOut(nil)
            throw NativeViewRendererError.renderFailed
        }
        hostingView.cacheDisplay(in: hostingView.bounds, to: bitmap)
        window.orderOut(nil)
        guard let data = bitmap.representation(using: .png, properties: [:]) else {
            throw NativeViewRendererError.renderFailed
        }
        return data
    }
}

private enum NativeViewRendererError: Error {
    case renderFailed
}
