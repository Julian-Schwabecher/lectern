// Screenshot timetables: straighten the page, recover each visual cell, then read the
// text inside it. Apple Vision still does the OCR. On macOS 26 a document-table reader
// is a second opinion when the cells themselves cannot be found.
import AppKit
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

/// Read a schedule image, straightening it first when the text is tilted.
func readScheduleImage(_ image: CGImage) -> (text: String, boxes: [OcrBox], image: CGImage) {
    var page = image
    var boxes = ocrBoxes(page)
    if let upright = deskewed(page, boxes: boxes) {
        page = upright
        boxes = ocrBoxes(page)
    }
    return (readingOrder(boxes), boxes, page)
}

private func deskewed(_ image: CGImage, boxes: [OcrBox]) -> CGImage? {
    let request = VNRecognizeTextRequest()
    request.recognitionLevel = .accurate
    request.usesLanguageCorrection = false
    request.recognitionLanguages = ["en-US"]
    try? VNImageRequestHandler(cgImage: image, options: [:]).perform([request])
    var angles: [CGFloat] = []
    for obs in request.results ?? [] {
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
    return rotated(image, radians: -mid)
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

private func cellLines(_ cells: [CellRect], items: [OcrBox], marks: [TimeMark], image: CGImage?, headers: [(day: Int, x: CGFloat)], gap: CGFloat) -> [String]? {
    var placed: [(day: Int, top: CGFloat, bottom: CGFloat, time: (h: Int, m: Int), blob: String, own: Bool)] = []
    for cell in cells {
        let blob = textInside(cell, items: items)
        guard !blob.isEmpty else { continue }
        let span = image.flatMap { blockSpan($0, around: boxesInside(cell, items: items), column: cell.day, headers: headers, gap: gap) }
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
        if let end = timeForCellTop(marks, top: item.bottom) {
            previous = (item.day, item.bottom, end.h)
        }
        lines.append("\(weekdayName(item.day)) \(String(format: "%02d:%02d", time.h, time.m)) \(item.blob)")
    }
    return lines.isEmpty ? nil : lines
}

private func visualCellLines(_ items: [OcrBox], image: CGImage) -> [String]? {
    guard let headers = weekdayHeaders(items) else { return nil }
    let columns = columnBounds(headers)
    let gap = headers.dropFirst().enumerated().map { headers[$0.offset + 1].x - headers[$0.offset].x }.min() ?? 0.2
    let gutter = headers[0].x - gap / 2
    let marks = timeMarks(items, gutter: gutter)
    guard marks.count >= 2 else { return nil }
    let flat = headers.map { (day: $0.day, x: $0.x) }
    let colored = colorCells(image, items: items, headers: headers, columns: columns)
    if let lines = cellLines(colored, items: items, marks: marks, image: image, headers: flat, gap: gap), lines.count >= 2 { return lines }
    let headerY = headers.map(\.y).max() ?? 0.95
    let ruled = ruledCells(image, columns: columns, gutter: gutter, headerY: headerY)
    return cellLines(ruled, items: items, marks: marks, image: image, headers: flat, gap: gap)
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

private func lineScore(_ lines: [String]) -> Int {
    var score = 0
    var courses = 0
    for line in lines {
        if let t = startTime(in: line), (7...21).contains(t.h) { score += 3 } else { score -= 6 }
        if looksLikeCourse(line) {
            courses += 1
            score += 10
        }
        if line.range(of: #"(?i)\b(?:lec|tut|pra|lab|lecture|tutorial)\b"#, options: .regularExpression) != nil { score += 1 }
    }
    if courses * 2 < lines.count { score -= 20 }
    return score
}

@available(macOS 26.0, *)
private func documentTableLines(_ image: CGImage) -> [String]? {
    guard let data = NSBitmapImageRep(cgImage: image).representation(using: .png, properties: [:]) else { return nil }
    let box = DocumentBox()
    let sem = DispatchSemaphore(value: 0)
    Task {
        defer { sem.signal() }
        do {
            let docs = try await RecognizeDocumentsRequest().perform(on: data)
            box.tables = docs.first?.document.tables ?? []
        } catch {
            box.tables = []
        }
    }
    sem.wait()
    guard let table = box.tables.max(by: { $0.rows.count < $1.rows.count }), table.rows.count >= 3 else { return nil }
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
    guard dayForCol.count >= 3 else { return nil }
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
    return lines.isEmpty ? nil : lines
}

@available(macOS 26.0, *)
private final class DocumentBox: @unchecked Sendable {
    var tables: [DocumentObservation.Container.Table] = []
}

/// The weekly lines of a photographed timetable. Visual cells win when they can be found;
/// otherwise a document table, then the older reading that clusters OCR boxes by column.
func timetableLines(_ items: [OcrBox], image: CGImage?) -> [String]? {
    var candidates: [(lines: [String], score: Int)] = []
    if let image, let lines = visualCellLines(items, image: image) {
        candidates.append((lines, lineScore(lines)))
    }
    if #available(macOS 26.0, *), let image, let lines = documentTableLines(image) {
        candidates.append((lines, lineScore(lines)))
    }
    if let lines = gridLines(items, image: image) {
        candidates.append((lines, lineScore(lines)))
    }
    return candidates.max(by: { $0.score < $1.score })?.lines
}
