import AppKit

let appVersion = "1.1.0"

/// The `macdirstat` command. Read-only on purpose: nothing here deletes files.
enum CLI {
    static let commands: Set<String> = ["tree", "files", "types", "map", "open", "help"]

    static let usage = """
    macdirstat \(appVersion): see what is using space on your Mac

    USAGE
      macdirstat [command] [folder] [options]

    COMMANDS
      tree    Folders and files sorted by size (default)
      files   The largest files anywhere under the folder
      types   Space used by each file type
      map     Save the treemap as a PNG
      open    Open the folder in the MacDirStat window

    The folder defaults to the current one.

    OPTIONS
      -d, --depth <n>      tree: levels to show (default 1)
      -n, --top <n>        Rows to show, per folder for tree (default 15, 0 for all)
      -m, --min <size>     Hide anything smaller, such as 500K, 100M or 1.5G
      -e, --ext <types>    files: only these types, such as mp4,mov
      -o, --output <file>  map: where to save (default macdirstat.png)
      -s, --size <WxH>     map: size in pixels (default 1600x1000)
          --json           Print JSON, with sizes in bytes
          --no-color       Plain text (also set by NO_COLOR, or when piped)
      -h, --help           Show this help
      -v, --version        Show the version

    EXAMPLES
      macdirstat ~/Downloads
      macdirstat tree ~/Library --depth 2 --min 1G
      macdirstat files ~ --ext mp4,mov --top 20
      macdirstat types ~/Projects --json
      macdirstat map ~ -o home.png --size 2560x1440

    EXIT STATUS
      0 success, 1 the folder could not be scanned or saved, 2 wrong usage
    """

    private struct Options {
        var command = "tree", folder = ".", depth = 1, top = 15
        var min: Int64 = 0, exts: Set<String> = [], output = "macdirstat.png"
        var width = 1600, height = 1000, json = false
        var color = isatty(STDOUT_FILENO) == 1 && ProcessInfo.processInfo.environment["NO_COLOR"] == nil
    }

    private static func fail(_ message: String, code: Int32) -> Never {
        FileHandle.standardError.write(Data("macdirstat: \(message)\n".utf8))
        exit(code)
    }

    static func parseSize(_ s: String) -> Int64? {
        var t = s.uppercased()
        if t.hasSuffix("B") { t.removeLast() }
        var unit = 1.0
        if let last = t.last, let i = "KMGT".firstIndex(of: last) {
            unit = pow(1000, Double("KMGT".distance(from: "KMGT".startIndex, to: i) + 1))
            t.removeLast()
        }
        guard let n = Double(t), n >= 0, n * unit < 1e18 else { return nil }
        return Int64(n * unit)
    }

    private static func parse(_ input: [String]) -> Options {
        var o = Options(), rest = input, folders: [String] = [], literal = false
        if let first = rest.first, commands.contains(first) { o.command = first; rest.removeFirst() }
        while !rest.isEmpty {
            var arg = rest.removeFirst()
            if literal || !arg.hasPrefix("-") || arg == "-" { folders.append(arg); continue }
            if arg.hasPrefix("--"), let eq = arg.firstIndex(of: "=") {
                rest.insert(String(arg[arg.index(after: eq)...]), at: 0)
                arg = String(arg[..<eq])
            }
            func value() -> String {
                if rest.isEmpty { fail("\(arg) needs a value", code: 2) }
                return rest.removeFirst()
            }
            func count() -> Int {
                let v = value()
                guard let n = Int(v), n >= 0 else { fail("\(arg) needs a whole number, not “\(v)”", code: 2) }
                return n
            }
            switch arg {
            case "--": literal = true
            case "-h", "--help": o.command = "help"
            case "-v", "--version": print(appVersion); exit(0)
            case "-d", "--depth": o.depth = count()
            case "-n", "--top": o.top = count()
            case "-m", "--min":
                let v = value()
                guard let n = parseSize(v) else { fail("“\(v)” is not a size; try 100M or 1.5G", code: 2) }
                o.min = n
            case "-e", "--ext":
                o.exts = Set(value().lowercased().split(separator: ",").map {
                    $0.trimmingCharacters(in: CharacterSet(charactersIn: ". "))
                })
            case "-o", "--output": o.output = value()
            case "-s", "--size":
                let v = value(), p = v.lowercased().split(separator: "x").compactMap { Int($0) }
                guard p.count == 2, p.allSatisfy((16...16384).contains) else {
                    fail("“\(v)” is not a picture size; try 1600x1000", code: 2)
                }
                (o.width, o.height) = (p[0], p[1])
            case "--json": o.json = true
            case "--no-color": o.color = false
            default: fail("unknown option \(arg); see macdirstat --help", code: 2)
            }
        }
        if folders.count > 1 { fail("give one folder at a time", code: 2) }
        o.folder = folders.first ?? "."
        return o
    }

    static func run(_ args: [String]) -> Never {
        let o = parse(args)
        if o.command == "help" { print(usage); exit(0) }
        var isDir: ObjCBool = false
        guard FileManager.default.fileExists(atPath: o.folder, isDirectory: &isDir) else {
            fail("no such folder: \(o.folder)", code: 1)
        }
        guard isDir.boolValue else { fail("not a folder: \(o.folder)", code: 1) }
        let folder = realPath(o.folder)
        if o.command == "open" { openWindow(folder) }

        let scanner = Scanner(path: folder), done = DispatchSemaphore(value: 0)
        // The report runs inside the callback because that thread has the deep stack recursion needs.
        scanner.start { r in
            clearProgress()
            guard let r, r.rootReadable else { fail("cannot read \(folder)", code: 1) }
            report(r, o)
            if r.unreadable > 0 {
                FileHandle.standardError.write(Data(("macdirstat: \(r.unreadable) folders could not be read; "
                    + "giving your terminal Full Disk Access may help\n").utf8))
            }
            done.signal()
        }
        while done.wait(timeout: .now() + 0.2) == .timedOut { showProgress(scanner) }
        exit(0)
    }

    // MARK: Progress

    private static let progressLock = NSLock()
    private static var progressEnded = false

    private static func showProgress(_ s: Scanner) {
        guard isatty(STDERR_FILENO) == 1 else { return }
        let p = s.progress
        progressLock.lock(); defer { progressLock.unlock() }
        if !progressEnded {
            FileHandle.standardError.write(Data("\r\u{1B}[KScanning… \(p.files.formatted()) files, \(bytes(p.bytes))".utf8))
        }
    }

    private static func clearProgress() {
        progressLock.lock(); defer { progressLock.unlock() }
        progressEnded = true
        if isatty(STDERR_FILENO) == 1 { FileHandle.standardError.write(Data("\r\u{1B}[K".utf8)) }
    }

    // MARK: Reports

    private static func report(_ r: ScanResult, _ o: Options) {
        switch o.command {
        case "files": files(r, o)
        case "types": types(r, o)
        case "map": map(r, o)
        default: tree(r, o)
        }
    }

    private static func limit<T>(_ a: [T], _ top: Int) -> ArraySlice<T> { top == 0 ? a[...] : a.prefix(top) }

    /// File names may hold control characters that would otherwise reach the terminal.
    static func safe(_ s: String) -> String {
        String(String.UnicodeScalarView(s.unicodeScalars.map { $0.properties.generalCategory == .control ? "?" : $0 }))
    }

    private static func paint(_ s: String, _ code: String, _ o: Options) -> String {
        o.color ? "\u{1B}[\(code)m\(s)\u{1B}[0m" : s
    }

    private static func pad(_ s: String, _ n: Int) -> String { String(repeating: " ", count: max(0, n - s.count)) + s }

    private static func row(_ size: Int64, of whole: Int64, _ label: String, _ o: Options) -> String {
        let f = whole > 0 ? Double(size) / Double(whole) : 0
        let full = Int((f * 10).rounded())
        let bar = paint(String(repeating: "█", count: full), "34", o)
            + paint(String(repeating: "░", count: 10 - full), "2", o)
        return "\(pad(bytes(size), 10))  \(pad(String(format: "%.1f%%", f * 100), 6))  \(bar)  \(label)"
    }

    private static func header(_ r: ScanResult, _ o: Options) {
        print(paint(safe(r.root.path), "1", o))
        print("\(bytes(r.root.size)) in \(r.root.files.formatted()) files\n")
    }

    private static func json(_ r: ScanResult, _ key: String, _ value: Any) {
        let d: [String: Any] = ["path": r.root.path, "bytes": r.root.size, "files": Int(r.root.files),
                                "unreadableFolders": r.unreadable, key: value]
        let data = try! JSONSerialization.data(withJSONObject: d, options: [.prettyPrinted, .sortedKeys, .withoutEscapingSlashes])
        print(String(decoding: data, as: UTF8.self))
    }

    private static func tree(_ r: ScanResult, _ o: Options) {
        func shown(_ n: Node) -> ArraySlice<Node> { limit(n.children.filter { $0.size >= o.min }, o.top) }
        if o.json {
            func items(_ n: Node, _ depth: Int) -> [[String: Any]] {
                guard depth > 0 else { return [] }
                return shown(n).map { c in
                    var d: [String: Any] = ["name": c.name, "type": c.isDir ? "folder" : "file",
                                            "bytes": c.size, "files": Int(c.files)]
                    if c.isDir && depth > 1 { d["children"] = items(c, depth - 1) }
                    return d
                }
            }
            return json(r, "children", items(r.root, o.depth))
        }
        header(r, o)
        func show(_ n: Node, _ level: Int) {
            guard level < o.depth else { return }
            let list = shown(n), indent = String(repeating: "  ", count: level)
            for c in list {
                let name = safe(c.name) + (c.isDir ? "/" : "")
                print(row(c.size, of: n.size, indent + (c.isDir ? paint(name, "36", o) : name), o))
                show(c, level + 1)
            }
            let hidden = n.children.count - list.count
            if hidden > 0 {
                let size = n.size - list.reduce(0) { $0 + $1.size }
                print("\(pad(bytes(size), 10))" + String(repeating: " ", count: 22) + indent + paint("… \(hidden.formatted()) more", "2", o))
            }
        }
        show(r.root, 0)
    }

    private static func files(_ r: ScanResult, _ o: Options) {
        var found: [Node] = []
        func walk(_ n: Node) {
            // Children are sorted, so nothing after the first small one can qualify.
            for c in n.children {
                if c.size < o.min { break }
                if c.isDir { walk(c) } else if o.exts.isEmpty || o.exts.contains(r.extNames[Int(c.ext)]) { found.append(c) }
            }
        }
        walk(r.root)
        found.sort { $0.size > $1.size }
        let list = limit(found, o.top)
        if o.json { return json(r, "largest", list.map { ["path": $0.path, "bytes": $0.size] }) }
        header(r, o)
        for n in list { print("\(pad(bytes(n.size), 10))  \(safe(n.path))") }
        if list.isEmpty { print("No matching files.") }
    }

    private static func types(_ r: ScanResult, _ o: Options) {
        let list = limit(r.rankedStats.filter { $0.bytes >= o.min }, o.top)
        if o.json {
            return json(r, "types", list.map { ["type": r.extNames[Int($0.id)], "bytes": $0.bytes, "files": $0.files] })
        }
        header(r, o)
        for s in list {
            let name = s.id == 0 ? "(no extension)" : "." + safe(r.extNames[Int(s.id)])
            print(row(s.bytes, of: r.root.size, "\(name)  " + paint("\(s.files.formatted()) files", "2", o), o))
        }
    }

    private static func map(_ r: ScanResult, _ o: Options) {
        let colors = extensionColors(r.rankedStats)
        guard let m = TreemapRenderer.render(r.root, width: o.width, height: o.height, color: { colors[$0] ?? otherColor }),
              let png = NSBitmapImageRep(cgImage: m.image).representation(using: .png, properties: [:])
        else { fail("could not draw the map", code: 1) }
        let url = URL(fileURLWithPath: o.output)
        do { try png.write(to: url, options: .atomic) } catch {
            fail("could not save \(o.output): \(error.localizedDescription)", code: 1)
        }
        if o.json { json(r, "image", url.path) } else { print("Saved \(url.path) (\(o.width)×\(o.height))") }
    }

    // MARK: Window

    private static func openWindow(_ folder: String) -> Never {
        // Homebrew runs this through a symlink, so find the bundle from the real file.
        var size: UInt32 = 0
        _NSGetExecutablePath(nil, &size)
        var buf = [CChar](repeating: 0, count: Int(size))
        _NSGetExecutablePath(&buf, &size)
        var app = URL(fileURLWithPath: realPath(String(cString: buf)))
        for _ in 0..<3 { app.deleteLastPathComponent() }
        guard app.pathExtension == "app" else { fail("the MacDirStat app was not found", code: 1) }
        let p = Process()
        p.executableURL = URL(fileURLWithPath: "/usr/bin/open")
        p.arguments = ["-n", "-a", app.path, "--args", "--open", folder]
        do { try p.run() } catch { fail(error.localizedDescription, code: 1) }
        p.waitUntilExit()
        exit(p.terminationStatus == 0 ? 0 : 1)
    }
}
