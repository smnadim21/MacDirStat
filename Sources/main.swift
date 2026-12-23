import AppKit

func bytes(_ n: Int64) -> String { ByteCountFormatter.string(fromByteCount: n, countStyle: .file) }

let palette: [RGB] = [
    RGB(0.36, 0.52, 1.00), RGB(1.00, 0.36, 0.34), RGB(0.30, 0.82, 0.42), RGB(1.00, 0.82, 0.25),
    RGB(0.25, 0.85, 0.90), RGB(0.95, 0.42, 0.90), RGB(1.00, 0.58, 0.22), RGB(0.62, 0.42, 1.00),
    RGB(0.70, 0.90, 0.30), RGB(1.00, 0.60, 0.70), RGB(0.20, 0.65, 0.62), RGB(0.76, 0.58, 0.40),
]
let otherColor = RGB(0.58, 0.58, 0.60)

func extensionColors(_ ranked: [ExtStat]) -> [Int32: RGB] {
    var m: [Int32: RGB] = [:]
    for (s, c) in zip(ranked.filter { $0.id != 0 }, palette) { m[s.id] = c }
    return m
}

/// Percentage cell with a proportional bar behind the number.
final class BarCell: NSView {
    var fraction = 0.0 { didSet { needsDisplay = true } }
    override func draw(_ dirty: NSRect) {
        let r = bounds.insetBy(dx: 2, dy: 4)
        NSColor.quaternaryLabelColor.setFill()
        NSBezierPath(roundedRect: r, xRadius: 3, yRadius: 3).fill()
        NSColor.controlAccentColor.withAlphaComponent(0.55).setFill()
        NSBezierPath(roundedRect: NSRect(x: r.minX, y: r.minY, width: r.width * fraction, height: r.height), xRadius: 3, yRadius: 3).fill()
        let t = NSAttributedString(string: String(format: "%.1f%%", fraction * 100), attributes: [
            .font: NSFont.monospacedDigitSystemFont(ofSize: 10, weight: .regular), .foregroundColor: NSColor.labelColor])
        t.draw(at: NSPoint(x: r.midX - t.size().width / 2, y: r.midY - t.size().height / 2))
    }
}

final class AppController: NSObject, NSApplicationDelegate, NSOutlineViewDataSource, NSOutlineViewDelegate,
                           NSTableViewDataSource, NSTableViewDelegate, NSMenuItemValidation {
    let window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 1180, height: 800),
                          styleMask: [.titled, .closable, .miniaturizable, .resizable], backing: .buffered, defer: false)
    let outline = NSOutlineView(), extTable = NSTableView(), map = TreemapView()
    let status = NSTextField(labelWithString: ""), spinner = NSProgressIndicator()
    let accessButton = NSButton(), stopButton = NSButton()
    var scanner: Scanner?, timer: Timer?
    var result: ScanResult?, zoom: Node?
    var ranked: [ExtStat] = [], colors: [Int32: RGB] = [:]
    var lastPath: String?
    var syncing = false
    var onScanned: (() -> Void)?

    // MARK: Window

    func applicationDidFinishLaunching(_ n: Notification) {
        buildMenu()
        func button(_ title: String, _ symbol: String, _ action: Selector) -> NSButton {
            let b = NSButton(title: title, target: self, action: action)
            b.image = NSImage(systemSymbolName: symbol, accessibilityDescription: title)
            b.imagePosition = .imageLeading
            b.bezelStyle = .rounded
            return b
        }
        let gap = NSView()
        gap.setContentHuggingPriority(.init(1), for: .horizontal)
        stopButton.title = "Stop"; stopButton.bezelStyle = .rounded
        stopButton.target = self; stopButton.action = #selector(stopScan); stopButton.isHidden = true
        spinner.style = .spinning; spinner.controlSize = .small; spinner.isDisplayedWhenStopped = false
        let bar = NSStackView(views: [
            button("Home", "house", #selector(scanHome)), button("Whole Disk", "internaldrive", #selector(scanDisk)),
            button("Folder…", "folder", #selector(scanFolder)), button("Rescan", "arrow.clockwise", #selector(rescan)),
            gap, spinner, stopButton,
            button("Zoom In", "plus.magnifyingglass", #selector(zoomIn)), button("Zoom Out", "minus.magnifyingglass", #selector(zoomOut)),
            button("Reveal", "magnifyingglass", #selector(reveal)), button("Trash", "trash", #selector(trash)),
        ])
        bar.edgeInsets = NSEdgeInsets(top: 8, left: 10, bottom: 8, right: 10)

        func column(_ t: NSTableView, _ id: String, _ title: String, _ w: CGFloat) {
            let c = NSTableColumn(identifier: .init(id))
            c.title = title; c.width = w
            t.addTableColumn(c)
            if t is NSOutlineView && id == "name" { (t as! NSOutlineView).outlineTableColumn = c }
        }
        column(outline, "name", "Name", 300); column(outline, "pct", "% of parent", 110)
        column(outline, "size", "Size", 90); column(outline, "files", "Files", 80)
        column(extTable, "ext", "Type", 90); column(extTable, "esize", "Size", 75); column(extTable, "efiles", "Files", 60)
        outline.dataSource = self; outline.delegate = self
        extTable.dataSource = self; extTable.delegate = self
        outline.menu = contextMenu(); map.menu = contextMenu()
        outline.doubleAction = #selector(zoomIn); outline.target = self
        for t in [outline, extTable] { t.rowHeight = 20; t.usesAlternatingRowBackgroundColors = true; t.style = .plain
            t.columnAutoresizingStyle = .firstColumnOnlyAutoresizingStyle }

        func scroll(_ v: NSView) -> NSScrollView {
            let s = NSScrollView()
            s.documentView = v; s.hasVerticalScroller = true; s.hasHorizontalScroller = true; s.autohidesScrollers = true
            return s
        }
        let top = NSSplitView(), main = NSSplitView()
        top.isVertical = true; top.dividerStyle = .thin; main.dividerStyle = .thin
        top.addArrangedSubview(scroll(outline)); top.addArrangedSubview(scroll(extTable))
        main.addArrangedSubview(top); main.addArrangedSubview(map)

        accessButton.title = "Full Disk Access…"; accessButton.bezelStyle = .rounded; accessButton.controlSize = .small
        accessButton.target = self; accessButton.action = #selector(openAccess); accessButton.isHidden = true
        status.lineBreakMode = .byTruncatingMiddle
        status.setContentCompressionResistancePriority(.init(1), for: .horizontal)
        status.setContentHuggingPriority(.init(1), for: .horizontal)
        let foot = NSStackView(views: [status, accessButton])
        foot.edgeInsets = NSEdgeInsets(top: 4, left: 10, bottom: 4, right: 10)

        let content = NSView()
        for v in [bar, main, foot] { v.translatesAutoresizingMaskIntoConstraints = false; content.addSubview(v)
            v.leadingAnchor.constraint(equalTo: content.leadingAnchor).isActive = true
            v.trailingAnchor.constraint(equalTo: content.trailingAnchor).isActive = true }
        NSLayoutConstraint.activate([
            bar.topAnchor.constraint(equalTo: content.topAnchor), bar.heightAnchor.constraint(equalToConstant: 42),
            main.topAnchor.constraint(equalTo: bar.bottomAnchor), foot.topAnchor.constraint(equalTo: main.bottomAnchor),
            foot.bottomAnchor.constraint(equalTo: content.bottomAnchor), foot.heightAnchor.constraint(equalToConstant: 28),
        ])
        map.message = "Pick Home, Whole Disk or a folder to see what is using space."
        map.onHover = { [weak self] in self?.showStatus($0) }
        map.onSelect = { [weak self] in self?.select($0) }
        map.onZoom = { [weak self] in self?.zoomToward($0) }

        window.title = "MacDirStat"
        window.contentView = content
        window.minSize = NSSize(width: 860, height: 480)
        window.isReleasedWhenClosed = false
        window.center()
        window.setFrameAutosaveName("main")
        window.makeKeyAndOrderFront(nil)
        content.layoutSubtreeIfNeeded()
        main.setPosition(main.bounds.height * 0.45, ofDividerAt: 0)
        top.setPosition(top.bounds.width - 290, ofDividerAt: 0)
        outline.sizeToFit(); extTable.sizeToFit()
        NSApp.activate(ignoringOtherApps: true)
    }

    func applicationShouldTerminateAfterLastWindowClosed(_ s: NSApplication) -> Bool { true }

    func item(_ title: String, _ action: Selector, _ key: String = "") -> NSMenuItem {
        let i = NSMenuItem(title: title, action: action, keyEquivalent: key)
        i.target = self
        return i
    }

    func contextMenu() -> NSMenu {
        let m = NSMenu()
        m.items = [item("Reveal in Finder", #selector(reveal)), item("Copy Path", #selector(copyPath)),
                   item("Zoom In", #selector(zoomIn)), .separator(), item("Move to Trash…", #selector(trash))]
        return m
    }

    func buildMenu() {
        let app = NSMenu(), file = NSMenu(title: "File"), view = NSMenu(title: "View"), bar = NSMenu()
        app.addItem(item("About MacDirStat", #selector(about)))
        app.addItem(.separator())
        app.addItem(withTitle: "Quit MacDirStat", action: #selector(NSApplication.terminate(_:)), keyEquivalent: "q")
        file.items = [item("Scan Home", #selector(scanHome), "h"), item("Scan Whole Disk", #selector(scanDisk), "d"),
                      item("Scan Folder…", #selector(scanFolder), "o"), item("Rescan", #selector(rescan), "r"), .separator(),
                      item("Reveal in Finder", #selector(reveal), "e"), item("Copy Path", #selector(copyPath), "c"),
                      item("Move to Trash…", #selector(trash), "\u{8}")]
        file.items[0].keyEquivalentModifierMask = [.command, .shift]
        view.items = [item("Zoom In", #selector(zoomIn), "+"), item("Zoom Out", #selector(zoomOut), "-")]
        for m in [app, file, view] { let i = NSMenuItem(); i.submenu = m; bar.addItem(i) }
        NSApp.mainMenu = bar
    }

    @objc func about() {
        let centered = NSMutableParagraphStyle()
        centered.alignment = .center
        NSApp.orderFrontStandardAboutPanel(options: [.credits: NSAttributedString(
            string: "Open source under the MIT License.\nSponsored by Drivers4Me.",
            attributes: [.font: NSFont.systemFont(ofSize: 11), .foregroundColor: NSColor.labelColor, .paragraphStyle: centered])])
    }

    func validateMenuItem(_ i: NSMenuItem) -> Bool {
        switch i.action {
        case #selector(reveal), #selector(copyPath), #selector(zoomIn): return selection != nil
        case #selector(trash): return selection != nil && selection !== result?.root
        case #selector(zoomOut): return zoom != nil && zoom !== result?.root
        case #selector(rescan): return lastPath != nil
        default: return true
        }
    }

    // MARK: Scanning

    @objc func scanHome() { scan(NSHomeDirectory()) }
    @objc func scanDisk() { scan("/") }
    @objc func rescan() { if let p = lastPath { scan(p) } }
    @objc func scanFolder() {
        let p = NSOpenPanel()
        p.canChooseDirectories = true; p.canChooseFiles = false; p.prompt = "Scan"
        if p.runModal() == .OK, let u = p.url { scan(u.path) }
    }
    @objc func stopScan() { scanner?.cancel() }

    func scan(_ path: String) {
        scanner?.cancel()
        // Drop every reference to the old tree first: nodes do not retain their parents.
        syncing = true
        zoom = nil; map.selected = nil; map.show(nil)
        ranked = []; result = nil
        outline.reloadData(); extTable.reloadData()
        syncing = false
        accessButton.isHidden = true
        lastPath = path
        map.message = "Scanning \(path)…"
        window.title = "MacDirStat — \(path)"
        spinner.startAnimation(nil); stopButton.isHidden = false

        let s = Scanner(path: path), began = Date()
        scanner = s
        timer?.invalidate()
        timer = Timer.scheduledTimer(withTimeInterval: 0.15, repeats: true) { [weak self] _ in
            let p = s.progress
            self?.status.stringValue = "Scanning… \(p.files.formatted()) files, \(bytes(p.bytes))"
        }
        s.start { r in
            DispatchQueue.main.async {
                guard self.scanner === s else { return }
                self.scanner = nil
                self.timer?.invalidate()
                self.spinner.stopAnimation(nil); self.stopButton.isHidden = true
                guard let r else {
                    self.map.message = "Scan stopped."
                    self.status.stringValue = ""
                    return
                }
                self.show(r, seconds: Date().timeIntervalSince(began))
            }
        }
    }

    func show(_ r: ScanResult, seconds: Double) {
        result = r
        zoom = r.root
        recolor()
        outline.reloadData()
        outline.expandItem(r.root)
        map.show(r.root)
        var s = "\(r.root.files.formatted()) files, \(bytes(r.root.size)) in \(String(format: "%.1f", seconds)) s"
        if r.unreadable > 0 { s += " — \(r.unreadable) folders could not be read" }
        status.stringValue = s
        accessButton.isHidden = r.unreadable == 0
        onScanned?()
    }

    /// Colours follow the current ranking; a selected type stays lit while the rest dims.
    func recolor() {
        guard let result else { return }
        ranked = result.rankedStats
        colors = extensionColors(ranked)
        extTable.reloadData()
        applyMapColors()
    }

    func applyMapColors() {
        let c = colors, row = extTable.selectedRow
        let lit = ranked.indices.contains(row) ? ranked[row].id : nil
        map.color = { id in
            let base = c[id] ?? otherColor
            return lit == nil || lit == id ? base : base * 0.25
        }
    }

    // MARK: Selection and zoom

    var selection: Node? {
        let row = outline.clickedRow >= 0 ? outline.clickedRow : outline.selectedRow
        return row >= 0 ? outline.item(atRow: row) as? Node : nil
    }

    func showStatus(_ n: Node?) {
        guard scanner == nil, let n = n ?? map.selected else { return }
        status.stringValue = "\(bytes(n.size))   \(n.path)"
    }

    func select(_ n: Node) {
        var chain: [Node] = []
        var p = n.parent
        while let c = p { chain.append(c); p = c.parent }
        syncing = true
        chain.reversed().forEach { outline.expandItem($0) }
        let row = outline.row(forItem: n)
        if row >= 0 {
            outline.selectRowIndexes([row], byExtendingSelection: false)
            outline.scrollRowToVisible(row)
        }
        syncing = false
        map.selected = n
        showStatus(n)
    }

    func setZoom(_ n: Node) {
        zoom = n
        map.show(n)
        window.title = "MacDirStat — \(n.path)"
    }

    @objc func zoomIn() {
        guard var n = selection else { return }
        if !n.isDir, let p = n.parent { n = p }
        setZoom(n)
    }

    @objc func zoomOut() {
        if let z = zoom, let p = z.parent { setZoom(p) }
    }

    /// Double-click on the map goes one folder deeper toward the clicked file.
    func zoomToward(_ n: Node) {
        var c = n
        while let p = c.parent, p !== zoom { c = p }
        if c.isDir { setZoom(c) }
    }

    // MARK: Actions

    @objc func reveal() {
        if let n = selection { NSWorkspace.shared.activateFileViewerSelecting([URL(fileURLWithPath: n.path)]) }
    }

    @objc func copyPath() {
        guard let n = selection else { return }
        NSPasteboard.general.clearContents()
        NSPasteboard.general.setString(n.path, forType: .string)
    }

    @objc func openAccess() {
        NSWorkspace.shared.open(URL(string: "x-apple.systempreferences:com.apple.preference.security?Privacy_AllFiles")!)
    }

    func alert(_ title: String, _ text: String) {
        let a = NSAlert()
        a.messageText = title; a.informativeText = text
        a.runModal()
    }

    @objc func trash() {
        guard let n = selection, let result, n !== result.root else { return }
        let path = n.path, home = NSHomeDirectory()
        if home == path || home.hasPrefix(path + "/") || path == home + "/Library" {
            return alert("MacDirStat won't trash this folder", "\(path) is needed by macOS or your account.")
        }
        let a = NSAlert()
        a.alertStyle = .warning
        a.messageText = "Move “\(n.name)” to the Trash?"
        a.informativeText = "\(path)\n\(bytes(n.size)), \(n.files.formatted()) files. Space is freed once you empty the Trash."
        a.addButton(withTitle: "Move to Trash"); a.addButton(withTitle: "Cancel")
        guard a.runModal() == .alertFirstButtonReturn else { return }
        do { try FileManager.default.trashItem(at: URL(fileURLWithPath: path), resultingItemURL: nil) } catch {
            return alert("Could not move to Trash", error.localizedDescription)
        }
        let parent = n.parent!
        let newZoom = zoom.map { $0.isInside(n) ? parent : $0 } ?? result.root
        map.treeLock.lock()
        result.remove(n)
        map.treeLock.unlock()
        syncing = true
        outline.reloadData()
        recolor()
        syncing = false
        setZoom(newZoom)
        select(parent)
    }

    // MARK: Folder tree

    func outlineView(_ o: NSOutlineView, numberOfChildrenOfItem i: Any?) -> Int {
        guard let result else { return 0 }
        return (i as? Node)?.children.count ?? (result.root.isDir ? 1 : 0)
    }
    func outlineView(_ o: NSOutlineView, child k: Int, ofItem i: Any?) -> Any { (i as? Node)?.children[k] ?? result!.root }
    func outlineView(_ o: NSOutlineView, isItemExpandable i: Any) -> Bool { !(i as! Node).children.isEmpty }

    func cell(_ t: NSTableView, _ id: String, image: Bool = false) -> NSTableCellView {
        if let c = t.makeView(withIdentifier: .init(id), owner: nil) as? NSTableCellView { return c }
        let c = NSTableCellView(), label = NSTextField(labelWithString: "")
        c.identifier = .init(id)
        label.lineBreakMode = .byTruncatingMiddle
        label.font = image ? .systemFont(ofSize: 12) : .monospacedDigitSystemFont(ofSize: 12, weight: .regular)
        label.alignment = image ? .left : .right
        label.translatesAutoresizingMaskIntoConstraints = false
        c.addSubview(label); c.textField = label
        var lead = c.leadingAnchor
        if image {
            let v = NSImageView()
            v.translatesAutoresizingMaskIntoConstraints = false
            c.addSubview(v); c.imageView = v
            NSLayoutConstraint.activate([v.leadingAnchor.constraint(equalTo: c.leadingAnchor, constant: 2),
                                         v.widthAnchor.constraint(equalToConstant: 16), v.heightAnchor.constraint(equalToConstant: 16),
                                         v.centerYAnchor.constraint(equalTo: c.centerYAnchor)])
            lead = v.trailingAnchor
        }
        NSLayoutConstraint.activate([label.leadingAnchor.constraint(equalTo: lead, constant: 4),
                                     label.trailingAnchor.constraint(equalTo: c.trailingAnchor, constant: -4),
                                     label.centerYAnchor.constraint(equalTo: c.centerYAnchor)])
        return c
    }

    func outlineView(_ o: NSOutlineView, viewFor col: NSTableColumn?, item: Any) -> NSView? {
        let n = item as! Node, id = col!.identifier.rawValue
        if id == "pct" {
            let b = o.makeView(withIdentifier: .init("pct"), owner: nil) as? BarCell ?? BarCell()
            b.identifier = .init("pct")
            let whole = n.parent?.size ?? n.size
            b.fraction = whole > 0 ? Double(n.size) / Double(whole) : 0
            return b
        }
        let c = cell(o, id, image: id == "name")
        switch id {
        case "name":
            c.textField?.stringValue = n.name
            c.imageView?.image = NSImage(systemSymbolName: n.isDir ? "folder.fill" : "doc", accessibilityDescription: nil)
            c.imageView?.contentTintColor = n.isDir ? .controlAccentColor : .secondaryLabelColor
        case "size": c.textField?.stringValue = bytes(n.size)
        default: c.textField?.stringValue = n.isDir ? n.files.formatted() : ""
        }
        return c
    }

    func outlineViewSelectionDidChange(_ note: Notification) {
        guard !syncing, outline.selectedRow >= 0, let n = outline.item(atRow: outline.selectedRow) as? Node else { return }
        map.selected = n
        showStatus(n)
    }

    // MARK: File types

    func numberOfRows(in t: NSTableView) -> Int { ranked.count }

    func tableView(_ t: NSTableView, viewFor col: NSTableColumn?, row: Int) -> NSView? {
        let s = ranked[row], id = col!.identifier.rawValue
        let c = cell(t, id, image: id == "ext")
        switch id {
        case "ext":
            c.textField?.stringValue = s.id == 0 ? "(no extension)" : "." + result!.extNames[Int(s.id)]
            let rgb = colors[s.id] ?? otherColor
            c.imageView?.image = NSImage(systemSymbolName: "square.fill", accessibilityDescription: nil)
            c.imageView?.contentTintColor = NSColor(srgbRed: rgb.x, green: rgb.y, blue: rgb.z, alpha: 1)
        case "esize": c.textField?.stringValue = bytes(s.bytes)
        default: c.textField?.stringValue = s.files.formatted()
        }
        return c
    }

    func tableViewSelectionDidChange(_ note: Notification) {
        guard !syncing, note.object as? NSTableView === extTable else { return }
        applyMapColors()
        map.refresh()
    }

    // Clicking the selected type again clears the highlight.
    func tableView(_ t: NSTableView, shouldSelectRow row: Int) -> Bool {
        guard t === extTable, t.selectedRow == row else { return true }
        t.deselectAll(nil)
        return false
    }
}

let args = CommandLine.arguments
if args.count >= 3, args[1] == "--scan" {
    // Headless: print the biggest items in a folder.
    let began = Date(), sem = DispatchSemaphore(value: 0)
    let path = URL(fileURLWithPath: args[2]).standardizedFileURL.path
    Scanner(path: path).start { r in
        let r = r!
        print("\(r.root.size) bytes (\(bytes(r.root.size))), \(r.root.files) files, \(r.unreadable) unreadable, \(String(format: "%.2f", Date().timeIntervalSince(began))) s")
        for c in r.root.children.prefix(15) { print("  \(bytes(c.size))\t\(c.name)") }
        sem.signal()
    }
    sem.wait()
    exit(0)
}

let app = NSApplication.shared
let controller = AppController()
app.delegate = controller
app.setActivationPolicy(.regular)
if args.count >= 4, args[1] == "--snapshot" {
    // Scans a folder, saves a picture of the window, quits. Used to check the UI from a script.
    controller.onScanned = {
        let root = controller.result!.root
        if let n = root.children.first { controller.select(n.children.first ?? n) }
        DispatchQueue.main.asyncAfter(deadline: .now() + 1.5) {
            let v = controller.window.contentView!, rep = v.bitmapImageRepForCachingDisplay(in: v.bounds)!
            v.cacheDisplay(in: v.bounds, to: rep)
            try! rep.representation(using: .png, properties: [:])!.write(to: URL(fileURLWithPath: args[3]))
            exit(0)
        }
    }
    DispatchQueue.main.async { controller.scan(args[2]) }
}
if args.count >= 3, args[1] == "--open" {
    DispatchQueue.main.async { controller.scan(URL(fileURLWithPath: args[2]).standardizedFileURL.path) }
}
app.run()
