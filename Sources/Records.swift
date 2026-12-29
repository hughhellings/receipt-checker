// Writes a plain, readable record of everything into the Receipt Checker folder,
// so it can be read (or printed) without the app.

import Foundation

let RECORDS_NAME = "Receipt Checker Records.md"

func safeFileName(_ s: String) -> String {
    let bad = CharacterSet(charactersIn: "/\\:?*\"<>|\n\r\t")
    let cleaned = String(s.unicodeScalars.map { bad.contains($0) ? " " : Character($0) }).collapseSpaces().trimmed
    return String(cleaned.prefix(120))
}

func longDate(_ iso: String?) -> String {
    guard let iso = iso, let d = Day.date(iso) else { return "no date" }
    let f = DateFormatter(); f.locale = Locale(identifier: "en_GB"); f.timeZone = Day.utc; f.dateFormat = "d MMM yyyy"
    return f.string(from: d)
}

private func monthName(_ iso: String?) -> String {
    guard let iso = iso, let d = Day.date(iso) else { return "No date" }
    let f = DateFormatter(); f.locale = Locale(identifier: "en_GB"); f.timeZone = Day.utc; f.dateFormat = "MMMM yyyy"
    return f.string(from: d)
}

private func gbp(_ v: Any?) -> String {
    guard let n = v as? Double else { return "—" }
    let f = NumberFormatter(); f.numberStyle = .currency; f.locale = Locale(identifier: "en_GB")
    return f.string(from: NSNumber(value: n)) ?? String(format: "£%.2f", n)
}

/// Markdown tables break on "|"; keep descriptions on one safe line.
private func cell(_ s: Any?) -> String {
    ((s as? String) ?? "").replacingOccurrences(of: "|", with: "/").replacingOccurrences(of: "\n", with: " ")
}

func writeRecords(_ store: Store) {
    let fm = FileManager.default
    let db = store.snapshot()
    let state = computeState(db)
    let receipts = state["receipts"] as? [[String: Any]] ?? []
    let statements = state["statements"] as? [[String: Any]] ?? []

    // 1. Receipt photos/<Month Year>/<date> <shop> £<total>.jpg  (hard links, so no extra disk space)
    let photosOut = store.dir.appendingPathComponent("Receipt photos")
    // Only remove the files this app made last time, never anything she put there herself.
    let manifest = store.appData.appendingPathComponent("photo-links.json")
    let previous = (try? JSONDecoder().decode([String].self, from: Data(contentsOf: manifest))) ?? []
    for rel in previous { try? fm.removeItem(at: store.dir.appendingPathComponent(rel)) }
    for sub in (try? fm.contentsOfDirectory(at: photosOut, includingPropertiesForKeys: nil)) ?? [] {
        if ((try? fm.contentsOfDirectory(atPath: sub.path)) ?? ["x"]).filter({ $0 != ".DS_Store" }).isEmpty { try? fm.removeItem(at: sub) }
    }
    var made: [String] = []
    var photoPath: [String: String] = [:]
    for r in db.receipts {
        let src = store.photos.appendingPathComponent(r.photo)
        guard fm.fileExists(atPath: src.path) else { continue }
        let month = r.date.map { String($0.prefix(7)) + " " + monthName($0) } ?? "No date"
        let folder = photosOut.appendingPathComponent(safeFileName(month))
        try? fm.createDirectory(at: folder, withIntermediateDirectories: true)
        let total = r.total.map { String(format: "£%.2f", $0) } ?? "no total"
        let base = safeFileName("\(r.date ?? "no date") \(r.merchant.isEmpty ? "Receipt" : r.merchant) \(total)")
        let ext = (r.photo as NSString).pathExtension
        var dest = folder.appendingPathComponent("\(base).\(ext)")
        var n = 2
        while fm.fileExists(atPath: dest.path) { dest = folder.appendingPathComponent("\(base) (\(n)).\(ext)"); n += 1 }
        if (try? fm.linkItem(at: src, to: dest)) == nil { try? fm.copyItem(at: src, to: dest) }
        photoPath[r.id] = "Receipt photos/\(folder.lastPathComponent)/\(dest.lastPathComponent)"
        made.append(photoPath[r.id]!)
    }
    try? JSONEncoder().encode(made).write(to: manifest, options: .atomic)
    func photoLink(_ rid: Any?) -> String {
        guard let id = rid as? String, let p = photoPath[id] else { return "" }
        return "[photo](<\(p)>)"
    }

    // 2. The readable record.
    let verified = receipts.filter { ["matched", "cash"].contains($0["status"] as? String ?? "") }
    let toCheck = receipts.filter { ["mismatch", "notfound", "unreadable"].contains($0["status"] as? String ?? "") }
    let waiting = receipts.filter { ($0["status"] as? String) == "waiting" }
    let left = statements.reduce(0) { $0 + ($1["left"] as? Int ?? 0) }
    let updated: String = {
        let f = DateFormatter(); f.locale = Locale(identifier: "en_GB"); f.dateFormat = "d MMMM yyyy 'at' HH:mm"
        return f.string(from: Date())
    }()

    var md = "# Receipt Checker records\n\n"
    md += "_Kept up to date by the Receipt Checker app. Last updated \(updated)._\n\n"
    md += "- **\(verified.count)** receipts verified\n"
    md += "- **\(toCheck.count)** receipts need checking\n"
    md += "- **\(left)** statement charges still to tick off\n\n"

    if !toCheck.isEmpty {
        md += "## Needs checking\n\n| Date | Shop | Receipt | Problem | |\n|---|---|---:|---|---|\n"
        for r in toCheck {
            var problem = ""
            switch r["status"] as? String {
            case "mismatch":
                let tx = r["tx"] as? [String: Any]
                problem = "Charged \(gbp(tx?["amount"])) on \(cell(tx?["bank"])), but the receipt says \(gbp(r["total"]))"
            case "notfound": problem = "No matching charge on the statements"
            default: problem = "Couldn't read the total or date"
            }
            md += "| \(longDate(r["date"] as? String)) | \(cell(r["merchant"])) | \(gbp(r["total"])) | \(problem) | \(photoLink(r["id"])) |\n"
        }
        md += "\n"
    }

    md += "## Statements\n\n"
    if statements.isEmpty { md += "No statements added yet.\n\n" }
    for s in statements.sorted(by: { ($0["to"] as? String ?? "") > ($1["to"] as? String ?? "") }) {
        let done = s["done"] as? Int ?? 0, l = s["left"] as? Int ?? 0
        md += "### \(cell(s["bank"])) · \(longDate(s["from"] as? String)) to \(longDate(s["to"] as? String))\n\n"
        md += l == 0 ? "All \(done) charges ticked off ✓\n\n" : "\(done) of \(done + l) ticked off · **\(l) left (\(gbp(s["leftAmount"])))**\n\n"
        if let o = db.statements.first(where: { $0.id == s["id"] as? String })?.original { md += "Statement file: [\(o)](<Statements/\(o)>)\n\n" }
        md += "| | Date | Description | Amount | How |\n|---|---|---|---:|---|\n"
        for t in s["items"] as? [[String: Any]] ?? [] {
            let spend = t["spend"] as? Bool ?? true
            let receipt = t["receipt"] as? String, ticked = t["ticked"] as? Bool ?? false, flag = t["flag"] as? String
            let mark = !spend ? "–" : (receipt != nil || ticked) ? "✓" : flag != nil ? "!" : "☐"
            let how = !spend ? "money in" : receipt != nil ? "receipt \(photoLink(receipt))" : ticked ? "ticked by hand"
                : flag != nil ? "receipt amount differs \(photoLink(flag))" : ""
            md += "| \(mark) | \(longDate(t["date"] as? String)) | \(cell(t["desc"])) | \(spend ? "" : "−")\(gbp(t["amount"])) | \(how) |\n"
        }
        md += "\n"
    }

    md += "## Verified receipts\n\n"
    if verified.isEmpty { md += "None yet.\n\n" }
    var currentMonth = ""
    for r in verified.sorted(by: { ($0["date"] as? String ?? "") > ($1["date"] as? String ?? "") }) {
        let m = monthName(r["date"] as? String)
        if m != currentMonth {
            md += (currentMonth.isEmpty ? "" : "\n") + "### \(m)\n\n| Date | Shop | Amount | Paid with | |\n|---|---|---:|---|---|\n"
            currentMonth = m
        }
        let tx = r["tx"] as? [String: Any]
        let paid = (r["status"] as? String) == "cash" ? "Cash" : cell(tx?["bank"])
        md += "| \(longDate(r["date"] as? String)) | \(cell(r["merchant"])) | \(gbp(r["total"])) | \(paid) | \(photoLink(r["id"])) |\n"
    }

    if !waiting.isEmpty {
        md += "\n## Waiting for a newer statement\n\n| Date | Shop | Amount | |\n|---|---|---:|---|\n"
        for r in waiting { md += "| \(longDate(r["date"] as? String)) | \(cell(r["merchant"])) | \(gbp(r["total"])) | \(photoLink(r["id"])) |\n" }
    }

    try? md.data(using: .utf8)?.write(to: store.dir.appendingPathComponent(RECORDS_NAME), options: .atomic)
}
