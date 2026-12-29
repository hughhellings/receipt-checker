// Receipt Checker engine: bank statements, receipt reading and matching.
// Everything runs on this Mac. Nothing is sent anywhere.

import Foundation
import Vision
import ImageIO
import UniformTypeIdentifiers
import PDFKit
import AppKit

// MARK: - Storage

struct Tx: Codable { var date: String; var desc: String; var amount: Double; var spend: Bool }

struct Statement: Codable {
    var id: String; var bank: String; var file: String; var added: String; var transactions: [Tx]
    var original: String?   // the statement file she dropped in, kept in Statements/
}

struct Receipt: Codable {
    var id: String; var file: String; var photo: String; var added: String
    var merchant: String; var date: String?; var total: Double?
    var confident: Bool = false; var text: String = ""; var error: String?
    var binned: Bool? ; var cash: Bool?; var link: String?; var note: String?
}

struct DB: Codable {
    var statements: [Statement] = []; var receipts: [Receipt] = []
    var ticks: [String]? = nil   // charges she has ticked off herself
}

/// Everything lives in one visible folder (~/Receipt Checker):
///   Receipt Checker Records.md   a readable record, rewritten after every change
///   Receipt photos/              the photos, by month, with readable names
///   Statements/                  the statement files she dropped in
///   Backups/                     a copy of the data for each day the app was used
///   App data/                    what the app itself reads (leave alone)
final class Store {
    let dir: URL, appData: URL, photos: URL, dbURL: URL, statementsDir: URL, backups: URL, deleted: URL
    private let lock = NSLock()
    private let exportQueue = DispatchQueue(label: "export")
    private var exportPending = false
    private var savedUnreadable = false

    init(dir: URL) {
        self.dir = dir
        appData = dir.appendingPathComponent("App data")
        photos = appData.appendingPathComponent("receipts")
        deleted = appData.appendingPathComponent("deleted")
        dbURL = appData.appendingPathComponent("db.json")
        statementsDir = dir.appendingPathComponent("Statements")
        backups = dir.appendingPathComponent("Backups")
        for d in [photos, deleted, statementsDir, backups] { try? FileManager.default.createDirectory(at: d, withIntermediateDirectories: true) }
        dailyBackup()
        scheduleExport()
    }

    func read() -> DB {
        guard let data = try? Data(contentsOf: dbURL) else { return DB() }
        if let db = try? JSONDecoder().decode(DB.self, from: data) { return db }
        // Never start again from nothing over a file we can't read: keep it aside first.
        if !savedUnreadable {
            savedUnreadable = true
            let keep = backups.appendingPathComponent("unreadable-\(nowStamp().replacingOccurrences(of: ":", with: "-")).json")
            try? FileManager.default.copyItem(at: dbURL, to: keep)
        }
        if let newest = backupFiles().last, let d = try? Data(contentsOf: newest), let db = try? JSONDecoder().decode(DB.self, from: d) {
            return db   // fall back to the most recent good daily backup
        }
        return DB()
    }

    /// Read-modify-write under a lock so two uploads at once can't clobber each other.
    @discardableResult
    func change<T>(_ body: (inout DB) -> T) -> T {
        lock.lock()
        var db = read()
        let result = body(&db)
        let enc = JSONEncoder(); enc.outputFormatting = [.prettyPrinted, .sortedKeys]
        if let data = try? enc.encode(db) { try? data.write(to: dbURL, options: .atomic) }
        lock.unlock()
        dailyBackup()
        scheduleExport()
        return result
    }

    func snapshot() -> DB { lock.lock(); defer { lock.unlock() }; return read() }

    private func backupFiles() -> [URL] {
        ((try? FileManager.default.contentsOfDirectory(at: backups, includingPropertiesForKeys: nil)) ?? [])
            .filter { $0.lastPathComponent.hasPrefix("Receipt Checker data ") }.sorted { $0.lastPathComponent < $1.lastPathComponent }
    }

    /// One copy of the data per day (the last 90 days are kept).
    func dailyBackup() {
        // Only back up data that reads properly, so a damaged file never replaces a good backup.
        guard let data = try? Data(contentsOf: dbURL), (try? JSONDecoder().decode(DB.self, from: data)) != nil else { return }
        let today = backups.appendingPathComponent("Receipt Checker data \(Day.today()).json")
        try? FileManager.default.removeItem(at: today)
        try? FileManager.default.copyItem(at: dbURL, to: today)
        for old in backupFiles().dropLast(90) { try? FileManager.default.removeItem(at: old) }
    }

    /// Rewrite the readable record and photo folder shortly after changes settle.
    func scheduleExport() {
        exportQueue.async {
            if self.exportPending { return }
            self.exportPending = true
            self.exportQueue.asyncAfter(deadline: .now() + 1.0) {
                self.exportPending = false
                writeRecords(self)
            }
        }
    }

    /// Moves a file into App data/deleted rather than erasing it.
    func keepDeleted(_ url: URL) {
        guard FileManager.default.fileExists(atPath: url.path) else { return }
        var dest = deleted.appendingPathComponent(url.lastPathComponent)
        if FileManager.default.fileExists(atPath: dest.path) {
            dest = deleted.appendingPathComponent("\(newID())-\(url.lastPathComponent)")
        }
        try? FileManager.default.moveItem(at: url, to: dest)
    }
}

/// Moves data from where version 1.2 and earlier kept it (hidden in Library) into the visible folder.
func migrateOldData(from old: URL, to store: Store) {
    let fm = FileManager.default
    let oldDB = old.appendingPathComponent("db.json")
    guard fm.fileExists(atPath: oldDB.path), !fm.fileExists(atPath: store.dbURL.path) else { return }
    do {
        try fm.copyItem(at: oldDB, to: store.dbURL)
        let oldPhotos = old.appendingPathComponent("receipts")
        for f in (try? fm.contentsOfDirectory(atPath: oldPhotos.path)) ?? [] {
            let dest = store.photos.appendingPathComponent(f)
            if !fm.fileExists(atPath: dest.path) { try fm.copyItem(at: oldPhotos.appendingPathComponent(f), to: dest) }
        }
        // Only remove the old copy once everything is safely across.
        try? fm.moveItem(at: old, to: store.backups.appendingPathComponent("Before moving (\(Day.today()))"))
        store.dailyBackup()
        store.scheduleExport()
    } catch {
        NSLog("Receipt Checker: couldn't move old data: \(error)")
    }
}

// MARK: - Small helpers

func newID() -> String { String(UUID().uuidString.replacingOccurrences(of: "-", with: "").lowercased().prefix(12)) }

func nowStamp() -> String {
    let f = DateFormatter(); f.locale = Locale(identifier: "en_GB_POSIX"); f.dateFormat = "yyyy-MM-dd'T'HH:mm:ss"
    return f.string(from: Date())
}

func rx(_ pattern: String, _ opts: NSRegularExpression.Options = []) -> NSRegularExpression {
    try! NSRegularExpression(pattern: pattern, options: opts)
}

extension String {
    func groups(_ re: NSRegularExpression) -> [[String]] {
        let ns = self as NSString
        return re.matches(in: self, range: NSRange(location: 0, length: ns.length)).map { m in
            (0..<m.numberOfRanges).map { i in
                let r = m.range(at: i); return r.location == NSNotFound ? "" : ns.substring(with: r)
            }
        }
    }
    func has(_ re: NSRegularExpression) -> Bool {
        re.firstMatch(in: self, range: NSRange(location: 0, length: (self as NSString).length)) != nil
    }
    var trimmed: String { trimmingCharacters(in: .whitespacesAndNewlines) }
    var lettersOnly: String { String(unicodeScalars.filter { CharacterSet.letters.contains($0) }) }
    func collapseSpaces() -> String { replacingOccurrences(of: "\\s+", with: " ", options: .regularExpression) }
}

// MARK: - Dates and money

struct Day {
    static let utc = TimeZone(identifier: "UTC")!
    static var cal: Calendar { var c = Calendar(identifier: .gregorian); c.timeZone = utc; return c }

    static func make(_ y: Int, _ m: Int, _ d: Int) -> String? {
        var y = y
        if y < 100 { y += 2000 }
        guard (1...12).contains(m), (1...31).contains(d), y >= 1990, y <= 2100 else { return nil }
        let comps = DateComponents(year: y, month: m, day: d)
        guard let date = cal.date(from: comps), cal.component(.day, from: date) == d else { return nil }
        return String(format: "%04d-%02d-%02d", y, m, d)
    }
    static func date(_ iso: String) -> Date? {
        let p = iso.split(separator: "-").compactMap { Int($0) }
        guard p.count == 3 else { return nil }
        return cal.date(from: DateComponents(year: p[0], month: p[1], day: p[2]))
    }
    /// Days from a to b (positive if b is later).
    static func diff(_ a: String, _ b: String) -> Int {
        guard let x = date(a), let y = date(b) else { return 9999 }
        return cal.dateComponents([.day], from: x, to: y).day ?? 9999
    }
    static func today() -> String {
        let c = Calendar.current.dateComponents([.year, .month, .day], from: Date())
        return String(format: "%04d-%02d-%02d", c.year!, c.month!, c.day!)
    }
}

let MONTHS: [String: Int] = ["jan": 1, "feb": 2, "mar": 3, "apr": 4, "may": 5, "jun": 6, "jul": 7, "aug": 8, "sep": 9, "oct": 10, "nov": 11, "dec": 12]
let RE_DMY = rx("(?<!\\d)(\\d{1,2})[/\\-.](\\d{1,2})[/\\-.](\\d{4}|\\d{2})(?!\\d)")
let RE_YMD = rx("(?<!\\d)(\\d{4})[/\\-.](\\d{1,2})[/\\-.](\\d{1,2})(?!\\d)")
let RE_DMONY = rx("(?<!\\d)(\\d{1,2})(?:st|nd|rd|th)?[\\s\\-]?(jan|feb|mar|apr|may|jun|jul|aug|sep|oct|nov|dec)[a-z]*\\.?[\\s\\-,]*(\\d{4}|\\d{2})(?!\\d)", .caseInsensitive)

/// All plausible dates in some text, in the order they appear. UK order (day first).
func datesIn(_ text: String) -> [(Int, String)] {
    let ns = text as NSString
    var found: [(Int, String)] = []
    for (idx, re) in [RE_DMY, RE_YMD, RE_DMONY].enumerated() {
        for m in re.matches(in: text, range: NSRange(location: 0, length: ns.length)) {
            let g = (1..<m.numberOfRanges).map { ns.substring(with: m.range(at: $0)) }
            var iso: String?
            if idx == 0 { iso = Day.make(Int(g[2]) ?? 0, Int(g[1]) ?? 0, Int(g[0]) ?? 0) }
            if idx == 1 { iso = Day.make(Int(g[0]) ?? 0, Int(g[1]) ?? 0, Int(g[2]) ?? 0) }
            if idx == 2, let mo = MONTHS[String(g[1].lowercased().prefix(3))] { iso = Day.make(Int(g[2]) ?? 0, mo, Int(g[0]) ?? 0) }
            if let iso = iso { found.append((m.range.location, iso)) }
        }
    }
    return found.sorted { $0.0 < $1.0 }
}

func parseDate(_ s: String?) -> String? {
    guard let s = s?.trimmed, !s.isEmpty else { return nil }
    return datesIn(s).first?.1
}

func parseMoney(_ s: String?) -> Double? {
    guard var t = s else { return nil }
    for junk in ["\u{00a3}", "GBP", ",", " ", "\u{00a0}"] { t = t.replacingOccurrences(of: junk, with: "") }
    t = t.trimmed
    if t.isEmpty { return nil }
    var neg = false
    if t.hasPrefix("(") && t.hasSuffix(")") { neg = true; t = String(t.dropFirst().dropLast()) }
    if t.uppercased().hasSuffix("CR") { neg = true; t = String(t.dropLast(2)) }
    if t.uppercased().hasSuffix("DR") { t = String(t.dropLast(2)) }
    guard let v = Double(t) else { return nil }
    return neg ? -v : v
}

func round2(_ v: Double) -> Double { (v * 100).rounded() / 100 }

// MARK: - Bank statements

func decodeText(_ data: Data) -> String {
    if let s = String(data: data, encoding: .utf8) { return s.hasPrefix("\u{feff}") ? String(s.dropFirst()) : s }
    return String(data: data, encoding: .windowsCP1252) ?? String(decoding: data, as: UTF8.self)
}

func parseCSV(_ text: String) -> [[String]] {
    var rows: [[String]] = [], row: [String] = [], field = "", quoted = false
    var it = Array(text.unicodeScalars), i = 0
    func endField() { row.append(field); field = "" }
    func endRow() { endField(); rows.append(row); row = [] }
    while i < it.count {
        let c = it[i]
        if quoted {
            if c == "\"" { if i + 1 < it.count && it[i + 1] == "\"" { field.unicodeScalars.append("\""); i += 1 } else { quoted = false } }
            else { field.unicodeScalars.append(c) }
        } else {
            switch c {
            case "\"": quoted = true
            case ",": endField()
            case "\r": if i + 1 < it.count && it[i + 1] == "\n" { i += 1 }; endRow()
            case "\n": endRow()
            default: field.unicodeScalars.append(c)
            }
        }
        i += 1
    }
    if !field.isEmpty || !row.isEmpty { endRow() }
    it.removeAll()
    return rows
}

struct ImportError: Error { let message: String }

let BANKS: [(String, [String])] = [
    ("Amex", ["american express", "amex", "americanexpress"]), ("First Direct", ["first direct", "firstdirect", "first_direct"]),
    ("Nationwide", ["nationwide"]), ("Santander", ["santander"]), ("MBNA", ["mbna"]), ("Barclaycard", ["barclaycard"]),
    ("Barclays", ["barclays"]), ("HSBC", ["hsbc"]), ("Lloyds", ["lloyds bank", "lloydsbank"]), ("Halifax", ["halifax"]),
    ("NatWest", ["natwest"]), ("Monzo", ["monzo"]), ("Starling", ["starling"]), ("Capital One", ["capital one", "capitalone"]),
    ("Tesco Bank", ["tesco bank"]), ("John Lewis Card", ["john lewis finance", "partnership card"]), ("Virgin Money", ["virgin money"]),
    ("Co-op Bank", ["co-operative bank"]), ("TSB", ["tsb bank"]), ("M&S Bank", ["m&s bank"]),
]

/// The bank named most often in the file (statements mention other banks in passing, e.g. "Visa").
func guessBank(_ filename: String, _ text: String) -> String? {
    let low = (filename + " " + String(text.prefix(20000))).lowercased()
    let best = BANKS.map { b in (b.0, b.1.reduce(0) { $0 + low.components(separatedBy: $1).count - 1 }) }.max { $0.1 < $1.1 }
    if let b = best, b.1 > 0 { return b.0 }
    if low.contains("account name:") || low.contains("paid out") { return "Nationwide" }
    return nil
}

func findCol(_ header: [String], _ needles: [String], exclude: [String] = []) -> Int? {
    for (i, h) in header.enumerated() {
        let hl = h.trimmed.lowercased()
        if needles.contains(where: { hl.contains($0) }) && !exclude.contains(where: { hl.contains($0) }) { return i }
    }
    return nil
}

func parseStatement(filename: String, data: Data) throws -> (String, [Tx]) {
    let text = decodeText(data)
    let rows = parseCSV(text).map { $0.map { $0.trimmed } }.filter { $0.contains { !$0.isEmpty } }
    if rows.isEmpty { throw ImportError(message: "That file looks empty.") }

    var headerIdx: Int?
    for (i, r) in rows.prefix(30).enumerated() {
        let lows = r.map { $0.lowercased() }
        if r.count >= 3 && lows.contains(where: { $0.hasPrefix("date") || $0 == "transaction date" }) { headerIdx = i; break }
    }

    var body: [[String]]
    var cDate: Int?, cDesc: Int?, cAmount: Int?, cOut: Int?, cIn: Int?
    if let h = headerIdx {
        let header = rows[h]
        body = Array(rows[(h + 1)...])
        cDate = findCol(header, ["date"], exclude: ["process"])
        cDesc = findCol(header, ["description", "transactions", "details", "narrative", "merchant", "payee", "memo"]) ?? findCol(header, ["type"])
        cAmount = findCol(header, ["amount", "value"], exclude: ["balance"])
        cOut = findCol(header, ["paid out", "money out", "debit", "withdraw", "spent"])
        cIn = findCol(header, ["paid in", "money in", "credit", "deposit"])
    } else {
        // No header row: work the columns out from what's in them.
        body = rows
        let sample = Array(body.prefix(20))
        let ncols = sample.map { $0.count }.max() ?? 0
        for c in 0..<ncols {
            let vals = sample.compactMap { c < $0.count ? $0[c] : nil }
            let need = Double(vals.count) * 0.7
            if cDate == nil && Double(vals.filter { parseDate($0) != nil }.count) >= need { cDate = c }
            else if cAmount == nil && Double(vals.filter { parseMoney($0) != nil }.count) >= need { cAmount = c }
            else if cDesc == nil { cDesc = c }
        }
    }

    guard let dateCol = cDate, cAmount != nil || cOut != nil else {
        throw ImportError(message: "I couldn't find the date and amount columns. Please download the statement as a CSV file.")
    }

    // Credit cards (Amex) show spending as positive, current accounts as negative.
    let single = cAmount != nil && cOut == nil
    var positiveIsSpend = true
    if single, let a = cAmount {
        let vals = body.compactMap { a < $0.count ? parseMoney($0[a]) : nil }.filter { $0 != 0 }
        positiveIsSpend = vals.filter { $0 > 0 }.count >= vals.filter { $0 < 0 }.count
    }

    var txs: [Tx] = []
    for r in body {
        func cell(_ i: Int?) -> String { guard let i = i, i < r.count else { return "" }; return r[i] }
        guard let d = parseDate(cell(dateCol)) else { continue }
        let desc = cell(cDesc).collapseSpaces()
        if single {
            guard let v = parseMoney(cell(cAmount)), v != 0 else { continue }
            txs.append(Tx(date: d, desc: desc, amount: round2(abs(v)), spend: (v > 0) == positiveIsSpend))
        } else {
            if let v = parseMoney(cell(cOut)), v != 0 { txs.append(Tx(date: d, desc: desc, amount: round2(abs(v)), spend: true)) }
            else if let v = parseMoney(cell(cIn)), v != 0 { txs.append(Tx(date: d, desc: desc, amount: round2(abs(v)), spend: false)) }
        }
    }
    if txs.isEmpty { throw ImportError(message: "I couldn't find any transactions in that file.") }
    let bank = guessBank(filename, text) ?? ((single && positiveIsSpend) ? "Credit card" : "Bank account")
    return (bank, txs)
}

// MARK: - PDF statements

/// One line of a statement page, left to right.
func pdfRows(_ doc: PDFDocument) -> [[String]] {
    var pages: [[String]] = []
    for i in 0..<doc.pageCount {
        guard let page = doc.page(at: i) else { continue }
        var items: [(String, CGRect)] = []
        if let sel = page.selection(for: page.bounds(for: .mediaBox)) {
            for l in sel.selectionsByLine() {
                let s = (l.string ?? "").trimmed
                if !s.isEmpty { items.append((s, l.bounds(for: page))) }
            }
        }
        if items.isEmpty {
            // A scanned page with no text in it: read it the same way as a receipt photo.
            let box = page.bounds(for: .mediaBox)
            let img = page.thumbnail(of: NSSize(width: box.width * 2.5, height: box.height * 2.5), for: .mediaBox)
            if let cg = img.cgImage(forProposedRect: nil, context: nil, hints: nil), let lines = try? recogniseImage(cg, .up) {
                pages.append(lines.map { $0.text }); continue
            }
        }
        items.sort { $0.1.midY > $1.1.midY }
        var rows: [(y: CGFloat, items: [(String, CGRect)])] = []
        for it in items {
            if let last = rows.last, abs(last.y - it.1.midY) < 3 { rows[rows.count - 1].items.append(it) }
            else { rows.append((it.1.midY, [it])) }
        }
        pages.append(rows.map { $0.items.sorted { $0.1.minX < $1.1.minX }.map { $0.0 }.joined(separator: " ").collapseSpaces() })
    }
    return pages
}

let MONTH_NAMES = "jan(?:uary)?|feb(?:ruary)?|mar(?:ch)?|apr(?:il)?|may|june?|july?|aug(?:ust)?|sep(?:t(?:ember)?)?|oct(?:ober)?|nov(?:ember)?|dec(?:ember)?"
// A date at the start of a row: "24 October", "29th Oct", "Oct 24", "24/10/2026", "24 Oct 2026". Card-ending digits may come first.
let ROW_DMON = rx("^(\\d{1,2})(?:st|nd|rd|th)?[\\s\\-]+(\(MONTH_NAMES))\\.?(?![a-z])(?:[\\s\\-]+(20\\d{2})(?!\\d))?\\s*", .caseInsensitive)
let ROW_MOND = rx("^(\(MONTH_NAMES))\\.?\\s+(\\d{1,2})(?:st|nd|rd|th)?(?!\\d)(?:,?\\s+(20\\d{2})(?!\\d))?\\s*", .caseInsensitive)
let ROW_NUM = rx("^(\\d{1,2})[/\\-.](\\d{1,2})[/\\-.](20\\d{2}|\\d{2})(?!\\d)\\s*")
let ROW_CARD = rx("^\\d{4}\\s+(?=\\d{1,2}(?:st|nd|rd|th)?[\\s/\\-.])")
let ROW_AMOUNT = rx("(?:(CR|DR)\\s*)?(-)?£?\\s?(\\d{1,3}(?:,\\d{3})*\\.\\d{2})\\s*(CR|DR|\\+|-)?$", .caseInsensitive)

/// Reads a date off the front of a row. Returns (month, day, year or nil, the rest of the row).
func leadingDate(_ s: String) -> (Int, Int, Int?, String)? {
    let ns = s as NSString
    func take(_ re: NSRegularExpression) -> [String]? {
        guard let m = re.firstMatch(in: s, range: NSRange(location: 0, length: ns.length)) else { return nil }
        var g = (0..<m.numberOfRanges).map { m.range(at: $0).location == NSNotFound ? "" : ns.substring(with: m.range(at: $0)) }
        g.append(ns.substring(from: m.range.location + m.range.length))
        return g
    }
    func month(_ name: String) -> Int? { MONTHS[String(name.lowercased().prefix(3))] }
    if let g = take(ROW_DMON), let mo = month(g[2]), let d = Int(g[1]) { return (mo, d, Int(g[3]), g[4]) }
    if let g = take(ROW_MOND), let mo = month(g[1]), let d = Int(g[2]) { return (mo, d, Int(g[3]), g[4]) }
    if let g = take(ROW_NUM), let d = Int(g[1]), let mo = Int(g[2]), var y = Int(g[3]) { if y < 100 { y += 2000 }; return (mo, d, y, g[4]) }
    return nil
}

let SKIP_ROWS = ["balance brought forward", "balance from previous", "previous balance", "new balance", "closing balance",
                 "opening balance", "total of", "total new", "total spend", "minimum payment", "payment due", "credit limit",
                 "available to spend", "statement date", "page "]

func parsePDFStatement(filename: String, data: Data) throws -> (String, [Tx]) {
    guard let doc = PDFDocument(data: data) else { throw ImportError(message: "That PDF couldn't be opened.") }
    if doc.isLocked { throw ImportError(message: "That PDF is password protected. Please save an unlocked copy first.") }
    let pages = pdfRows(doc)
    let allText = pages.flatMap { $0 }.joined(separator: "\n")

    // Rows usually leave the year off ("Oct 24"), so take it from the statement's own dates.
    let today = Day.today()
    let ref = datesIn(allText).map { $0.1 }.filter { $0 <= today }.max() ?? today
    let refParts = ref.split(separator: "-").compactMap { Int($0) }

    var txs: [Tx] = []
    for rows in pages {
        for (i, row) in rows.enumerated() {
            let low = row.lowercased()
            if SKIP_ROWS.contains(where: { low.contains($0) }) { continue }
            var s = row
            if let m = ROW_CARD.firstMatch(in: s, range: NSRange(location: 0, length: (s as NSString).length)) {
                s = (s as NSString).substring(from: m.range.length)
            }
            guard let (mo, d, y0, rest0) = leadingDate(s) else { continue }
            var rest = rest0
            if let (_, _, _, after) = leadingDate(rest) { rest = after }   // a second "date entered" column

            let ns = rest as NSString
            guard let m = ROW_AMOUNT.firstMatch(in: rest, range: NSRange(location: 0, length: ns.length)) else { continue }
            func grp(_ k: Int) -> String { m.range(at: k).location == NSNotFound ? "" : ns.substring(with: m.range(at: k)).uppercased() }
            guard let amount = Double(grp(3).replacingOccurrences(of: ",", with: "")), amount > 0 else { continue }
            var desc = ns.substring(to: m.range.location).trimmed
            desc = desc.replacingOccurrences(of: "\\s+(GB|GBR|UK)$", with: "", options: [.regularExpression, .caseInsensitive])
            if desc.isEmpty { continue }

            let nextIsCR = i + 1 < rows.count && rows[i + 1].trimmed.uppercased() == "CR"
            let credit = grp(1) == "CR" || grp(4) == "CR" || grp(4) == "+" || nextIsCR
                || desc.lowercased().contains("payment received") || desc.lowercased().contains("thank you")

            var year = y0 ?? (mo <= refParts[1] ? refParts[0] : refParts[0] - 1)
            if y0 == nil, let iso = Day.make(year, mo, d), Day.diff(today, iso) > 1 { year -= 1 }
            guard let iso = Day.make(year, mo, d) else { continue }
            txs.append(Tx(date: iso, desc: desc.collapseSpaces(), amount: round2(amount), spend: !credit))
        }
    }
    if txs.isEmpty {
        throw ImportError(message: "I couldn't find any transactions in that PDF. If it's a summary page, try the full statement, or download a CSV instead.")
    }
    return (guessBank(filename, allText) ?? "Card", txs)
}

struct FullTx { let id: String; let bank: String; let date: String; let desc: String; let amount: Double; let spend: Bool }

/// Merge every statement. Overlapping downloads from the same bank aren't double counted,
/// but genuine repeats in one file (two £3.20 coffees on one day) are kept.
func allTransactions(_ db: DB) -> [FullTx] {
    struct Key: Hashable { let date: String; let amount: Double; let desc: String; let spend: Bool }
    var byBank: [String: [Key: Int]] = [:], shown: [String: String] = [:], order: [String] = []
    for st in db.statements {
        var counts: [Key: Int] = [:]
        for t in st.transactions {
            let k = Key(date: t.date, amount: t.amount, desc: t.desc.lowercased(), spend: t.spend)
            counts[k, default: 0] += 1
            let sk = "\(st.bank)|\(k.date)|\(k.amount)|\(k.desc)|\(k.spend)"
            if shown[sk] == nil { shown[sk] = t.desc }
        }
        if byBank[st.bank] == nil { order.append(st.bank) }
        var merged = byBank[st.bank] ?? [:]
        for (k, n) in counts { merged[k] = max(merged[k] ?? 0, n) }
        byBank[st.bank] = merged
    }
    var out: [FullTx] = []
    for bank in order {
        for (k, n) in byBank[bank]! {
            let desc = shown["\(bank)|\(k.date)|\(k.amount)|\(k.desc)|\(k.spend)"] ?? k.desc
            for i in 0..<n {
                out.append(FullTx(id: String(format: "%@|%@|%.2f|%@|%d", bank, k.date, k.amount, k.desc, i),
                                  bank: bank, date: k.date, desc: desc, amount: k.amount, spend: k.spend))
            }
        }
    }
    return out.sorted { ($0.date, $0.id) < ($1.date, $1.id) }
}

// MARK: - Reading receipts

struct OCRLine { let text: String; let y: Double }

/// Apple's on-device text recognition. Returns the receipt's lines, top to bottom.
func recognise(_ url: URL) throws -> [OCRLine] {
    guard let src = CGImageSourceCreateWithURL(url as CFURL, nil),
          let image = CGImageSourceCreateImageAtIndex(src, 0, nil) else { throw ImportError(message: "Couldn't open that photo.") }
    var orientation = CGImagePropertyOrientation.up
    if let props = CGImageSourceCopyPropertiesAtIndex(src, 0, nil) as? [CFString: Any],
       let raw = props[kCGImagePropertyOrientation] as? UInt32, let o = CGImagePropertyOrientation(rawValue: raw) { orientation = o }

    return try recogniseImage(image, orientation)
}

func recogniseImage(_ image: CGImage, _ orientation: CGImagePropertyOrientation) throws -> [OCRLine] {
    let req = VNRecognizeTextRequest()
    req.recognitionLevel = .accurate
    req.usesLanguageCorrection = true
    req.recognitionLanguages = ["en-GB", "en-US"]
    try VNImageRequestHandler(cgImage: image, orientation: orientation, options: [:]).perform([req])

    struct Obs { let text: String; let x, y, h: Double }
    var obs: [Obs] = (req.results ?? []).compactMap { o in
        guard let s = o.topCandidates(1).first?.string else { return nil }
        let b = o.boundingBox
        return Obs(text: s, x: Double(b.minX), y: Double(1 - b.maxY), h: Double(b.height))
    }
    // Group words that sit on the same line (the label and price are often separate).
    obs.sort { $0.y + $0.h / 2 < $1.y + $1.h / 2 }
    var rows: [(yc: Double, h: Double, items: [Obs])] = []
    for o in obs {
        let yc = o.y + o.h / 2
        if let last = rows.last, abs(yc - last.yc) < 0.55 * min(o.h, last.h) { rows[rows.count - 1].items.append(o); continue }
        rows.append((yc, o.h, [o]))
    }
    return rows.map { r in OCRLine(text: r.items.sorted { $0.x < $1.x }.map { $0.text }.joined(separator: "  "), y: r.yc) }
}

let MONEY_RE = rx("(?<![\\d.,])(-?)\\s?£?\\s?(\\d{1,5}(?:,\\d{3})*[.,]\\d{2})(?!\\d)")

func moneyValues(_ s: String) -> [Double] {
    s.groups(MONEY_RE).compactMap { g in
        var n = g[2]
        n = (n.contains(",") && n.contains(".")) ? n.replacingOccurrences(of: ",", with: "") : n.replacingOccurrences(of: ",", with: ".")
        guard let v = Double(n) else { return nil }
        return g[1] == "-" ? -v : v
    }
}

let TOTAL_RULES: [(Int, [String])] = [
    (100, ["total to pay", "amount due", "balance due", "amount to pay", "to pay", "total due", "amount payable"]),
    (95, ["grand total", "total gbp", "total £", "order total"]),
    (90, ["total"]),
    (70, ["balance"]),
    (60, ["visa", "mastercard", "maestro", "debit card", "credit card", "amex", "american express", "contactless",
          "card payment", "apple pay", "google pay", "paid by card", "card sale", "chip & pin", "chip and pin", "card"]),
    (50, ["amount", "sale", "purchase"]),
]
let TOTAL_EXCLUDE = ["subtotal", "sub total", "sub-total", "saving", "discount", "vat", "you saved", "points", "change",
                     "tendered", "cash", "items", "qty", "quantity", "tip suggestion", "net", "excl", "before"]

func findTotal(_ lines: [OCRLine]) -> (Double?, Bool) {
    var cands: [(score: Int, value: Double)] = []
    for (i, ln) in lines.enumerated() {
        let low = ln.text.lowercased()
        for (score, words) in TOTAL_RULES where words.contains(where: { low.contains($0) }) {
            if score < 100 && TOTAL_EXCLUDE.contains(where: { low.contains($0) }) { break }
            var vals = moneyValues(ln.text).filter { $0 > 0 }
            if vals.isEmpty && i + 1 < lines.count && lines[i + 1].text.lettersOnly.count <= 4 {
                vals = moneyValues(lines[i + 1].text).filter { $0 > 0 }
            }
            if let v = vals.last { cands.append((score, v)) }
            break
        }
    }
    if let best = cands.max(by: { ($0.score, $0.value) < ($1.score, $1.value) }) {
        let cards = Set(cands.filter { $0.score == 60 }.map { $0.value })
        return (best.value, best.score >= 90 && (cards.isEmpty || cards.contains(best.value)))
    }
    // Fallback: the biggest amount on the receipt, ignoring cash and change lines.
    let vals = lines.filter { l in !["change", "cash", "tendered", "saving"].contains(where: { l.text.lowercased().contains($0) }) }
        .flatMap { moneyValues($0.text) }.filter { $0 > 0 }
    return (vals.max(), false)
}

func findReceiptDate(_ text: String) -> String? {
    let today = Day.today()
    return datesIn(text).first { $0.1 >= "2000-01-01" && Day.diff(today, $0.1) <= 1 }?.1
}

let KNOWN_SHOPS: [(String, [String])] = [
    ("Tesco", ["tesco"]), ("Sainsbury's", ["sainsbury"]), ("Asda", ["asda"]), ("Morrisons", ["morrison"]),
    ("Waitrose", ["waitrose"]), ("M&S", ["marks & spencer", "marks and spencer", "marks&spencer", "m&s", "m & s"]),
    ("Aldi", ["aldi"]), ("Lidl", ["lidl"]), ("Co-op", ["co-op", "coop", "co-operative", "cooperative"]),
    ("Iceland", ["iceland"]), ("Boots", ["boots"]), ("Superdrug", ["superdrug"]), ("John Lewis", ["john lewis"]),
    ("Next", ["next retail", "next plc", "next.co.uk"]), ("Primark", ["primark"]), ("B&Q", ["b&q", "b & q"]),
    ("Wickes", ["wickes"]), ("Screwfix", ["screwfix"]), ("Argos", ["argos"]), ("Currys", ["currys"]),
    ("Costa", ["costa"]), ("Greggs", ["greggs"]), ("Pret", ["pret a manger", "pret"]), ("Starbucks", ["starbucks"]),
    ("Caffè Nero", ["caffe nero", "caffè nero"]), ("Shell", ["shell"]), ("Esso", ["esso"]), ("Texaco", ["texaco"]),
    ("TK Maxx", ["tk maxx", "tkmaxx"]), ("Dunelm", ["dunelm"]), ("Homebase", ["homebase"]), ("Halfords", ["halfords"]),
    ("WHSmith", ["whsmith", "wh smith"]), ("Waterstones", ["waterstones"]), ("Poundland", ["poundland"]),
    ("Home Bargains", ["home bargains"]), ("B&M", ["b&m", "b & m"]), ("The Range", ["the range"]), ("Matalan", ["matalan"]),
    ("Robert Dyas", ["robert dyas"]), ("Specsavers", ["specsavers"]), ("Ikea", ["ikea"]),
    ("Holland & Barrett", ["holland & barrett", "holland and barrett"]), ("Card Factory", ["card factory"]),
    ("Pets at Home", ["pets at home"]), ("Hobbycraft", ["hobbycraft"]),
]
let JUNK_HEADER = ["welcome", "receipt", "tel", "phone", "vat", "www", "http", "@", "thank", "store", "branch", "manager", "till", "date", "time"]

func findMerchant(_ lines: [OCRLine]) -> String {
    let full = lines.map { $0.text }.joined(separator: " \n").lowercased()
    for (name, pats) in KNOWN_SHOPS {
        for p in pats where full.has(rx("(?<![a-z])" + NSRegularExpression.escapedPattern(for: p) + "(?![a-z])")) { return name }
    }
    for ln in lines.prefix(8) {
        let t = ln.text.trimmed
        if t.lettersOnly.count >= 3 && !JUNK_HEADER.contains(where: { t.lowercased().contains($0) }) && moneyValues(t).isEmpty {
            return String(t.capitalized.prefix(40))
        }
    }
    return ""
}

/// Saves a browser-friendly JPEG, turned the right way up (iPhone photos are HEIC and often sideways).
func makeDisplayCopy(from: URL, to: URL) -> Bool {
    guard let src = CGImageSourceCreateWithURL(from as CFURL, nil) else { return false }
    let opts: [CFString: Any] = [kCGImageSourceCreateThumbnailFromImageAlways: true,
                                 kCGImageSourceCreateThumbnailWithTransform: true,
                                 kCGImageSourceThumbnailMaxPixelSize: 1800]
    guard let img = CGImageSourceCreateThumbnailAtIndex(src, 0, opts as CFDictionary),
          let dest = CGImageDestinationCreateWithURL(to as CFURL, UTType.jpeg.identifier as CFString, 1, nil) else { return false }
    CGImageDestinationAddImage(dest, img, [kCGImageDestinationLossyCompressionQuality: 0.8] as CFDictionary)
    return CGImageDestinationFinalize(dest)
}

// MARK: - Matching

let STOPWORDS: Set<String> = ["ltd", "limited", "plc", "uk", "gb", "the", "and", "store", "stores", "supermarket", "supermarkets",
    "smkts", "smkt", "mkts", "co", "com", "www", "london", "contactless", "card", "payment", "pos", "via", "apple", "pay", "visa",
    "purchase", "debit", "online", "shop", "superstore", "express", "extra", "local", "metro", "simply", "food", "retail", "group",
    "services", "station", "petrol"]
let ALIASES: [(String, String)] = [("marks & spencer", "marksspencer"), ("marks and spencer", "marksspencer"), ("marks&spencer", "marksspencer"),
    ("m&s", "marksspencer"), ("m & s", "marksspencer"), ("b&q", "bandq"), ("b & q", "bandq"), ("b&m", "bandm"), ("b & m", "bandm"),
    ("sainsbury's", "sainsburys"), ("co-op", "coop"), ("co op", "coop")]

func nameTokens(_ s: String) -> [String] {
    var s = s.lowercased()
    for (k, v) in ALIASES { s = s.replacingOccurrences(of: k, with: " \(v) ") }
    s = s.replacingOccurrences(of: "/", with: " ").replacingOccurrences(of: "-", with: " ")
    s = String(s.unicodeScalars.filter { CharacterSet.alphanumerics.contains($0) || $0 == " " })
    return s.split(separator: " ").map(String.init).filter { $0.count >= 3 && !STOPWORDS.contains($0) && Int($0) == nil }
}

func nameScore(_ merchant: String, _ desc: String) -> Double {
    let a = nameTokens(merchant), b = nameTokens(desc)
    if a.isEmpty || b.isEmpty { return 0 }
    let hits = a.filter { t in b.contains { u in u.hasPrefix(String(t.prefix(5))) || t.hasPrefix(String(u.prefix(5))) } }.count
    if hits > 0 { return min(1, 0.5 + 0.5 * Double(hits) / Double(a.count)) }
    let ca = a.joined(), cb = b.joined()
    if ca.count >= 4 && (cb.contains(String(ca.prefix(6))) || ca.contains(String(cb.prefix(6)))) { return 0.6 }
    return 0
}

/// A card charge usually appears on the statement up to a week after the receipt date.
func inWindow(_ receiptDate: String, _ txDate: String) -> Bool { (-2...7).contains(Day.diff(receiptDate, txDate)) }

func txJSON(_ t: FullTx) -> [String: Any] {
    ["id": t.id, "bank": t.bank, "date": t.date, "desc": t.desc, "amount": t.amount, "spend": t.spend]
}

func computeState(_ db: DB) -> [String: Any] {
    let txs = allTransactions(db)
    let spends = txs.filter { $0.spend }
    var byID: [String: FullTx] = [:]
    for t in txs { byID[t.id] = t }
    var coverage: [String: (String, String)] = [:]
    for t in txs {
        let c = coverage[t.bank] ?? (t.date, t.date)
        coverage[t.bank] = (min(c.0, t.date), max(c.1, t.date))
    }
    let latest = coverage.values.map { $0.1 }.max()

    var used = Set<String>(), matched: [String: FullTx] = [:]

    // 1. Charges she picked herself.
    for r in db.receipts { if let l = r.link, let t = byID[l] { used.insert(l); matched[r.id] = t } }

    // 2. Exact amounts, best shop name and date fit first.
    var pairs: [(Double, String, String)] = []
    for r in db.receipts where matched[r.id] == nil && r.cash != true {
        guard let total = r.total, let d = r.date else { continue }
        for t in spends where abs(t.amount - total) < 0.005 && inWindow(d, t.date) {
            pairs.append((nameScore(r.merchant, t.desc) * 10 - Double(abs(Day.diff(d, t.date))), r.id, t.id))
        }
    }
    for (_, rid, tid) in pairs.sorted(by: { $0.0 > $1.0 }) where matched[rid] == nil && !used.contains(tid) {
        used.insert(tid); matched[rid] = byID[tid]
    }

    var flagged: [String: String] = [:]
    var out: [[String: Any]] = []
    for r in db.receipts {
        var item: [String: Any] = ["id": r.id, "file": r.file, "photo": r.photo, "added": r.added, "merchant": r.merchant,
                                   "date": r.date ?? NSNull(), "total": r.total ?? NSNull(), "confident": r.confident,
                                   "binned": r.binned ?? false, "cash": r.cash ?? false, "link": r.link ?? NSNull()]
        var nearby: [(Double, FullTx)] = []
        if let d = r.date {
            for t in spends where inWindow(d, t.date) && (!used.contains(t.id) || matched[r.id]?.id == t.id) {
                nearby.append((nameScore(r.merchant, t.desc), t))
            }
            nearby.sort { ($0.0, -abs(Day.diff(d, $0.1.date))) > ($1.0, -abs(Day.diff(d, $1.1.date))) }
        }
        item["nearby"] = nearby.prefix(8).map { txJSON($0.1) }

        if r.cash == true {
            item["status"] = "cash"
        } else if let t = matched[r.id] {
            item["status"] = "matched"; item["tx"] = txJSON(t)
        } else if r.total == nil || r.date == nil {
            item["status"] = "unreadable"
        } else {
            let sameShop = nearby.filter { $0.0 >= 0.5 }.map { $0.1 }
            if let t = sameShop.min(by: { abs(Day.diff(r.date!, $0.date)) < abs(Day.diff(r.date!, $1.date)) }) {
                item["status"] = "mismatch"; item["tx"] = txJSON(t); item["difference"] = round2(t.amount - r.total!)
                flagged[t.id] = r.id
            } else if let l = latest, Day.diff(r.date!, l) >= 3 {
                item["status"] = "notfound"
            } else {
                item["status"] = "waiting"
            }
        }
        out.append(item)
    }

    let receiptFor = Dictionary(matched.map { ($0.value.id, $0.key) }, uniquingKeysWith: { a, _ in a })
    let ticks = Set(db.ticks ?? [])
    let txList: [[String: Any]] = txs.reversed().map { t in
        var j = txJSON(t)
        j["receipt"] = receiptFor[t.id] ?? NSNull()
        j["flag"] = flagged[t.id] ?? NSNull()
        j["ticked"] = ticks.contains(t.id)
        return j
    }

    // Each statement as she sees it on paper: every charge, ticked off by a receipt or by her.
    let statements: [[String: Any]] = db.statements.map { s in
        var seen: [String: Int] = [:]
        var items: [[String: Any]] = []
        var done = 0, left = 0, leftAmount = 0.0
        for t in s.transactions {
            let key = String(format: "%@|%@|%.2f|%@", s.bank, t.date, t.amount, t.desc.lowercased())
            let n = seen[key, default: 0]; seen[key] = n + 1
            let id = "\(key)|\(n)"
            let receipt = receiptFor[id], manual = ticks.contains(id)
            if t.spend {
                if receipt != nil || manual { done += 1 } else { left += 1; leftAmount += t.amount }
            }
            items.append(["id": id, "date": t.date, "desc": t.desc, "amount": t.amount, "spend": t.spend,
                          "receipt": receipt ?? NSNull(), "flag": flagged[id] ?? NSNull(), "ticked": manual])
        }
        return ["id": s.id, "bank": s.bank, "file": s.file, "count": s.transactions.count, "added": s.added,
                "from": s.transactions.map { $0.date }.min() ?? "", "to": s.transactions.map { $0.date }.max() ?? "",
                "items": items, "done": done, "left": left, "leftAmount": round2(leftAmount)]
    }
    return ["receipts": out, "statements": statements, "transactions": txList,
            "coverage": coverage.mapValues { ["from": $0.0, "to": $0.1] }]
}

// MARK: - Adding things

let IMAGE_EXT: Set<String> = ["jpg", "jpeg", "png", "heic", "heif", "tif", "tiff", "webp", "gif", "bmp"]

func addReceipt(_ store: Store, filename: String, data: Data) throws -> String {
    let rid = newID()
    let ext = (filename as NSString).pathExtension.lowercased()
    let original = store.photos.appendingPathComponent("\(rid)-original.\(ext.isEmpty ? "jpg" : ext)")
    try data.write(to: original)
    let shown = store.photos.appendingPathComponent("\(rid).jpg")
    let photo = makeDisplayCopy(from: original, to: shown) ? shown.lastPathComponent : original.lastPathComponent

    var r = Receipt(id: rid, file: filename, photo: photo, added: nowStamp(), merchant: "", date: nil, total: nil)
    do {
        let lines = try recognise(original)
        let text = lines.map { $0.text }.joined(separator: "\n")
        let (total, confident) = findTotal(lines)
        r.text = text
        r.merchant = findMerchant(lines)
        r.date = findReceiptDate(text)
        r.total = total.map(round2)
        r.confident = confident && r.date != nil
    } catch {
        r.error = "Couldn't read the photo: \(error.localizedDescription)"
    }
    let rec = r
    store.change { $0.receipts.append(rec) }
    return rid
}

func addStatement(_ store: Store, filename: String, data: Data) throws -> (String, Int) {
    let isPDF = data.prefix(5) == Data("%PDF-".utf8) || filename.lowercased().hasSuffix(".pdf")
    let (bank, txs) = isPDF ? try parsePDFStatement(filename: filename, data: data) : try parseStatement(filename: filename, data: data)
    let txKey: ([Tx]) -> [String] = { $0.map { "\($0.date)|\($0.amount)|\($0.desc)|\($0.spend)" } }
    if store.snapshot().statements.contains(where: { $0.bank == bank && txKey($0.transactions) == txKey(txs) }) {
        throw ImportError(message: "That statement is already in the app, so it wasn't added again.")
    }
    // Keep her original file, named so she can find it: "Amex 25 Oct 2026 to 24 Nov 2026.pdf"
    let from = txs.map { $0.date }.min() ?? "", to = txs.map { $0.date }.max() ?? ""
    let ext = (filename as NSString).pathExtension.isEmpty ? (isPDF ? "pdf" : "csv") : (filename as NSString).pathExtension.lowercased()
    var name = safeFileName("\(bank) \(longDate(from)) to \(longDate(to))")
    var dest = store.statementsDir.appendingPathComponent("\(name).\(ext)")
    var n = 2
    while FileManager.default.fileExists(atPath: dest.path) {
        if (try? Data(contentsOf: dest)) == data { break }   // the same file dropped in twice
        name = safeFileName("\(bank) \(longDate(from)) to \(longDate(to)) (\(n))"); n += 1
        dest = store.statementsDir.appendingPathComponent("\(name).\(ext)")
    }
    if !FileManager.default.fileExists(atPath: dest.path) { try? data.write(to: dest) }
    var st = Statement(id: newID(), bank: bank, file: filename, added: nowStamp(), transactions: txs)
    st.original = dest.lastPathComponent
    store.change { $0.statements.append(st) }
    return (bank, txs.count)
}
