import AppKit

typealias RGB = SIMD3<Double>

struct TreemapImage {
    let image: CGImage
    let width: Int, height: Int
    let owner: [Int32]                       // pixel -> index into leaves, for hit testing
    let leaves: [Node]
    let rects: [ObjectIdentifier: CGRect]    // in pixels, every node large enough to lay out
}

/// Squarified treemap (Bruls et al.) with cushion shading (van Wijk), the WinDirStat look.
struct TreemapRenderer {
    let width: Int, height: Int
    let color: (Int32) -> RGB
    private var pixels: [UInt32]
    private var owner: [Int32]
    private var leaves: [Node] = []
    private var rects: [ObjectIdentifier: CGRect] = [:]

    private struct Surface { var x1 = 0.0, x2 = 0.0, y1 = 0.0, y2 = 0.0 }
    private struct Box { var x, y, w, h: Double }

    static func render(_ root: Node, width: Int, height: Int, color: @escaping (Int32) -> RGB) -> TreemapImage? {
        guard width > 0, height > 0 else { return nil }
        var r = TreemapRenderer(width: width, height: height, color: color)
        r.layout(root, Box(x: 0, y: 0, w: Double(width), h: Double(height)), Surface(), 0)
        guard let provider = CGDataProvider(data: r.pixels.withUnsafeBytes { Data($0) } as CFData),
              let img = CGImage(width: width, height: height, bitsPerComponent: 8, bitsPerPixel: 32,
                                bytesPerRow: width * 4, space: CGColorSpace(name: CGColorSpace.sRGB)!,
                                bitmapInfo: CGBitmapInfo(rawValue: CGImageAlphaInfo.noneSkipFirst.rawValue
                                                         | CGBitmapInfo.byteOrder32Little.rawValue),
                                provider: provider, decode: nil, shouldInterpolate: false,
                                intent: .defaultIntent)
        else { return nil }
        return TreemapImage(image: img, width: width, height: height, owner: r.owner, leaves: r.leaves, rects: r.rects)
    }

    private init(width: Int, height: Int, color: @escaping (Int32) -> RGB) {
        self.width = width
        self.height = height
        self.color = color
        pixels = Array(repeating: 0xFF20_2020, count: width * height)
        owner = Array(repeating: -1, count: width * height)
    }

    private mutating func layout(_ n: Node, _ b: Box, _ parent: Surface, _ ridge: Double) {
        rects[ObjectIdentifier(n)] = CGRect(x: b.x, y: b.y, width: b.w, height: b.h)
        var s = parent
        if ridge > 0, b.w > 0, b.h > 0 {   // the root itself gets no cushion
            s.x1 += 4 * ridge * (2 * b.x + b.w) / b.w
            s.x2 -= 4 * ridge / b.w
            s.y1 += 4 * ridge * (2 * b.y + b.h) / b.h
            s.y2 -= 4 * ridge / b.h
        }
        guard n.isDir, n.size > 0, b.w * b.h >= 4, !n.children.isEmpty else {
            paint(n, b, s)
            return
        }

        let kids = n.children                 // already sorted, largest first
        let scale = b.w * b.h / Double(n.size)
        var free = b, i = 0
        while i < kids.count, kids[i].size > 0 {
            let side = min(free.w, free.h)
            if side <= 0 { break }
            // Grow the row while that makes its worst aspect ratio better.
            let largest = Double(kids[i].size) * scale
            var sum = largest, end = i + 1
            var worst = max(side * side / largest, largest / (side * side))
            while end < kids.count, kids[end].size > 0 {
                let a = Double(kids[end].size) * scale, next = sum + a
                let ratio = max(side * side * largest / (next * next), next * next / (side * side * a))
                if ratio > worst { break }
                worst = ratio; sum = next; end += 1
            }
            let thick = sum / side
            var pos = 0.0
            for k in i..<end {
                let len = Double(kids[k].size) * scale / thick
                let box = free.w >= free.h
                    ? Box(x: free.x, y: free.y + pos, w: thick, h: len)
                    : Box(x: free.x + pos, y: free.y, w: len, h: thick)
                layout(kids[k], box, s, ridge == 0 ? 0.2 : ridge * 0.75)
                pos += len
            }
            if free.w >= free.h { free.x += thick; free.w -= thick } else { free.y += thick; free.h -= thick }
            i = end
        }
    }

    private mutating func paint(_ n: Node, _ b: Box, _ s: Surface) {
        let x0 = max(0, Int(b.x.rounded())), x1 = min(width, Int((b.x + b.w).rounded()))
        let y0 = max(0, Int(b.y.rounded())), y1 = min(height, Int((b.y + b.h).rounded()))
        guard x0 < x1, y0 < y1 else { return }
        // A folder too small to subdivide borrows the colour of its largest file.
        var sample = n
        while sample.isDir, let first = sample.children.first { sample = first }
        let base = color(sample.isDir ? 0 : sample.ext)
        let id = Int32(leaves.count)
        leaves.append(n)
        for y in y0..<y1 {
            let ny = -(2 * s.y2 * (Double(y) + 0.5) + s.y1)
            for x in x0..<x1 {
                let nx = -(2 * s.x2 * (Double(x) + 0.5) + s.x1)
                let light = (-0.0976 * nx - 0.1952 * ny + 0.9759) / (nx * nx + ny * ny + 1).squareRoot()
                let c = (base * (0.22 + 0.9 * max(0, light))).clamped(lowerBound: .zero, upperBound: .one) * 255
                pixels[y * width + x] = 0xFF00_0000 | UInt32(c.x) << 16 | UInt32(c.y) << 8 | UInt32(c.z)
                owner[y * width + x] = id
            }
        }
    }
}

final class TreemapView: NSView {
    var onHover: ((Node?) -> Void)?
    var onSelect: ((Node) -> Void)?
    var onZoom: ((Node) -> Void)?
    var color: (Int32) -> RGB = { _ in RGB(0.6, 0.6, 0.6) }
    var message = "" { didSet { needsDisplay = true } }
    var selected: Node? { didSet { needsDisplay = true } }
    private(set) var map: TreemapImage?
    private var root: Node?
    private var generation = 0
    /// Held while a render walks the tree, so edits to the tree must take it too.
    let treeLock = NSLock()

    override var isFlipped: Bool { true }

    func show(_ node: Node?) {
        root = node
        map = nil
        refresh()
    }

    func refresh(after delay: Double = 0) {
        generation += 1
        let gen = generation
        needsDisplay = true
        guard root != nil else { return }
        DispatchQueue.main.asyncAfter(deadline: .now() + delay) { [weak self] in
            guard let self, gen == self.generation, let root = self.root else { return }
            let px = self.convertToBacking(self.bounds).size
            let color = self.color, lock = self.treeLock
            let t = Thread {
                lock.lock()
                let m = TreemapRenderer.render(root, width: Int(px.width), height: Int(px.height), color: color)
                lock.unlock()
                DispatchQueue.main.async {
                    guard gen == self.generation else { return }
                    self.map = m
                    self.needsDisplay = true
                }
            }
            t.stackSize = 64 << 20
            t.qualityOfService = .userInitiated
            t.start()
        }
    }

    override func setFrameSize(_ s: NSSize) {
        let changed = s != frame.size
        super.setFrameSize(s)
        if changed { refresh(after: 0.12) }
    }

    override func viewDidChangeBackingProperties() { refresh() }

    override func draw(_ dirty: NSRect) {
        NSColor(white: 0.12, alpha: 1).setFill()
        bounds.fill()
        guard let map else {
            let text = NSAttributedString(string: root == nil ? message : "", attributes: [
                .font: NSFont.systemFont(ofSize: 15), .foregroundColor: NSColor(white: 0.7, alpha: 1)])
            let s = text.size()
            text.draw(at: NSPoint(x: (bounds.width - s.width) / 2, y: (bounds.height - s.height) / 2))
            return
        }
        NSImage(cgImage: map.image, size: bounds.size)
            .draw(in: bounds, from: .zero, operation: .copy, fraction: 1, respectFlipped: true, hints: nil)

        // Items too small to have a box highlight their nearest visible folder.
        var n = selected
        while let c = n, map.rects[ObjectIdentifier(c)] == nil { n = c.parent }
        if let c = n, c !== root, let r = map.rects[ObjectIdentifier(c)] {
            let sx = bounds.width / CGFloat(map.width), sy = bounds.height / CGFloat(map.height)
            let box = CGRect(x: r.minX * sx, y: r.minY * sy, width: max(4, r.width * sx), height: max(4, r.height * sy))
            for (color, width) in [(NSColor.black, 4.0), (NSColor.white, 2.0)] {
                color.setStroke()
                let p = NSBezierPath(rect: box.insetBy(dx: 1, dy: 1))
                p.lineWidth = width
                p.stroke()
            }
        }
    }

    private func node(at e: NSEvent) -> Node? {
        guard let map else { return nil }
        let p = convert(e.locationInWindow, from: nil)
        guard bounds.contains(p) else { return nil }
        let x = min(map.width - 1, max(0, Int(p.x / bounds.width * CGFloat(map.width))))
        let y = min(map.height - 1, max(0, Int(p.y / bounds.height * CGFloat(map.height))))
        let id = map.owner[y * map.width + x]
        return id < 0 ? nil : map.leaves[Int(id)]
    }

    override func updateTrackingAreas() {
        super.updateTrackingAreas()
        trackingAreas.forEach(removeTrackingArea)
        addTrackingArea(NSTrackingArea(rect: .zero, options: [.mouseMoved, .mouseEnteredAndExited, .activeInKeyWindow, .inVisibleRect], owner: self))
    }

    override func mouseMoved(with e: NSEvent) { onHover?(node(at: e)) }
    override func mouseExited(with e: NSEvent) { onHover?(nil) }
    override func mouseDown(with e: NSEvent) {
        guard let n = node(at: e) else { return }
        if e.clickCount == 2 { onZoom?(n) } else { onSelect?(n) }
    }
    override func menu(for e: NSEvent) -> NSMenu? {
        guard let n = node(at: e) else { return nil }
        onSelect?(n)
        return menu
    }
}
