import AppKit
import SwiftUI

/// The minimized assistant: a small pill that shows what it is doing. Click to open the panel, drag to move it.
struct PillView: View {
    @ObservedObject var model: Model
    static let stopWidth: CGFloat = 40

    var body: some View {
        HStack(spacing: 9) {
            Mark(model: model, size: 22)
            Text(model.note ?? (model.state.text == "Ready" ? model.name : model.state.text))
                .font(.callout.weight(.medium)).lineLimit(2).frame(maxWidth: 280, alignment: .leading).fixedSize()
            if model.busy {
                Image(systemName: "stop.fill").font(.system(size: 11, weight: .semibold)).foregroundStyle(Theme.listening)
                    .frame(width: 24, height: 24).background(Theme.listening.opacity(0.15), in: Circle())
                    .accessibilityElement().accessibilityLabel("Stop").accessibilityAddTraits(.isButton).accessibilityAction { model.stop() }
            }
        }
        .padding(.leading, 9).padding(.trailing, model.busy ? 8 : 14).padding(.vertical, 8)
        .background(.regularMaterial, in: Capsule(style: .circular))
        .overlay(Capsule(style: .circular).strokeBorder(model.state.moving ? model.state.color.opacity(0.6) : .primary.opacity(0.12)))
        .fixedSize()
        .help("Open \(model.name) (⌥Space)")
        .accessibilityElement(children: .contain).accessibilityLabel("\(model.name), minimized").accessibilityAction { model.expand() }
    }
}

final class PillPanel: NSPanel {
    private let model: Model
    private let host: NSHostingView<PillView>
    private var grabbed: (mouse: NSPoint, origin: NSPoint)?
    private var dragged = false
    /// The top right. Kept here because macOS resizes the window by itself when the text changes.
    private(set) var corner = NSPoint.zero

    init(model: Model) {
        self.model = model
        host = NSHostingView(rootView: PillView(model: model))
        super.init(contentRect: NSRect(x: 0, y: 0, width: 120, height: 40), styleMask: [.borderless, .nonactivatingPanel], backing: .buffered, defer: false)
        isOpaque = false; backgroundColor = .clear; hasShadow = true
        level = .floating
        hidesOnDeactivate = false; isReleasedWhenClosed = false
        collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary]
        contentView = host
    }

    // Never takes the keyboard.
    override var canBecomeKey: Bool { false }

    /// Fits the text, keeping the top right corner where it is and all of it on the screen.
    func fit(topRight: NSPoint? = nil) {
        guard !dragged || grabbed == nil else { return }   // not while it is being moved
        let size = host.fittingSize
        if let topRight { corner = topRight }
        var f = NSRect(x: corner.x - size.width, y: corner.y - size.height, width: size.width, height: size.height)
        let screen = NSScreen.screens.first { $0.frame.contains(NSPoint(x: corner.x - 1, y: corner.y - 1)) } ?? .main
        if let s = screen?.visibleFrame {
            f.origin.x = max(s.minX, min(f.minX, s.maxX - f.width))
            f.origin.y = max(s.minY, min(f.minY, s.maxY - f.height))
        }
        if f != frame { setFrame(f, display: true); invalidateShadow() }
    }

    override func sendEvent(_ event: NSEvent) {
        switch event.type {
        case .leftMouseDown: grabbed = (NSEvent.mouseLocation, frame.origin); dragged = false
        case .leftMouseDragged:
            guard let g = grabbed else { return }
            let now = NSEvent.mouseLocation, dx = now.x - g.mouse.x, dy = now.y - g.mouse.y
            if !dragged, hypot(dx, dy) < 4 { return }
            dragged = true
            setFrameOrigin(NSPoint(x: g.origin.x + dx, y: g.origin.y + dy))
        case .leftMouseUp:
            guard grabbed != nil else { return }
            grabbed = nil
            if dragged {
                fit(topRight: NSPoint(x: frame.maxX, y: frame.maxY))
                corner = NSPoint(x: frame.maxX, y: frame.maxY)   // after any nudge back onto the screen
                UserDefaults.standard.set(NSStringFromPoint(corner), forKey: "pillCorner")
            }
            else if model.busy, event.locationInWindow.x > frame.width - PillView.stopWidth { model.stop() }
            else { model.expand() }
        default: super.sendEvent(event)
        }
    }
}
