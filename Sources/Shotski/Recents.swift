import AppKit
import SwiftUI

/// What the menu-bar dropdown can ask the app to do.
struct RecentsActions {
    var capture: () -> Void
    var video: () -> Void
    var gif: () -> Void
    var scroll: () -> Void
    var library: () -> Void
    var settings: () -> Void
    var close: () -> Void
}

@Observable
final class RecentsModel {
    var items: [Capture] = []
    func reload() { items = Array(DB.shared.search("", limit: 60).filter(\.exists).prefix(12)) }
}

/// Click the menu-bar icon: the latest captures, with edit / copy / drag out.
struct RecentsView: View {
    let model: RecentsModel
    let actions: RecentsActions
    private let cols = [GridItem(.flexible(), spacing: 8), GridItem(.flexible(), spacing: 8), GridItem(.flexible(), spacing: 8)]

    var body: some View {
        VStack(spacing: 10) {
            HStack(spacing: 6) {
                big("camera.viewfinder", "Capture", Settings.captureShortcut.display, actions.capture)
                big("video", "Video", "MP4", actions.video)
                big("photo.stack", "GIF", "loop", actions.gif)
                big("arrow.down.doc", "Scroll", "long page", actions.scroll)
                big("square.grid.2x2", "Library", Settings.libraryShortcut.display, actions.library)
            }
            Divider()
            if model.items.isEmpty {
                Text("No captures yet").foregroundStyle(.secondary).frame(height: 120)
            } else {
                // A plain (non-lazy) grid, so the panel knows its full height before it opens.
                Grid(horizontalSpacing: 8, verticalSpacing: 8) {
                    ForEach(Array(stride(from: 0, to: model.items.count, by: 3)), id: \.self) { i in
                        GridRow {
                            ForEach(0..<3, id: \.self) { j in
                                if i + j < model.items.count { RecentTile(capture: model.items[i + j], close: actions.close).id(model.items[i + j].id) }
                                else { Color.clear.frame(height: 82) }
                            }
                        }
                    }
                }
            }
            HStack {
                Text("Click to edit · drag into any app").font(.caption2).foregroundStyle(.secondary)
                Spacer()
                Button { actions.settings() } label: { Image(systemName: "gearshape") }
                    .buttonStyle(.borderless).help("Settings & quit").accessibilityLabel("Settings and quit")
            }
        }
        .padding(12)
        .frame(width: 430)
    }

    func big(_ symbol: String, _ title: String, _ hint: String, _ action: @escaping () -> Void) -> some View {
        Button(action: action) {
            VStack(spacing: 3) {
                Image(systemName: symbol).font(.system(size: 17))
                Text(title).font(.caption.weight(.medium))
                Text(hint).font(.caption2).foregroundStyle(.secondary)
            }
            .frame(maxWidth: .infinity).padding(.vertical, 7)
            .background(RoundedRectangle(cornerRadius: 8).fill(.quaternary.opacity(0.6)))
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
    }
}

struct RecentTile: View {
    let capture: Capture
    let close: () -> Void
    @State private var hover = false

    var body: some View {
        ZStack(alignment: .bottom) {
            Thumb(capture: capture, size: 220)
                .frame(height: 82).frame(maxWidth: .infinity)
                .background(Color.primary.opacity(0.05))
                .clipShape(RoundedRectangle(cornerRadius: 6))
            if capture.kind != "png" && !hover {
                Text(capture.kind.uppercased()).font(.caption2.bold())
                    .padding(.horizontal, 5).padding(.vertical, 1)
                    .background(Capsule().fill(.black.opacity(0.6))).foregroundStyle(.white)
                    .frame(maxWidth: .infinity, alignment: .trailing).padding(4)
            }
            if hover {
                HStack(spacing: 2) {
                    if capture.kind == "png" { tileButton("pencil", "Edit") { edit() } }
                    tileButton("doc.on.doc", "Copy") { Library.copyFileWithToast(capture.url); close() }
                    if capture.kind == "png" { tileButton("pin", "Pin") { pin() } }
                    tileButton("folder", "Show in Finder") { NSWorkspace.shared.activateFileViewerSelecting([capture.url]); close() }
                }
                .padding(3)
                .background(Capsule().fill(.ultraThinMaterial))
                .padding(.bottom, 4)
            }
        }
        .overlay(RoundedRectangle(cornerRadius: 6).stroke(hover ? Color.accentColor : .clear, lineWidth: 2))
        .onHover { hover = $0 }
        .onTapGesture { act() }
        .accessibilityElement(children: .contain)
        .accessibilityLabel(capture.spokenName)
        .accessibilityAddTraits(.isButton)
        .accessibilityAction { act() }
        .focusable()
        .onKeyPress(.return) { act(); return .handled }
        .onDrag { NSItemProvider(contentsOf: capture.url) ?? NSItemProvider() }
        .help(capture.createdAt.formatted(date: .abbreviated, time: .shortened) + (capture.sourceApp.isEmpty ? "" : " · \(capture.sourceApp)"))
    }

    func tileButton(_ symbol: String, _ tip: String, _ action: @escaping () -> Void) -> some View {
        Button(action: action) { Image(systemName: symbol).font(.system(size: 11, weight: .semibold)).frame(width: 22, height: 20) }
            .buttonStyle(.borderless).help(tip).accessibilityLabel(tip)
    }

    func act() { capture.kind == "png" ? edit() : open() }
    func edit() { close(); EditorWindowController.open(file: capture.url, sourceApp: capture.sourceApp) }
    func open() { close(); NSWorkspace.shared.open(capture.url) }
    func pin() {
        close()
        if let f = Library.load(capture.url) { PinWindow.show(f.image, pxScale: f.pxScale) }
    }
}

/// The dropdown as our own panel, so we control where it lands: under the menu-bar icon,
/// always kept fully inside the visible part of that screen. Closes on click-away or Esc.
final class RecentsPanel: NSPanel, NSWindowDelegate {
    private let controller: NSHostingController<AnyView>

    init(view: RecentsView) {
        controller = NSHostingController(rootView: AnyView(
            view.background(.regularMaterial).clipShape(RoundedRectangle(cornerRadius: 12))
                .overlay(RoundedRectangle(cornerRadius: 12).stroke(Color.primary.opacity(0.12)))))
        controller.sizingOptions = [.preferredContentSize]
        super.init(contentRect: NSRect(x: 0, y: 0, width: 430, height: 500),
                   styleMask: [.borderless, .nonactivatingPanel], backing: .buffered, defer: false)
        isOpaque = false; backgroundColor = .clear; hasShadow = true
        level = .popUpMenu
        collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary]
        isReleasedWhenClosed = false
        delegate = self
        contentViewController = controller
    }
    override var canBecomeKey: Bool { true }

    /// `anchor` is the menu-bar icon's frame in screen coordinates (nil if unknown).
    func show(below anchor: NSRect?) {
        controller.view.layoutSubtreeIfNeeded()
        let size = controller.view.fittingSize
        let mouse = NSEvent.mouseLocation
        let iconScreen = anchor.flatMap { a in NSScreen.screens.first { $0.frame.contains(NSPoint(x: a.midX, y: a.midY)) } }
        let screen = iconScreen ?? NSScreen.screens.first { $0.frame.contains(mouse) } ?? NSScreen.main!
        let vis = screen.visibleFrame
        var origin: NSPoint
        if let a = anchor, iconScreen != nil {
            origin = NSPoint(x: a.midX - size.width / 2, y: min(a.minY, vis.maxY) - size.height - 6)
        } else {
            origin = NSPoint(x: mouse.x - size.width / 2, y: mouse.y - size.height - 12)
        }
        // Keep the whole panel inside the visible part of the screen.
        let h = min(size.height, vis.height - 12)
        origin.x = min(max(origin.x, vis.minX + 6), vis.maxX - size.width - 6)
        origin.y = min(max(origin.y, vis.minY + 6), vis.maxY - h - 6)
        setFrame(NSRect(x: origin.x, y: origin.y, width: size.width, height: h), display: true)
        NSApp.activate(ignoringOtherApps: true)
        makeKeyAndOrderFront(nil)
    }

    func windowDidResignKey(_ notification: Notification) { orderOut(nil) }
    override func cancelOperation(_ sender: Any?) { orderOut(nil) }
}
