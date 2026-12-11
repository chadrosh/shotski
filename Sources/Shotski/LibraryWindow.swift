import AppKit
import SwiftUI
import Observation
import QuickLookThumbnailing
import AVKit
import UniformTypeIdentifiers

@Observable
final class LibraryModel {
    var query = "" { didSet { scheduleReload() } }
    var filter: DB.Filter = .all { didSet { reload() } }
    var items: [Capture] = []
    var selection: Capture.ID?
    var total: Int64 = 0
    private var pending: DispatchWorkItem?
    private var observer: Any?

    init() {
        reload()
        observer = NotificationCenter.default.addObserver(forName: Library.changed, object: nil, queue: .main) { [weak self] _ in
            self?.scheduleReload(delay: 0.4)
        }
    }

    var selected: Capture? { items.first { $0.id == selection } }

    func scheduleReload(delay: Double = 0.12) {
        pending?.cancel()
        let w = DispatchWorkItem { [weak self] in self?.reload() }
        pending = w
        DispatchQueue.main.asyncAfter(deadline: .now() + delay, execute: w)
    }

    func reload() {
        items = DB.shared.search(query, filter: filter)
        total = DB.shared.count()
        if let s = selection, !items.contains(where: { $0.id == s }) { selection = items.first?.id }
    }

    func refresh(_ id: Int64) {
        guard let fresh = DB.shared.get(id), let i = items.firstIndex(where: { $0.id == id }) else { return }
        items[i] = fresh
    }

    func trash(_ c: Capture) {
        NSWorkspace.shared.recycle([c.url]) { _, err in
            DispatchQueue.main.async {
                if err == nil || !c.exists { DB.shared.markDeleted(c.id); self.reload(); Toast.show("Moved to Trash") }
                else { Toast.show("Couldn't move to Trash") }
            }
        }
    }
}

// MARK: thumbnails

final class Thumbs {
    static let shared = Thumbs()
    private let cache = NSCache<NSString, NSImage>()
    init() { cache.countLimit = 1500 }

    func image(for c: Capture, size: CGFloat, _ done: @escaping (NSImage?) -> Void) {
        let key = "\(c.path)#\(Int(size))" as NSString
        if let i = cache.object(forKey: key) { done(i); return }
        let req = QLThumbnailGenerator.Request(fileAt: c.url, size: CGSize(width: size, height: size),
                                               scale: NSScreen.main?.backingScaleFactor ?? 2, representationTypes: .thumbnail)
        QLThumbnailGenerator.shared.generateBestRepresentation(for: req) { rep, _ in
            let img = rep?.nsImage
            if let img { self.cache.setObject(img, forKey: key) }
            DispatchQueue.main.async { done(img) }
        }
    }
}

struct Thumb: View {
    let capture: Capture
    let size: CGFloat
    @State private var image: NSImage?
    var body: some View {
        ZStack {
            if let image {
                Image(nsImage: image).resizable().aspectRatio(contentMode: .fit)
            } else {
                Rectangle().fill(.quaternary)
            }
        }
        .task(id: capture.path) {
            Thumbs.shared.image(for: capture, size: size) { image = $0 }
        }
    }
}

// MARK: views

struct LibraryView: View {
    @Bindable var model: LibraryModel
    private let cols = [GridItem(.adaptive(minimum: 190, maximum: 260), spacing: 14)]

    var body: some View {
        HSplitView {
            VStack(spacing: 0) {
                header
                Divider()
                if model.items.isEmpty {
                    ContentUnavailableView(model.query.isEmpty ? "No captures yet" : "Nothing matches “\(model.query)”",
                                           systemImage: "photo.on.rectangle.angled",
                                           description: Text(model.query.isEmpty ? "Press \(Settings.captureShortcut.display) to take one." : "Search looks at text inside images, file names, tags, notes and app names."))
                } else {
                    ScrollView {
                        LazyVGrid(columns: cols, spacing: 14) {
                            ForEach(model.items) { c in
                                Cell(capture: c, selected: model.selection == c.id)
                                    .onTapGesture(count: 2) { NSWorkspace.shared.open(c.url) }
                                    .simultaneousGesture(TapGesture().onEnded { model.selection = c.id })
                                    .onDrag { NSItemProvider(contentsOf: c.url) ?? NSItemProvider() }
                                    .contextMenu { menu(c) }
                            }
                        }
                        .padding(14)
                    }
                }
            }
            .frame(minWidth: 520)

            Group {
                if let c = model.selected { DetailView(capture: c, model: model).id(c.id) }
                else { Text("Select a capture").foregroundStyle(.secondary).frame(maxWidth: .infinity, maxHeight: .infinity) }
            }
            .frame(minWidth: 300, idealWidth: 360, maxWidth: 520)
        }
        .frame(minWidth: 900, minHeight: 560)
    }

    var header: some View {
        VStack(spacing: 8) {
            HStack {
                Image(systemName: "magnifyingglass").foregroundStyle(.secondary)
                TextField("Search words in screenshots, names, tags…", text: $model.query)
                    .textFieldStyle(.plain)
                if !model.query.isEmpty {
                    Button { model.query = "" } label: { Image(systemName: "xmark.circle.fill") }.buttonStyle(.plain).foregroundStyle(.secondary)
                }
            }
            .padding(7)
            .background(RoundedRectangle(cornerRadius: 8).fill(.quaternary.opacity(0.6)))
            HStack {
                Picker("", selection: $model.filter) {
                    ForEach(DB.Filter.allCases, id: \.self) { Text($0.rawValue).tag($0) }
                }
                .pickerStyle(.segmented)
                .labelsHidden()
                .fixedSize()
                Spacer()
                Text("\(model.items.count) of \(model.total)").font(.caption).foregroundStyle(.secondary).monospacedDigit()
            }
        }
        .padding(12)
    }

    @ViewBuilder func menu(_ c: Capture) -> some View {
        if c.kind == "png" { Button("Edit") { EditorWindowController.open(file: c.url, sourceApp: c.sourceApp) } }
        Button("Copy") { Library.copyFile(c.url); Toast.show("Copied") }
        Button("Open") { NSWorkspace.shared.open(c.url) }
        Button("Show in Finder") { NSWorkspace.shared.activateFileViewerSelecting([c.url]) }
        Button(c.favorite ? "Unfavorite" : "Favorite") { DB.shared.update(c.id, favorite: !c.favorite); model.refresh(c.id) }
        if c.kind == "png" { Button("Pin on screen") { pin(c) } }
        Divider()
        Button("Move to Trash", role: .destructive) { model.trash(c) }
    }

    func pin(_ c: Capture) {
        guard let src = CGImageSourceCreateWithURL(c.url as CFURL, nil),
              let img = CGImageSourceCreateImageAtIndex(src, 0, nil) else { return }
        PinWindow.show(img, pxScale: NSScreen.main?.backingScaleFactor ?? 2)
    }
}

struct Cell: View {
    let capture: Capture
    let selected: Bool
    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            ZStack(alignment: .topTrailing) {
                Thumb(capture: capture, size: 260)
                    .frame(height: 140)
                    .frame(maxWidth: .infinity)
                    .background(Color.primary.opacity(0.05))
                    .clipShape(RoundedRectangle(cornerRadius: 8))
                HStack(spacing: 4) {
                    if capture.favorite { Image(systemName: "star.fill").foregroundStyle(.yellow) }
                    if capture.kind != "png" {
                        Text(capture.kind.uppercased()).font(.caption2.bold())
                            .padding(.horizontal, 5).padding(.vertical, 2)
                            .background(Capsule().fill(.black.opacity(0.6))).foregroundStyle(.white)
                    }
                }.padding(6)
            }
            Text(capture.title.isEmpty ? capture.createdAt.formatted(date: .abbreviated, time: .shortened) : capture.title)
                .font(.caption).lineLimit(1)
            if !capture.sourceApp.isEmpty || !capture.tags.isEmpty {
                Text([capture.sourceApp, capture.tags].filter { !$0.isEmpty }.joined(separator: " · "))
                    .font(.caption2).foregroundStyle(.secondary).lineLimit(1)
            }
        }
        .padding(6)
        .background(RoundedRectangle(cornerRadius: 10).fill(selected ? Color.accentColor.opacity(0.18) : .clear))
        .overlay(RoundedRectangle(cornerRadius: 10).stroke(selected ? Color.accentColor : .clear, lineWidth: 2))
        .contentShape(Rectangle())
    }
}

struct DetailView: View {
    let capture: Capture
    let model: LibraryModel
    @State private var title = ""
    @State private var tags = ""
    @State private var note = ""

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 12) {
                preview
                    .frame(maxWidth: .infinity, minHeight: 180, maxHeight: 300)
                    .background(Color(nsColor: .underPageBackgroundColor))
                    .clipShape(RoundedRectangle(cornerRadius: 8))
                    .onDrag { NSItemProvider(contentsOf: capture.url) ?? NSItemProvider() }

                HStack {
                    if capture.kind == "png" {
                        Button { EditorWindowController.open(file: capture.url, sourceApp: capture.sourceApp) } label: { Label("Edit", systemImage: "pencil") }
                    }
                    Button { Library.copyFile(capture.url); Toast.show("Copied") } label: { Label("Copy", systemImage: "doc.on.doc") }
                    Button { NSWorkspace.shared.activateFileViewerSelecting([capture.url]) } label: { Label("Finder", systemImage: "folder") }
                    Button { DB.shared.update(capture.id, favorite: !capture.favorite); model.refresh(capture.id) } label: {
                        Image(systemName: capture.favorite ? "star.fill" : "star")
                    }
                    Spacer()
                    Button(role: .destructive) { model.trash(capture) } label: { Image(systemName: "trash") }
                }

                field("Title", $title) { DB.shared.update(capture.id, title: title); model.refresh(capture.id) }
                field("Tags (comma separated)", $tags) { DB.shared.update(capture.id, tags: tags); model.refresh(capture.id) }
                VStack(alignment: .leading, spacing: 4) {
                    Text("Note").font(.caption).foregroundStyle(.secondary)
                    TextEditor(text: $note)
                        .font(.body).frame(minHeight: 60)
                        .scrollContentBackground(.hidden)
                        .padding(4).background(RoundedRectangle(cornerRadius: 6).fill(.quaternary.opacity(0.5)))
                        .onChange(of: note) { _, v in DB.shared.update(capture.id, note: v) }
                }

                Grid(alignment: .leading, horizontalSpacing: 10, verticalSpacing: 4) {
                    row("File", capture.fileName)
                    row("Taken", capture.createdAt.formatted(date: .long, time: .shortened))
                    if capture.width > 0 { row("Size", "\(capture.width) × \(capture.height) px · \(ByteCountFormatter.string(fromByteCount: capture.bytes, countStyle: .file))") }
                    if !capture.sourceApp.isEmpty { row("App", capture.sourceApp) }
                    if !capture.windowTitle.isEmpty { row("Window", capture.windowTitle) }
                }
                .font(.caption)

                if !capture.ocrText.isEmpty {
                    VStack(alignment: .leading, spacing: 4) {
                        HStack {
                            Text("Text in image").font(.caption).foregroundStyle(.secondary)
                            Spacer()
                            Button("Copy text") {
                                NSPasteboard.general.clearContents()
                                NSPasteboard.general.setString(capture.ocrText, forType: .string)
                                Toast.show("Text copied")
                            }.controlSize(.small)
                        }
                        Text(capture.ocrText).font(.caption).textSelection(.enabled)
                            .frame(maxWidth: .infinity, alignment: .leading)
                            .padding(8).background(RoundedRectangle(cornerRadius: 6).fill(.quaternary.opacity(0.4)))
                    }
                }
            }
            .padding(14)
        }
        .onAppear { title = capture.title; tags = capture.tags; note = capture.note }
    }

    @ViewBuilder var preview: some View {
        if !capture.exists {
            ContentUnavailableView("File missing", systemImage: "questionmark.folder", description: Text(capture.path))
        } else if capture.kind == "mp4" {
            VideoPlayer(player: AVPlayer(url: capture.url))
        } else if capture.kind == "gif" {
            GIFView(url: capture.url)
        } else if let img = NSImage(contentsOf: capture.url) {
            Image(nsImage: img).resizable().aspectRatio(contentMode: .fit)
        }
    }

    func field(_ label: String, _ text: Binding<String>, commit: @escaping () -> Void) -> some View {
        VStack(alignment: .leading, spacing: 4) {
            Text(label).font(.caption).foregroundStyle(.secondary)
            TextField(label, text: text).textFieldStyle(.roundedBorder).onSubmit(commit)
                .onChange(of: text.wrappedValue) { _, _ in commit() }
        }
    }

    func row(_ k: String, _ v: String) -> some View {
        GridRow {
            Text(k).foregroundStyle(.secondary)
            Text(v).textSelection(.enabled).lineLimit(2)
        }
    }
}

/// Animated GIF preview (NSImageView animates GIFs on its own).
struct GIFView: NSViewRepresentable {
    let url: URL
    func makeNSView(context: Context) -> NSImageView {
        let v = NSImageView()
        v.animates = true
        v.imageScaling = .scaleProportionallyUpOrDown
        v.image = NSImage(contentsOf: url)
        v.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
        v.setContentCompressionResistancePriority(.defaultLow, for: .vertical)
        return v
    }
    func updateNSView(_ v: NSImageView, context: Context) {}
}

final class LibraryWindowController: NSWindowController, NSWindowDelegate {
    static var shared: LibraryWindowController?
    let model = LibraryModel()

    static func show() {
        if shared == nil { shared = LibraryWindowController() }
        DispatchQueue.global(qos: .utility).async {   // pick up files saved by anything else
            if Library.shared.importFolder() > 0 { Library.shared.backfillOCR() }
        }
        shared?.model.reload()
        shared?.showWindow(nil)
        shared?.window?.makeKeyAndOrderFront(nil)
        NSApp.activate(ignoringOtherApps: true)
    }

    init() {
        let w = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 1180, height: 760),
                         styleMask: [.titled, .closable, .miniaturizable, .resizable], backing: .buffered, defer: false)
        w.title = "Shotski Library"
        w.isReleasedWhenClosed = false
        w.setFrameAutosaveName("ShotskiLibrary")
        super.init(window: w)
        w.contentView = NSHostingView(rootView: LibraryView(model: model))
        w.delegate = self
        if !w.setFrameUsingName("ShotskiLibrary") { w.center() }
    }
    required init?(coder: NSCoder) { fatalError() }
}
