import Foundation

final class Node {
    let name: String
    let isDir: Bool
    var size: Int64
    var files: Int32
    var ext: Int32 = 0
    var children: [Node] = []
    // Unretained to keep millions of nodes cheap; the scan's root keeps every parent alive.
    unowned(unsafe) var parent: Node?

    init(name: String, isDir: Bool, size: Int64, parent: Node?) {
        self.name = name
        self.isDir = isDir
        self.size = size
        self.files = isDir ? 0 : 1
        self.parent = parent
    }

    /// The root node's name is its absolute path.
    var path: String {
        guard let parent else { return name }
        let base = parent.path
        return base == "/" ? "/" + name : base + "/" + name
    }

    func isInside(_ other: Node) -> Bool {
        var n: Node? = self
        while let c = n {
            if c === other { return true }
            n = c.parent
        }
        return false
    }
}

struct ExtStat {
    let id: Int32
    var bytes: Int64 = 0
    var files = 0
}

final class ScanResult {
    let root: Node
    let unreadable: Int
    let rootReadable: Bool
    private(set) var extNames = [""]
    private(set) var stats = [ExtStat(id: 0)]
    private var ids: [String: Int32] = ["": 0]

    init(root: Node, unreadable: Int, rootReadable: Bool = true) {
        self.root = root
        self.unreadable = unreadable
        self.rootReadable = rootReadable
        finalize(root)
    }

    var rankedStats: [ExtStat] { stats.filter { $0.files > 0 }.sorted { $0.bytes > $1.bytes } }

    private func finalize(_ n: Node) {
        guard n.isDir else {
            n.ext = extID(n.name)
            stats[Int(n.ext)].bytes += n.size
            stats[Int(n.ext)].files += 1
            return
        }
        for c in n.children {
            finalize(c)
            n.size += c.size
            n.files += c.files
        }
        n.children.sort { $0.size > $1.size }
    }

    private func extID(_ name: String) -> Int32 {
        guard let dot = name.utf8.lastIndex(of: UInt8(ascii: ".")), dot != name.startIndex else { return 0 }
        let tail = name[name.index(after: dot)...]
        guard (1...12).contains(tail.utf8.count), !tail.contains(" ") else { return 0 }
        let key = tail.lowercased()
        if let id = ids[key] { return id }
        let id = Int32(extNames.count)
        ids[key] = id
        extNames.append(key)
        stats.append(ExtStat(id: id))
        return id
    }

    /// Detaches a node that no longer exists on disk and fixes every total above it.
    func remove(_ n: Node) {
        func forget(_ x: Node) {
            if x.isDir { x.children.forEach(forget) } else {
                stats[Int(x.ext)].bytes -= x.size
                stats[Int(x.ext)].files -= 1
            }
        }
        forget(n)
        n.parent?.children.removeAll { $0 === n }
        var p = n.parent
        while let c = p {
            c.size -= n.size
            c.files -= n.files
            c.parent?.children.sort { $0.size > $1.size }
            p = c.parent
        }
    }
}

/// Resolves symlinks such as /tmp, which the scanner itself never follows.
func realPath(_ p: String) -> String {
    guard let c = realpath(p, nil) else { return p }
    defer { free(c) }
    return String(cString: c)
}

/// Walks a tree with one worker per core using getattrlistbulk, which returns a whole
/// directory's names and sizes per syscall instead of one stat() per file.
final class Scanner {
    private let rootPath: String
    private let cond = NSCondition()
    private var pending: [(Node, String)] = []
    private var active = 0
    private var cancelled = false
    private var allowedDevices = Set<dev_t>()
    private let linkLock = NSLock()
    private var seenLinks = Set<UInt64>()
    private var fileCount = 0
    private var byteCount: Int64 = 0
    private var unreadable = 0
    private var rootReadable = true

    init(path: String) { rootPath = realPath(path) }

    var progress: (files: Int, bytes: Int64) {
        cond.lock(); defer { cond.unlock() }
        return (fileCount, byteCount)
    }

    func cancel() {
        cond.lock(); cancelled = true; cond.broadcast(); cond.unlock()
    }

    /// Calls back on a background thread; nil means cancelled.
    func start(_ done: @escaping (ScanResult?) -> Void) {
        // Never let a scan download cloud-only files.
        _ = setiopolicy_np(IOPOL_TYPE_VFS_MATERIALIZE_DATALESS_FILES, IOPOL_SCOPE_PROCESS,
                           IOPOL_MATERIALIZE_DATALESS_FILES_OFF)
        // The boot disk is two volumes stitched together by firmlinks, so "/" spans both.
        for p in rootPath == "/" ? ["/", "/System/Volumes/Data"] : [rootPath] {
            var st = stat()
            if stat(p, &st) == 0 { allowedDevices.insert(st.st_dev) }
        }
        let root = Node(name: rootPath, isDir: true, size: 0, parent: nil)
        pending = [(root, rootPath)]
        // Big stack: totals are computed recursively.
        let coordinator = Thread { [self] in
            let group = DispatchGroup()
            for _ in 0..<max(2, ProcessInfo.processInfo.activeProcessorCount) {
                group.enter()
                let t = Thread { self.work(); group.leave() }
                t.qualityOfService = .userInitiated
                t.start()
            }
            group.wait()
            done(cancelled ? nil : ScanResult(root: root, unreadable: unreadable, rootReadable: rootReadable))
        }
        coordinator.stackSize = 64 << 20
        coordinator.qualityOfService = .userInitiated
        coordinator.start()
    }

    private func work() {
        let bufSize = 256 << 10
        let buf = UnsafeMutableRawPointer.allocate(byteCount: bufSize, alignment: 16)
        defer { buf.deallocate() }
        cond.lock()
        while true {
            while pending.isEmpty && active > 0 && !cancelled { cond.wait() }
            guard !cancelled, let (node, path) = pending.popLast() else { break }
            active += 1
            cond.unlock()
            let r = autoreleasepool { read(node, path, buf, bufSize) }
            cond.lock()
            active -= 1
            pending.append(contentsOf: r.dirs)
            fileCount += r.files
            byteCount += r.bytes
            if !r.ok {
                unreadable += 1
                if node.parent == nil { rootReadable = false }
            }
            if r.dirs.count > 1 || active == 0 { cond.broadcast() }
        }
        cond.broadcast()
        cond.unlock()
    }

    // Attribute bits from <sys/attr.h>.
    private static let cmnName: UInt32 = 0x1, cmnObjType: UInt32 = 0x8, cmnFileID: UInt32 = 0x0200_0000
    private static let cmnError: UInt32 = 0x2000_0000, cmnReturned: UInt32 = 0x8000_0000
    private static let fileLinks: UInt32 = 0x1, fileAlloc: UInt32 = 0x4
    private static let typeDir: UInt32 = 2
    // Kernel paths and mount points that lead back to files already counted under "/".
    private static let aliases: Set<String> = ["/System/Volumes", "/.nofollow", "/.resolve", "/.vol"]

    private func read(_ node: Node, _ path: String, _ buf: UnsafeMutableRawPointer, _ bufSize: Int)
        -> (dirs: [(Node, String)], files: Int, bytes: Int64, ok: Bool) {
        var dirs: [(Node, String)] = [], files = 0, bytes: Int64 = 0
        let fd = open(path, O_RDONLY | O_DIRECTORY | O_NOFOLLOW | O_CLOEXEC)
        guard fd >= 0 else { return (dirs, 0, 0, false) }
        defer { close(fd) }
        var st = stat()
        // Skips other mounts (external drives, network shares, simulator images).
        guard fstat(fd, &st) == 0, allowedDevices.contains(st.st_dev) else { return (dirs, 0, 0, true) }

        var want = attrlist()
        want.bitmapcount = 5
        want.commonattr = Self.cmnReturned | Self.cmnError | Self.cmnName | Self.cmnObjType | Self.cmnFileID
        want.fileattr = Self.fileLinks | Self.fileAlloc
        var kids: [Node] = []
        var ok = true
        while true {
            let count = getattrlistbulk(fd, &want, buf, bufSize, 0)
            if count < 0 { ok = false }
            if count <= 0 { break }
            var entry = buf
            for _ in 0..<count {
                let length = Int(entry.loadUnaligned(as: UInt32.self))
                let common = entry.loadUnaligned(fromByteOffset: 4, as: UInt32.self)
                let fileBits = entry.loadUnaligned(fromByteOffset: 16, as: UInt32.self)
                var off = 24
                var failed = false, name = "", type: UInt32 = 0, inode: UInt64 = 0
                var links: UInt32 = 1, size: Int64 = 0
                if common & Self.cmnError != 0 {
                    failed = entry.loadUnaligned(fromByteOffset: off, as: UInt32.self) != 0
                    off += 4
                }
                if common & Self.cmnName != 0 {
                    let rel = Int(entry.loadUnaligned(fromByteOffset: off, as: Int32.self))
                    name = String(cString: (entry + off + rel).assumingMemoryBound(to: CChar.self))
                    off += 8
                }
                if common & Self.cmnObjType != 0 {
                    type = entry.loadUnaligned(fromByteOffset: off, as: UInt32.self); off += 4
                }
                if common & Self.cmnFileID != 0 {
                    inode = entry.loadUnaligned(fromByteOffset: off, as: UInt64.self); off += 8
                }
                if fileBits & Self.fileLinks != 0 {
                    links = entry.loadUnaligned(fromByteOffset: off, as: UInt32.self); off += 4
                }
                if fileBits & Self.fileAlloc != 0 {
                    size = entry.loadUnaligned(fromByteOffset: off, as: Int64.self)
                }
                entry += length
                if failed || name.isEmpty { continue }

                if type == Self.typeDir {
                    let full = path == "/" ? "/" + name : path + "/" + name
                    if Self.aliases.contains(full) { continue }
                    let child = Node(name: name, isDir: true, size: 0, parent: node)
                    kids.append(child)
                    dirs.append((child, full))
                } else {
                    if links > 1 {
                        // Hard links share storage: only the first one found carries the size.
                        let key = inode ^ (UInt64(UInt32(bitPattern: st.st_dev)) << 48)
                        linkLock.lock()
                        if !seenLinks.insert(key).inserted { size = 0 }
                        linkLock.unlock()
                    }
                    kids.append(Node(name: name, isDir: false, size: size, parent: node))
                    files += 1
                    bytes += size
                }
            }
        }
        node.children = kids
        return (dirs, files, bytes, ok)
    }
}
