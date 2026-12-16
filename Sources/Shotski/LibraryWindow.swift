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
    private let searchQueue = DispatchQueue(label: "shotski.search", qos: .userInitiated)
    private var request = 0
    private var answered = 0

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

    /// Searches off the main thread. Only the newest request's answer is shown.
    func reload() {
        request += 1
        let mine = request, text = query, kind = filter
        searchQueue.async { [weak self] in
            let found = DB.shared.search(text, filter: kind), total = DB.shared.count()
            DispatchQueue.main.async {
                guard let self, self.request == mine else { return }
                self.answered = mine
                self.items = found; self.total = total
                // Don't jump to another capture: the next click on the trash button would hit the wrong one.
                if let s = self.selection, !found.contains(where: { $0.id == s }) { self.selection = nil }
            }
        }
    }

    /// Call after changing a capture. A search still running may have read it before the change, so its answer is dropped and asked for again.
    func refresh(_ id: Int64) {
        if answered != request { request += 1; scheduleReload() }
        guard let fresh = DB.shared.get(id), let i = items.firstIndex(where: { $0.id == id }) else { return }
        items[i] = fresh
    }

    func trash(_ c: Capture) {
        let there = c.exists
        guard confirmTrash(c, there: there) else { return }
        guard there else { forget(c, "Removed from the library"); return }
        NSWorkspace.shared.recycle([c.url]) { _, err in
            DispatchQueue.main.async {
                // Only a move that worked. A file can also vanish because its disk was unplugged; its notes must survive that.
                if err == nil { self.forget(c, "Moved to Trash") } else { Toast.show("Couldn't move to Trash") }
            }
        }
    }

    private func forget(_ c: Capture, _ message: String) {
        let ok = DB.shared.markDeleted(c.id)
        Thumbs.shared.clear()
        reload()
        Toast.show(ok ? message : "\(message), but its library entry couldn't be removed", seconds: ok ? 1.6 : 5)
    }

    private func confirmTrash(_ c: Capture, there: Bool) -> Bool {
        guard Settings.confirmTrash || !there else { return true }
        let a = NSAlert()
        if there {
            a.messageText = "Move “\(c.fileName)” to the Trash?"
            a.informativeText = "This moves the file itself, in \(c.url.deletingLastPathComponent().path). Its title, tags and notes are erased."
            a.showsSuppressionButton = true
        } else {
            a.messageText = "Remove “\(c.fileName)” from the library?"
            a.informativeText = "The file isn't at \(c.path). If it's on a disk that isn't connected, cancel: removing it erases its title, tags and notes."
        }
        a.addButton(withTitle: there ? "Move to Trash" : "Remove")
        a.addButton(withTitle: "Cancel")
        guard a.runModal() == .alertFirstButtonReturn else { return false }
        if there, a.suppressionButton?.state == .on { Settings.confirmTrash = false }
        return true
    }
}

extension Capture {
    /// What VoiceOver says for a tile.
    var spokenName: String {
        let what = kind == "png" ? "Screenshot" : kind == "gif" ? "GIF" : "Video"
        return title.isEmpty ? "\(what), \(createdAt.formatted(date: .abbreviated, time: .shortened))" : "\(what), \(title)"
    }
}

// MARK: thumbnails

final class Thumbs {
    static let shared = Thumbs()
    private let cache = NSCache<NSString, NSImage>()
    init() { cache.countLimit = 1500; cache.totalCostLimit = 200 * 1024 * 1024 }
    func clear() { cache.removeAllObjects() }

    func image(for c: Capture, size: CGFloat, _ done: @escaping (NSImage?) -> Void) {
        let key = "\(c.id)#\(c.bytes)#\(c.modified)#\(c.path)#\(Int(size))" as NSString       // the file may be edited in place
        if let i = cache.object(forKey: key) { done(i); return }
        let req = QLThumbnailGenerator.Request(fileAt: c.url, size: CGSize(width: size, height: size),
                                               scale: NSScreen.main?.backingScaleFactor ?? 2, representationTypes: .thumbnail)
        QLThumbnailGenerator.shared.generateBestRepresentation(for: req) { rep, _ in
            let img = rep?.nsImage
            if let rep { self.cache.setObject(rep.nsImage, forKey: key, cost: rep.cgImage.bytesPerRow * rep.cgImage.height) }
            DispatchQueue.main.async { done(img) }
        }
    }
}

struct Thumb: View {
    let capture: Capture
    let size: CGFloat
    @State private var image: NSImage?
    @State private var wanted = ""
    private var key: String { "\(capture.id)#\(capture.bytes)#\(capture.modified)" }
    var body: some View {
        ZStack {
            if let image {
                Image(nsImage: image).resizable().aspectRatio(contentMode: .fit)
            } else {
                Rectangle().fill(.quaternary)
            }
        }
        .task(id: key) {
            // A slow thumbnail for the capture that was here before must not land on this one.
            let mine = key
            wanted = mine; image = nil
            Thumbs.shared.image(for: capture, size: size) { if wanted == mine { image = $0 } }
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
                                    .accessibilityElement(children: .ignore)
                                    .accessibilityLabel(c.spokenName)
                                    .accessibilityAddTraits(model.selection == c.id ? [.isButton, .isSelected] : .isButton)
                                    .accessibilityAction { model.selection = c.id }
                                    .focusable()
                                    .onKeyPress(.return) { model.selection = c.id; return .handled }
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
                        .accessibilityLabel("Clear search")
                }
            }
            .padding(7)
            .background(RoundedRectangle(cornerRadius: 8).fill(.quaternary.opacity(0.6)))
            HStack {
                Picker("Show", selection: $model.filter) {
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
        Button("Copy") { Library.copyFileWithToast(c.url) }
        Button("Open") { NSWorkspace.shared.open(c.url) }
        Button("Show in Finder") { NSWorkspace.shared.activateFileViewerSelecting([c.url]) }
        Button(c.favorite ? "Unfavorite" : "Favorite") { DB.shared.update(c.id, favorite: !c.favorite); model.refresh(c.id) }
        if c.kind == "png" { Button("Pin on screen") { pin(c) } }
        Divider()
        Button("Move to Trash", role: .destructive) { model.trash(c) }
    }

    func pin(_ c: Capture) {
        if let f = Library.load(c.url) { PinWindow.show(f.image, pxScale: f.pxScale) }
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
                    Button { Library.copyFileWithToast(capture.url) } label: { Label("Copy", systemImage: "doc.on.doc") }
                    Button { NSWorkspace.shared.activateFileViewerSelecting([capture.url]) } label: { Label("Finder", systemImage: "folder") }
                    Button { DB.shared.update(capture.id, favorite: !capture.favorite); model.refresh(capture.id) } label: {
                        Image(systemName: capture.favorite ? "star.fill" : "star")
                    }
                    .accessibilityLabel(capture.favorite ? "Remove from favorites" : "Add to favorites")
                    Spacer()
                    Button(role: .destructive) { model.trash(capture) } label: { Image(systemName: "trash") }
                        .help("Move to Trash").accessibilityLabel("Move to Trash")
                }

                field("Title", $title) { if title != capture.title { store(DB.shared.update(capture.id, title: title)) } }
                field("Tags (comma separated)", $tags) { if tags != capture.tags { store(DB.shared.update(capture.id, tags: tags)) } }
                VStack(alignment: .leading, spacing: 4) {
                    Text("Note").font(.caption).foregroundStyle(.secondary)
                    TextEditor(text: $note)
                        .font(.body).frame(minHeight: 60)
                        .scrollContentBackground(.hidden)
                        .padding(4).background(RoundedRectangle(cornerRadius: 6).fill(.quaternary.opacity(0.5)))
                        .onChange(of: note) { _, v in if v != capture.note { store(DB.shared.update(capture.id, note: v)) } }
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
                                Toast.show(Library.copyText(capture.ocrText) ? "Text copied" : "Couldn't copy")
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

    private func store(_ saved: Bool) {
        if saved { model.refresh(capture.id) } else { Toast.show("Couldn't save that to the library. Is the disk full?", seconds: 4) }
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
        if Settings.autoImport {
            let folder = Settings.saveFolder
            DispatchQueue.global(qos: .utility).async {   // pick up files saved by anything else
                Library.shared.importFolder(folder); Library.shared.backfillOCR()
            }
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
