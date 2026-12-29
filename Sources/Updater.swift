// Checks GitHub for a newer release and installs it in place, so fixes reach her with one click.
// Her receipts and statements live in ~/Library/Application Support/Receipt Checker, so an update never touches them.

import AppKit

final class Updater {
    let repo: String
    let current: String
    private let lock = NSLock()
    private var latest: String?
    private var zipURL: URL?
    private var notes: String = ""
    private var checkedAt: Date?
    private var lastError: String?

    init() {
        let info = Bundle.main.infoDictionary ?? [:]
        repo = info["RCUpdateRepo"] as? String ?? ""
        current = info["CFBundleShortVersionString"] as? String ?? "0.0.0"
    }

    static func newer(_ a: String, than b: String) -> Bool {
        let pa = a.trimmingCharacters(in: CharacterSet(charactersIn: "vV")).split(separator: ".").map { Int($0) ?? 0 }
        let pb = b.trimmingCharacters(in: CharacterSet(charactersIn: "vV")).split(separator: ".").map { Int($0) ?? 0 }
        for i in 0..<max(pa.count, pb.count) {
            let x = i < pa.count ? pa[i] : 0, y = i < pb.count ? pb[i] : 0
            if x != y { return x > y }
        }
        return false
    }

    private func get(_ url: URL, timeout: TimeInterval = 15) -> (Data?, String?) {
        var req = URLRequest(url: url, cachePolicy: .reloadIgnoringLocalCacheData, timeoutInterval: timeout)
        req.setValue("ReceiptChecker/\(current)", forHTTPHeaderField: "User-Agent")
        req.setValue("application/vnd.github+json", forHTTPHeaderField: "Accept")
        let sem = DispatchSemaphore(value: 0)
        var out: Data?, err: String?
        URLSession.shared.dataTask(with: req) { data, resp, e in
            if let e = e { err = e.localizedDescription }
            else if let h = resp as? HTTPURLResponse, h.statusCode != 200 { err = "GitHub said \(h.statusCode)" }
            else { out = data }
            sem.signal()
        }.resume()
        sem.wait()
        return (out, err)
    }

    /// Ask GitHub for the latest release (at most every 10 minutes unless forced).
    func check(force: Bool) {
        lock.lock(); defer { lock.unlock() }
        if repo.isEmpty { return }
        if !force, let t = checkedAt, Date().timeIntervalSince(t) < 600 { return }
        checkedAt = Date()
        let (data, err) = get(URL(string: "https://api.github.com/repos/\(repo)/releases/latest")!)
        guard let d = data, let obj = (try? JSONSerialization.jsonObject(with: d)) as? [String: Any],
              let tag = obj["tag_name"] as? String else { lastError = err ?? "Couldn't check for updates."; return }
        lastError = nil
        latest = tag.trimmingCharacters(in: CharacterSet(charactersIn: "vV"))
        notes = (obj["body"] as? String ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
        let assets = obj["assets"] as? [[String: Any]] ?? []
        zipURL = assets.first { ($0["name"] as? String ?? "").hasSuffix(".zip") }
            .flatMap { $0["browser_download_url"] as? String }.flatMap(URL.init(string:))
    }

    func status(refresh: Bool) -> [String: Any] {
        check(force: refresh)
        lock.lock(); defer { lock.unlock() }
        let available = latest.map { Updater.newer($0, than: current) } ?? false
        return ["current": current, "latest": latest ?? NSNull(), "available": available && zipURL != nil,
                "notes": notes, "error": lastError ?? NSNull()]
    }

    /// Download the new version, swap it in for this one, and reopen.
    func install() -> Response {
        check(force: true)
        lock.lock()
        let url = zipURL, version = latest
        lock.unlock()
        guard let zip = url, let v = version, Updater.newer(v, than: current) else { return .error("You already have the latest version.") }

        let fm = FileManager.default
        let work = fm.temporaryDirectory.appendingPathComponent("ReceiptCheckerUpdate-\(UUID().uuidString)")
        do {
            try fm.createDirectory(at: work, withIntermediateDirectories: true)
            let (data, err) = get(zip, timeout: 300)
            guard let d = data else { return .error("Couldn't download the update: \(err ?? "unknown error")") }
            let zipFile = work.appendingPathComponent("update.zip")
            try d.write(to: zipFile)
            try run("/usr/bin/ditto", ["-x", "-k", zipFile.path, work.path])
            guard let newApp = try fm.contentsOfDirectory(at: work, includingPropertiesForKeys: nil).first(where: { $0.pathExtension == "app" }),
                  Bundle(url: newApp)?.bundleIdentifier == Bundle.main.bundleIdentifier else {
                return .error("The update file didn't look right, so nothing was changed.")
            }
            _ = try? run("/usr/bin/xattr", ["-dr", "com.apple.quarantine", newApp.path])

            let here = Bundle.main.bundleURL
            if here.path.contains("/AppTranslocation/") {
                return .error("Please move Receipt Checker into your Applications folder first, then try again.")
            }
            let old = work.appendingPathComponent("old.app")
            try fm.moveItem(at: here, to: old)
            do { try fm.moveItem(at: newApp, to: here) } catch {
                try? fm.moveItem(at: old, to: here)   // put the old one back
                throw error
            }
        } catch {
            return .error("Couldn't install the update: \(error.localizedDescription)")
        }

        // Reopen the new version once this one has quit.
        let path = Bundle.main.bundleURL.path
        let p = Process()
        p.executableURL = URL(fileURLWithPath: "/bin/sh")
        p.arguments = ["-c", "sleep 1; /usr/bin/open \"$0\"", path]
        try? p.run()
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.4) { NSApp.terminate(nil) }
        return .json(["ok": true, "version": v])
    }

    @discardableResult
    private func run(_ tool: String, _ args: [String]) throws -> Int32 {
        let p = Process()
        p.executableURL = URL(fileURLWithPath: tool)
        p.arguments = args
        try p.run(); p.waitUntilExit()
        if p.terminationStatus != 0 { throw ImportError(message: "\((tool as NSString).lastPathComponent) failed") }
        return p.terminationStatus
    }
}

extension ImportError: LocalizedError { var errorDescription: String? { message } }
