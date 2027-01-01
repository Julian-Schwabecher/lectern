// Screenshot timetables: straighten the page, recover each visual cell, then read the
// text inside it. Apple Vision still does the OCR. On macOS 26 a document-table reader
// is a second opinion when the cells themselves cannot be found.
import AppKit
import CryptoKit
import Vision

private struct Raster {
    var width: Int
    var height: Int
    var pixels: [UInt8] // RGBA, origin at the top left

    func rgb(_ x: Int, _ y: Int) -> (Int, Int, Int)? {
        guard x >= 0, y >= 0, x < width, y < height else { return nil }
        let i = (y * width + x) * 4
        return (Int(pixels[i]), Int(pixels[i + 1]), Int(pixels[i + 2]))
    }
}

private struct CellRect {
    var day: Int
    var box: CGRect // Vision normalized, origin at the bottom left
}

private struct TimeMark {
    var y: CGFloat
    var time: (h: Int, m: Int)
    var marked: Bool
}

private func hasMeridiem(_ text: String) -> Bool {
    text.range(of: #"(?i)\b(?:a\.?m\.?|p\.?m\.?)\b|[0-9]\s*(?:a\.?m\.?|p\.?m\.?)"#, options: .regularExpression) != nil
}

private func afternoonMarks(_ marks: [TimeMark]) -> [TimeMark] {
    let ordered = marks.sorted { $0.y > $1.y }
    var seenLate = false
    var out: [TimeMark] = []
    for var mark in ordered {
        if mark.time.h >= 11 { seenLate = true }
        if seenLate && !mark.marked && (1...7).contains(mark.time.h) {
            mark.time.h += 12
        }
        out.append(mark)
    }
    return out
}

private func raster(from image: CGImage) -> Raster? {
    let w = image.width, h = image.height
    guard w > 8, h > 8 else { return nil }
    var pixels = [UInt8](repeating: 0, count: w * h * 4)
    let ok = pixels.withUnsafeMutableBytes { raw -> Bool in
        guard let ctx = CGContext(data: raw.baseAddress, width: w, height: h, bitsPerComponent: 8, bytesPerRow: w * 4,
                                  space: CGColorSpaceCreateDeviceRGB(),
                                  bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue) else { return false }
        ctx.draw(image, in: CGRect(x: 0, y: 0, width: w, height: h))
        return true
    }
    return ok ? Raster(width: w, height: h, pixels: pixels) : nil
}

private func pale(_ p: (Int, Int, Int)) -> Bool { p.0 > 242 && p.1 > 242 && p.2 > 242 }
private func colored(_ p: (Int, Int, Int)) -> Bool { max(p.0, p.1, p.2) - min(p.0, p.1, p.2) > 28 && !pale(p) }
private func similar(_ a: (Int, Int, Int), _ b: (Int, Int, Int), tol: Int = 38) -> Bool {
    abs(a.0 - b.0) < tol && abs(a.1 - b.1) < tol && abs(a.2 - b.2) < tol
}

private func luminance(_ p: (Int, Int, Int)) -> Int { (p.0 + p.1 + p.2) / 3 }

/// SHA-256 of the image bytes, plus the pixel size. Same bytes and size reuse OCR.
private struct OcrCacheKey: Hashable {
    var digest: String
    var width: Int
    var height: Int
}

private struct ScheduleOcrPage {
    var text: String
    var boxes: [OcrBox]
    var image: CGImage
    var angle: Double?
}

private struct CachedOcrBoxRecord: Codable {
    var text: String
    var x: Double
    var y: Double
    var w: Double
    var h: Double

    init(_ box: OcrBox) {
        text = box.text
        x = Double(box.box.origin.x)
        y = Double(box.box.origin.y)
        w = Double(box.box.size.width)
        h = Double(box.box.size.height)
    }

    var ocrBox: OcrBox {
        OcrBox(text: text, box: CGRect(x: x, y: y, width: w, height: h))
    }
}

private struct CachedOcrPageRecord: Codable {
    var version: Int
    var build: String
    var text: String
    var boxes: [CachedOcrBoxRecord]
    var angle: Double?
    var width: Int
    var height: Int
}

private struct CachedTableRecord: Codable {
    var version: Int
    var build: String
    var lines: [String]?
    var width: Int
    var height: Int
}

/// Wrapper so a cached miss (`lines == nil`) stays in the dictionary.
private struct CachedTableHit {
    var lines: [String]?
}

private let scheduleOcrCacheVersion = 2
/// The cache holds parsed lines, not only raw text, so a new build or a new macOS reads the picture again.
private let scheduleOcrCacheBuild = [
    Bundle.main.object(forInfoDictionaryKey: "CFBundleVersion") as? String ?? "0",
    ProcessInfo.processInfo.operatingSystemVersionString,
].joined(separator: " · ")
/// Pictures kept on disk. The oldest go first.
private let scheduleOcrCacheLimit = 40
private let scheduleOcrCacheLock = NSLock()
private var scheduleOcrTableCache: [OcrCacheKey: CachedTableHit] = [:]
/// The tables of the picture that is being read. They take as long as its words, and the two don't wait for each other.
private var tableReading: TableReading?

private final class TableReading: @unchecked Sendable {
    let image: CGImage
    private let done = DispatchGroup()
    private var result: (lines: [String]?, failed: Bool) = (nil, true)

    @available(macOS 26.0, *)
    init(_ image: CGImage) {
        self.image = image
        DispatchQueue.global(qos: .userInitiated).async(group: done) { self.result = documentTableLines(image) }
    }

    func wait() -> (lines: [String]?, failed: Bool) {
        done.wait()
        return result
    }
}

/// Read the tables of this page now, for `cachedDocumentTableLines` to find. nil: nobody will ask for them.
private func readTables(of page: CGImage?) {
    guard #available(macOS 26.0, *) else { return }
    let reading = page.map { TableReading($0) }
    scheduleOcrCacheLock.lock()
    tableReading = reading
    scheduleOcrCacheLock.unlock()
}

@available(macOS 26.0, *)
private func tablesBeingRead(of page: CGImage) -> (lines: [String]?, failed: Bool)? {
    scheduleOcrCacheLock.lock()
    let reading = tableReading?.image === page ? tableReading : nil
    if reading != nil { tableReading = nil }
    scheduleOcrCacheLock.unlock()
    // Vision can refuse one of two requests on a busy Mac. Alone it gets another try.
    return reading.map { $0.wait() }.flatMap { $0.failed ? nil : $0 }
}

private func ocrImageBytes(_ image: CGImage) -> Data? {
    if let raster = raster(from: image) { return Data(raster.pixels) }
    guard let data = image.dataProvider?.data, CFDataGetLength(data) > 0 else { return nil }
    return data as Data
}

private func ocrCacheKey(_ image: CGImage) -> OcrCacheKey? {
    let width = image.width, height = image.height
    guard width > 0, height > 0, var bytes = ocrImageBytes(image) else { return nil }
    var w = UInt32(width).littleEndian
    var h = UInt32(height).littleEndian
    withUnsafeBytes(of: &w) { bytes.append(contentsOf: $0) }
    withUnsafeBytes(of: &h) { bytes.append(contentsOf: $0) }
    let digest = SHA256.hash(data: bytes).map { String(format: "%02x", $0) }.joined()
    return OcrCacheKey(digest: digest, width: width, height: height)
}

private func scheduleOcrCacheDir() -> URL {
    cachesDir.appendingPathComponent("lectern-schedule-ocr", isDirectory: true)
}

private func scheduleOcrCacheFile(_ key: OcrCacheKey) -> URL {
    scheduleOcrCacheDir().appendingPathComponent("\(key.digest)-\(key.width)x\(key.height).json")
}

private func scheduleOcrTableFile(_ key: OcrCacheKey) -> URL {
    scheduleOcrCacheDir().appendingPathComponent("\(key.digest)-\(key.width)x\(key.height)-table.json")
}

private func pageFromDisk(_ key: OcrCacheKey, image: CGImage) -> ScheduleOcrPage? {
    let url = scheduleOcrCacheFile(key)
    guard let data = try? Data(contentsOf: url),
          let record = try? JSONDecoder().decode(CachedOcrPageRecord.self, from: data),
          record.version == scheduleOcrCacheVersion, record.build == scheduleOcrCacheBuild,
          record.width == key.width, record.height == key.height,
          !record.boxes.isEmpty else { return nil }
    var page = image
    if let angle = record.angle {
        guard let upright = rotated(image, radians: CGFloat(angle)) else { return nil }
        page = upright
    }
    let boxes = record.boxes.map(\.ocrBox)
    return ScheduleOcrPage(text: record.text, boxes: boxes, image: page, angle: record.angle)
}

private func storePageOnDisk(_ key: OcrCacheKey, page: ScheduleOcrPage) {
    let record = CachedOcrPageRecord(
        version: scheduleOcrCacheVersion,
        build: scheduleOcrCacheBuild,
        text: page.text,
        boxes: page.boxes.map(CachedOcrBoxRecord.init),
        angle: page.angle,
        width: key.width,
        height: key.height
    )
    guard let data = try? JSONEncoder().encode(record) else { return }
    let dir = scheduleOcrCacheDir()
    try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
    try? data.write(to: scheduleOcrCacheFile(key), options: .atomic)
    pruneScheduleOcrCache()
}

/// Forget every timetable picture: Clear schedule and Factory reset.
func clearScheduleOcrCache() {
    scheduleOcrCacheLock.lock()
    scheduleOcrTableCache = [:]
    scheduleOcrCacheLock.unlock()
    try? FileManager.default.removeItem(at: scheduleOcrCacheDir())
}

private func pruneScheduleOcrCache() {
    let fm = FileManager.default
    guard let files = try? fm.contentsOfDirectory(at: scheduleOcrCacheDir(), includingPropertiesForKeys: [.contentModificationDateKey]),
          files.count > scheduleOcrCacheLimit else { return }
    let dated = files.map { ($0, (try? $0.resourceValues(forKeys: [.contentModificationDateKey]))?.contentModificationDate ?? .distantPast) }
    for (file, _) in dated.sorted(by: { $0.1 > $1.1 }).dropFirst(scheduleOcrCacheLimit) { try? fm.removeItem(at: file) }
}

/// Read a schedule image, straightening it first when the text is tilted.
func readScheduleImage(_ image: CGImage) -> (text: String, boxes: [OcrBox], image: CGImage) {
    let key = ocrCacheKey(image)
    if let key, let cached = pageFromDisk(key, image: image) {
        return (cached.text, cached.boxes, cached.image)
    }
    var page = image
    readTables(of: page)
    // One recognition gives both the words and how far they are tilted.
    let observed = recognizedText(page) ?? []
    var boxes = ocrBoxes(in: observed)
    var angle: Double?
    var complete = !boxes.isEmpty
    if complete, let radians = deskewRotation(observed), let upright = rotated(page, radians: radians) {
        readTables(of: upright)
        let straight = ocrBoxes(upright)
        if !straight.isEmpty {
            page = upright
            angle = Double(radians)
            boxes = straight
        } else {
            complete = false
        }
    }
    if boxes.isEmpty { readTables(of: nil) }
    let text = readingOrder(boxes)
    // An empty or half-finished reading is never kept: it would answer for this picture for good.
    if let key, complete {
        storePageOnDisk(key, page: ScheduleOcrPage(text: text, boxes: boxes, image: page, angle: angle))
    }
    return (text, boxes, page)
}

private func deskewRotation(_ observed: [VNRecognizedTextObservation]) -> CGFloat? {
    var angles: [CGFloat] = []
    for obs in observed {
        guard let cand = obs.topCandidates(1).first, cand.string.count >= 6 else { continue }
        let s = cand.string
        let i0 = s.startIndex
        let i1 = s.index(before: s.endIndex)
        guard let first = try? cand.boundingBox(for: i0..<s.index(after: i0)),
              let last = try? cand.boundingBox(for: i1..<s.endIndex) else { continue }
        let dx = last.boundingBox.midX - first.boundingBox.midX
        let dy = last.boundingBox.midY - first.boundingBox.midY
        guard abs(dx) > 0.02 else { continue }
        angles.append(atan2(dy, dx))
    }
    guard angles.count >= 8 else { return nil }
    let mid = angles.sorted()[angles.count / 2]
    guard abs(mid) > 0.3 * .pi / 180 else { return nil }
    return -mid
}

private func rotated(_ image: CGImage, radians: CGFloat) -> CGImage? {
    let w = CGFloat(image.width), h = CGFloat(image.height)
    let box = CGRect(x: 0, y: 0, width: w, height: h).applying(CGAffineTransform(rotationAngle: radians))
    let outW = Int(ceil(abs(box.width))), outH = Int(ceil(abs(box.height)))
    guard outW > 8, outH > 8,
          let ctx = CGContext(data: nil, width: outW, height: outH, bitsPerComponent: 8, bytesPerRow: 0,
                              space: CGColorSpaceCreateDeviceRGB(),
                              bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue) else { return nil }
    ctx.setFillColor(CGColor(gray: 1, alpha: 1))
    ctx.fill(CGRect(x: 0, y: 0, width: outW, height: outH))
    ctx.translateBy(x: CGFloat(outW) / 2, y: CGFloat(outH) / 2)
    ctx.rotate(by: radians)
    ctx.draw(image, in: CGRect(x: -w / 2, y: -h / 2, width: w, height: h))
    return ctx.makeImage()
}

private func weekdayHeaders(_ items: [OcrBox]) -> [(day: Int, x: CGFloat, y: CGFloat)]? {
    let sorted = items.sorted { $0.box.midY > $1.box.midY }
    var rows: [[OcrBox]] = []
    for item in sorted {
        if let i = rows.indices.last, abs(rows[i][0].box.midY - item.box.midY) < 0.02 {
            rows[i].append(item)
        } else {
            rows.append([item])
        }
    }
    guard let header = rows.first(where: { row in row.filter { weekdayToken($0.text) != nil }.count >= 3 }) else { return nil }
    let headers = header.compactMap { item -> (day: Int, x: CGFloat, y: CGFloat)? in
        weekdayToken(item.text).map { ($0, item.box.midX, item.box.midY) }
    }.sorted { $0.x < $1.x }
    return headers.count >= 3 ? headers : nil
}

private func isTimeLabel(_ s: String) -> Bool {
    let t = s.trimmingCharacters(in: .whitespaces).replacingOccurrences(of: " ", with: "")
    guard t.count <= 10, startTime(in: t) != nil else { return false }
    return t.allSatisfy { $0.isNumber || ":.-apmAPM".contains($0) }
}

private func columnBounds(_ headers: [(day: Int, x: CGFloat, y: CGFloat)]) -> [(day: Int, left: CGFloat, right: CGFloat)] {
    let gap = headers.dropFirst().enumerated().map { headers[$0.offset + 1].x - headers[$0.offset].x }.min() ?? 0.2
    return headers.indices.map { i in
        let left = i == 0 ? headers[0].x - gap / 2 : (headers[i - 1].x + headers[i].x) / 2
        let right = i + 1 == headers.count ? min(1, headers[i].x + gap / 2) : (headers[i].x + headers[i + 1].x) / 2
        return (headers[i].day, left, right)
    }
}

private func timeMarks(_ items: [OcrBox], gutter: CGFloat) -> [TimeMark] {
    var marks: [TimeMark] = []
    for item in items where item.box.midX < gutter && isTimeLabel(item.text) {
        if let t = startTime(in: item.text) {
            marks.append(TimeMark(y: item.box.midY, time: t, marked: hasMeridiem(item.text)))
        }
    }
    return afternoonMarks(marks)
}

private func nearestTime(_ marks: [TimeMark], to y: CGFloat) -> (h: Int, m: Int)? {
    marks.min(by: { abs($0.y - y) < abs($1.y - y) })?.time
}

/// Hour labels usually sit in the middle of the row, so a cell's top is mapped to the
/// hour band around the nearest label rather than to the label above the top.
private func timeForCellTop(_ marks: [TimeMark], top: CGFloat) -> (h: Int, m: Int)? {
    let ordered = marks.sorted { $0.y > $1.y }
    guard !ordered.isEmpty else { return nil }
    let gaps = zip(ordered, ordered.dropFirst()).map { $0.y - $1.y }.filter { $0 > 0.01 }
    let pitch = gaps.sorted().dropFirst(gaps.count / 2).first ?? 0.08
    for i in ordered.indices.dropLast() {
        let boundary = (ordered[i].y + ordered[i + 1].y) / 2
        if top < boundary && boundary - top < 0.008 { return ordered[i + 1].time }
    }
    for i in ordered.indices {
        let upper = i == 0 ? ordered[i].y + pitch / 2 : (ordered[i - 1].y + ordered[i].y) / 2
        let lower = i + 1 == ordered.count ? ordered[i].y - pitch / 2 : (ordered[i].y + ordered[i + 1].y) / 2
        if top <= upper && top > lower { return ordered[i].time }
    }
    return nearestTime(marks, to: top)
}

/// A two-hour block can start just below the hour line, so its top sits halfway between
/// two labels. If the block also runs past the next hour, the earlier label is the start.
private func timeForSpan(_ marks: [TimeMark], top: CGFloat, bottom: CGFloat?) -> (h: Int, m: Int)? {
    guard var chosen = timeForCellTop(marks, top: top) else { return nil }
    let ordered = marks.sorted { $0.y > $1.y }
    guard let idx = ordered.firstIndex(where: { $0.time.h == chosen.h && $0.time.m == chosen.m }),
          idx > 0, idx + 1 < ordered.count, let bottom else { return chosen }
    let label = ordered[idx]
    let previous = ordered[idx - 1]
    let next = ordered[idx + 1]
    let below = label.y < top && top - label.y < 0.0455
    if below && bottom < next.y - 0.02 && abs(previous.y - top) <= abs(label.y - top) + 0.001 {
        chosen = previous.time
    }
    return chosen
}

/// Hour a coloured block ends. A bottom that sits a hair into the next hour still belongs
/// to the hour above, so the following class can start on that hour.
private func timeForCellEnd(_ marks: [TimeMark], bottom: CGFloat) -> (h: Int, m: Int)? {
    guard var chosen = timeForCellTop(marks, top: bottom) else { return nil }
    let ordered = marks.sorted { $0.y > $1.y }
    guard let idx = ordered.firstIndex(where: { $0.time.h == chosen.h && $0.time.m == chosen.m }), idx > 0 else { return chosen }
    let boundary = (ordered[idx - 1].y + ordered[idx].y) / 2
    if bottom < boundary && boundary - bottom < 0.012 {
        chosen = ordered[idx - 1].time
    }
    return chosen
}

private func visionRect(left: Int, top: Int, right: Int, bottom: Int, width: Int, height: Int) -> CGRect {
    let x = CGFloat(left) / CGFloat(width)
    let w = CGFloat(max(1, right - left)) / CGFloat(width)
    let y = 1 - CGFloat(bottom) / CGFloat(height)
    let h = CGFloat(max(1, bottom - top)) / CGFloat(height)
    return CGRect(x: x, y: y, width: w, height: h)
}

/// Coloured blocks grown from the OCR text inside each weekday column. Row majorities
/// bridge the holes that white or black letters leave in a filled cell.
private func colorCells(_ image: CGImage, items: [OcrBox], headers: [(day: Int, x: CGFloat, y: CGFloat)], columns: [(day: Int, left: CGFloat, right: CGFloat)]) -> [CellRect] {
    guard let raster = raster(from: image) else { return [] }
    let w = raster.width, h = raster.height
    let headerY = headers.map(\.y).min() ?? 0.9
    func column(for x: CGFloat) -> (day: Int, left: CGFloat, right: CGFloat)? {
        columns.first { x >= $0.left && x < $0.right }
    }
    func seedColor(left: Int, right: Int, y: Int) -> (Int, Int, Int)? {
        var cols: [(Int, Int, Int)] = []
        var x = left
        while x < right {
            if let p = raster.rgb(x, y), colored(p) { cols.append(p) }
            x += 2
        }
        guard cols.count >= 8 else { return nil }
        let n = cols.count
        return (cols.map(\.0).reduce(0, +) / n, cols.map(\.1).reduce(0, +) / n, cols.map(\.2).reduce(0, +) / n)
    }
    func rowHits(_ y: Int, left: Int, right: Int, seed: (Int, Int, Int)) -> Bool {
        guard y >= 0, y < h, right > left else { return false }
        var hit = 0, total = 0
        var x = left
        while x < right {
            if let p = raster.rgb(x, y) {
                total += 1
                if colored(p) && similar(p, seed, tol: 42) { hit += 1 }
            }
            x += 2
        }
        return total > 0 && hit * 100 >= total * 22
    }
    var cells: [CellRect] = []
    for item in items {
        if weekdayToken(item.text) != nil && item.text.count < 14 { continue }
        if isTimeLabel(item.text) { continue }
        guard item.box.midY < headerY - 0.01, let column = column(for: item.box.midX) else { continue }
        let left = max(0, Int(column.left * CGFloat(w)))
        let right = min(w - 1, Int(column.right * CGFloat(w)))
        let startY = min(h - 1, max(0, Int((1 - item.box.midY) * CGFloat(h))))
        guard let seed = seedColor(left: left, right: right, y: startY) else { continue }
        guard rowHits(startY, left: left, right: right, seed: seed) else { continue }
        var top = startY, bottom = startY
        var gap = 0
        while top > 0 {
            if rowHits(top - 1, left: left, right: right, seed: seed) {
                top -= 1
                gap = 0
            } else if gap < 4 {
                top -= 1
                gap += 1
            } else {
                top += gap
                break
            }
        }
        gap = 0
        while bottom + 1 < h {
            if rowHits(bottom + 1, left: left, right: right, seed: seed) {
                bottom += 1
                gap = 0
            } else if gap < 4 {
                bottom += 1
                gap += 1
            } else {
                bottom -= gap
                break
            }
        }
        guard bottom - top > h / 45 else { continue }
        let box = visionRect(left: left, top: top, right: right, bottom: bottom + 1, width: w, height: h)
        if cells.contains(where: { $0.day == column.day && abs($0.box.minY - box.minY) < 0.01 && abs($0.box.height - box.height) < 0.015 }) {
            continue
        }
        cells.append(CellRect(day: column.day, box: box))
    }
    return cells
}

/// Ruled cells, for a printed grid whose blocks are not filled with colour.
private func ruledCells(_ image: CGImage, columns: [(day: Int, left: CGFloat, right: CGFloat)], gutter: CGFloat, headerY: CGFloat) -> [CellRect] {
    guard let raster = raster(from: image) else { return [] }
    let w = raster.width, h = raster.height
    let left = max(0, Int(gutter * CGFloat(w)))
    let top = max(0, Int((1 - headerY + 0.015) * CGFloat(h)))
    func dark(_ x: Int, _ y: Int) -> Bool {
        guard let p = raster.rgb(x, y) else { return false }
        let sat = max(p.0, p.1, p.2) - min(p.0, p.1, p.2)
        return sat < 28 && luminance(p) < 210
    }
    var rowHits = Array(repeating: 0, count: h)
    for y in top..<h {
        var n = 0
        for x in left..<w where dark(x, y) { n += 1 }
        rowHits[y] = n
    }
    var colHits = Array(repeating: 0, count: w)
    for x in left..<w {
        var n = 0
        for y in top..<h where dark(x, y) { n += 1 }
        colHits[x] = n
    }
    let rowNeed = max(12, (w - left) * 45 / 100)
    let colNeed = max(12, (h - top) * 45 / 100)
    func bands(_ hits: [Int], need: Int, start: Int) -> [Int] {
        var lines: [Int] = []
        var i = start
        while i < hits.count {
            if hits[i] >= need {
                var j = i
                while j + 1 < hits.count && hits[j + 1] >= need { j += 1 }
                lines.append((i + j) / 2)
                i = j + 1
            } else {
                i += 1
            }
        }
        return lines
    }
    let rows = bands(rowHits, need: rowNeed, start: top)
    var cols = bands(colHits, need: colNeed, start: left)
    if cols.count < 3 {
        cols = columns.map { Int((($0.left + $0.right) / 2) * CGFloat(w)) }
    }
    guard rows.count >= 3, cols.count >= 3 else { return [] }
    var cells: [CellRect] = []
    for r in 0..<(rows.count - 1) {
        let y0 = rows[r], y1 = rows[r + 1]
        guard y1 - y0 > h / 50 else { continue }
        for column in columns {
            let x0 = Int(column.left * CGFloat(w)), x1 = Int(column.right * CGFloat(w))
            guard x1 - x0 > w / 30 else { continue }
            cells.append(CellRect(day: column.day, box: visionRect(left: x0, top: y0, right: x1, bottom: y1, width: w, height: h)))
        }
    }
    return cells
}

private func textInside(_ cell: CellRect, items: [OcrBox]) -> String {
    let pad: CGFloat = 0.008
    let box = cell.box.insetBy(dx: -pad, dy: -pad)
    let hits = items.filter { item in
        box.contains(CGPoint(x: item.box.midX, y: item.box.midY))
            && weekdayToken(item.text) == nil
            && !isTimeLabel(item.text)
    }.sorted { a, b in
        if abs(a.box.midY - b.box.midY) > 0.012 { return a.box.midY > b.box.midY }
        return a.box.minX < b.box.minX
    }
    return hits.map(\.text).joined(separator: " ")
}

private func boxesInside(_ cell: CellRect, items: [OcrBox]) -> [CGRect] {
    let pad: CGFloat = 0.008
    let box = cell.box.insetBy(dx: -pad, dy: -pad)
    return items.filter { item in
        box.contains(CGPoint(x: item.box.midX, y: item.box.midY))
            && weekdayToken(item.text) == nil
            && !isTimeLabel(item.text)
    }.map(\.box)
}

private func cellLines(_ cells: [CellRect], items: [OcrBox], marks: [TimeMark], page: PagePixels, headers: [(day: Int, x: CGFloat)], gap: CGFloat) -> [String]? {
    var placed: [(day: Int, top: CGFloat, bottom: CGFloat, time: (h: Int, m: Int), blob: String, own: Bool)] = []
    for cell in cells {
        let blob = textInside(cell, items: items)
        guard !blob.isEmpty else { continue }
        let span = blockSpan(page, around: boxesInside(cell, items: items), column: cell.day, headers: headers, gap: gap)
        let top = span?.top ?? cell.box.maxY
        let bottom = span?.bottom ?? cell.box.minY
        let own = timeRange(in: blob).map { t -> (h: Int, m: Int) in
            var time = t
            if let near = timeForSpan(marks, top: top, bottom: bottom), near.h == time.h + 12 { time.h = near.h }
            return time
        }
        guard let time = own ?? timeForSpan(marks, top: top, bottom: bottom) else { continue }
        placed.append((cell.day, top, bottom, time, blob, own != nil))
    }
    placed.sort { a, b in
        if a.day != b.day { return a.day < b.day }
        return a.top > b.top
    }
    var lines: [String] = []
    let gaps = zip(marks.sorted { $0.y > $1.y }, marks.sorted { $0.y > $1.y }.dropFirst()).map { $0.y - $1.y }.filter { $0 > 0.01 }
    let pitch = gaps.sorted().dropFirst(gaps.count / 2).first ?? 0.08
    var previous: (day: Int, bottom: CGFloat, endHour: Int)?
    for item in placed {
        var time = item.time
        if !item.own, item.top - item.bottom > pitch * 1.45, let previous, previous.day == item.day,
           previous.bottom <= item.top + 0.03, previous.endHour <= time.h, time.h - previous.endHour <= 1 {
            time = (previous.endHour, time.m)
        }
        if let end = timeForCellEnd(marks, bottom: item.bottom) {
            previous = (item.day, item.bottom, end.h)
        }
        lines.append("\(weekdayName(item.day)) \(String(format: "%02d:%02d", time.h, time.m)) \(item.blob)")
    }
    return lines.isEmpty ? nil : lines
}

private func visualCellLines(_ items: [OcrBox], image: CGImage, page: PagePixels) -> [String]? {
    guard let headers = weekdayHeaders(items) else { return nil }
    let columns = columnBounds(headers)
    let gap = headers.dropFirst().enumerated().map { headers[$0.offset + 1].x - headers[$0.offset].x }.min() ?? 0.2
    let gutter = headers[0].x - gap / 2
    let marks = timeMarks(items, gutter: gutter)
    guard marks.count >= 2 else { return nil }
    let flat = headers.map { (day: $0.day, x: $0.x) }
    let colored = colorCells(image, items: items, headers: headers, columns: columns)
    if let lines = cellLines(colored, items: items, marks: marks, page: page, headers: flat, gap: gap), lines.count >= 2 { return lines }
    let headerY = headers.map(\.y).max() ?? 0.95
    let ruled = ruledCells(image, columns: columns, gutter: gutter, headerY: headerY)
    return cellLines(ruled, items: items, marks: marks, page: page, headers: flat, gap: gap)
}

private func looksLikeCourse(_ text: String) -> Bool {
    guard let re = try? NSRegularExpression(pattern: #"\b([A-Z]{3,5})\s?\d{2,4}[A-Z]?\d?\b"#) else { return false }
    let ns = text as NSString
    for m in re.matches(in: text, range: NSRange(location: 0, length: ns.length)) {
        let letters = ns.substring(with: m.range(at: 1))
        if ["LEC", "TUT", "PRA", "LAB", "SEM"].contains(letters) { continue }
        return true
    }
    return false
}

private func lineScore(_ lines: [String], isCourse: (String) -> Bool) -> Int {
    var score = 0
    var courses = 0
    for line in lines {
        if let t = startTime(in: line), (7...21).contains(t.h) { score += 3 } else { score -= 6 }
        if isCourse(line) {
            courses += 1
            score += 10
        }
        if line.range(of: #"(?i)\b(?:lec|tut|pra|lab|lecture|tutorial)\b"#, options: .regularExpression) != nil { score += 1 }
    }
    if courses * 2 < lines.count { score -= 20 }
    return score
}

@available(macOS 26.0, *)
private func cachedDocumentTableLines(_ image: CGImage) -> [String]? {
    guard let key = ocrCacheKey(image) else { return (tablesBeingRead(of: image) ?? documentTableLines(image)).lines }
    scheduleOcrCacheLock.lock()
    if let hit = scheduleOcrTableCache[key] {
        scheduleOcrCacheLock.unlock()
        return hit.lines
    }
    scheduleOcrCacheLock.unlock()
    let url = scheduleOcrTableFile(key)
    if let data = try? Data(contentsOf: url),
       let record = try? JSONDecoder().decode(CachedTableRecord.self, from: data),
       record.version == scheduleOcrCacheVersion, record.build == scheduleOcrCacheBuild,
       record.width == key.width, record.height == key.height {
        scheduleOcrCacheLock.lock()
        scheduleOcrTableCache[key] = CachedTableHit(lines: record.lines)
        scheduleOcrCacheLock.unlock()
        return record.lines
    }
    let (lines, failed) = tablesBeingRead(of: image) ?? documentTableLines(image)
    if failed { return nil }
    let record = CachedTableRecord(version: scheduleOcrCacheVersion, build: scheduleOcrCacheBuild, lines: lines, width: key.width, height: key.height)
    if let data = try? JSONEncoder().encode(record) {
        try? FileManager.default.createDirectory(at: scheduleOcrCacheDir(), withIntermediateDirectories: true)
        try? data.write(to: url, options: .atomic)
    }
    scheduleOcrCacheLock.lock()
    scheduleOcrTableCache[key] = CachedTableHit(lines: lines)
    scheduleOcrCacheLock.unlock()
    return lines
}

@available(macOS 26.0, *)
private func documentTableLines(_ image: CGImage) -> (lines: [String]?, failed: Bool) {
    guard let data = NSBitmapImageRep(cgImage: image).representation(using: .png, properties: [:]) else { return (nil, true) }
    let box = DocumentBox()
    let sem = DispatchSemaphore(value: 0)
    Task {
        defer { sem.signal() }
        do {
            let docs = try await RecognizeDocumentsRequest().perform(on: data)
            box.tables = docs.first?.document.tables ?? []
        } catch {
            box.failed = true
        }
    }
    sem.wait()
    if box.failed { return (nil, true) }
    guard let table = box.tables.max(by: { $0.rows.count < $1.rows.count }), table.rows.count >= 3 else { return (nil, false) }
    var dayForCol: [Int: Int] = [:]
    var headerRow = 0
    for (ri, row) in table.rows.enumerated() {
        var found: [Int: Int] = [:]
        for (ci, cell) in row.enumerated() {
            if let day = weekdayToken(cell.content.text.transcript.trimmingCharacters(in: .whitespacesAndNewlines)) {
                found[ci] = day
            }
        }
        if found.count >= 3 {
            dayForCol = found
            headerRow = ri
            break
        }
    }
    guard dayForCol.count >= 3 else { return (nil, false) }
    var seenLate = false
    var lines: [String] = []
    for (ri, row) in table.rows.enumerated() where ri > headerRow {
        var rowTime: (h: Int, m: Int)?
        var rowMarked = false
        for cell in row {
            let text = cell.content.text.transcript.replacingOccurrences(of: "\n", with: " ")
            if isTimeLabel(text), let t = startTime(in: text) {
                rowTime = t
                rowMarked = hasMeridiem(text)
                break
            }
        }
        if var t = rowTime {
            if t.h >= 11 { seenLate = true }
            if seenLate && !rowMarked && (1...7).contains(t.h) { t.h += 12 }
            rowTime = t
        }
        for (ci, cell) in row.enumerated() {
            guard let day = dayForCol[ci] else { continue }
            let blob = cell.content.text.transcript.replacingOccurrences(of: "\n", with: " ")
                .trimmingCharacters(in: .whitespacesAndNewlines)
            guard !blob.isEmpty, !isTimeLabel(blob) else { continue }
            var time = timeRange(in: blob) ?? rowTime
            if var t = time, !hasMeridiem(blob), (1...7).contains(t.h) {
                if let rowTime, rowTime.h >= 13 { t.h += 12 }
                else if seenLate { t.h += 12 }
                time = t
            }
            guard let time else { continue }
            lines.append("\(weekdayName(day)) \(String(format: "%02d:%02d", time.h, time.m)) \(blob)")
        }
    }
    return (lines.isEmpty ? nil : lines, false)
}

@available(macOS 26.0, *)
private final class DocumentBox: @unchecked Sendable {
    var tables: [DocumentObservation.Container.Table] = []
    var failed = false
}

/// The weekly lines of a photographed timetable. Visual cells win when they can be found;
/// otherwise a document table, then the older reading that clusters OCR boxes by column.
func timetableLines(_ items: [OcrBox], image: CGImage?) -> [String]? {
    var candidates: [[String]] = []
    let page = image.map(PagePixels.init)
    if let image, let page, let lines = visualCellLines(items, image: image, page: page) {
        candidates.append(lines)
    }
    if #available(macOS 26.0, *), let image, let lines = cachedDocumentTableLines(image) {
        candidates.append(lines)
    }
    if let lines = gridLines(items, page: page) {
        candidates.append(lines)
    }
    // "18.06" and "MATH 1A" count as courses where no line has a usual code.
    let isCourse = candidates.joined().contains(where: looksLikeCourse) ? looksLikeCourse : hasOtherCode
    return candidates.map { (lines: $0, score: lineScore($0, isCourse: isCourse)) }.max { $0.score < $1.score }?.lines
}
