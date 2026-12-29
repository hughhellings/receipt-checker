// A tiny web server that only this Mac can reach (127.0.0.1). The app's window talks to it.

import Foundation
import Network
import AppKit

struct Request {
    let method: String, path: String, query: [String: String], body: Data
}

struct Response {
    var status: Int = 200
    var type: String = "application/json"
    var body: Data = Data()

    static func json(_ obj: Any, status: Int = 200) -> Response {
        Response(status: status, type: "application/json", body: (try? JSONSerialization.data(withJSONObject: obj)) ?? Data())
    }
    static func error(_ msg: String, status: Int = 400) -> Response { json(["error": msg], status: status) }
}

final class HTTPServer {
    private var listener: NWListener!
    private let queue = DispatchQueue(label: "server", attributes: .concurrent)
    let handler: (Request) -> Response
    private(set) var port: UInt16 = 0

    init(handler: @escaping (Request) -> Response) { self.handler = handler }

    func start(ready: @escaping (UInt16) -> Void) throws {
        let params = NWParameters.tcp
        params.requiredLocalEndpoint = NWEndpoint.hostPort(host: "127.0.0.1", port: .any)
        params.allowLocalEndpointReuse = true
        listener = try NWListener(using: params)
        listener.stateUpdateHandler = { [weak self] state in
            if case .ready = state, let p = self?.listener.port?.rawValue { self?.port = p; DispatchQueue.main.async { ready(p) } }
        }
        listener.newConnectionHandler = { [weak self] conn in self?.accept(conn) }
        listener.start(queue: queue)
    }

    private func accept(_ conn: NWConnection) {
        conn.start(queue: queue)
        receive(conn, buffer: Data())
    }

    private func receive(_ conn: NWConnection, buffer: Data) {
        conn.receive(minimumIncompleteLength: 1, maximumLength: 1 << 20) { [weak self] data, _, done, err in
            guard let self = self else { return }
            var buf = buffer
            if let d = data { buf.append(d) }
            if let req = self.parse(buf) {
                let res = self.handler(req)
                self.send(conn, res)
            } else if done || err != nil || buf.count > 200 << 20 {
                conn.cancel()
            } else {
                self.receive(conn, buffer: buf)
            }
        }
    }

    /// Returns a request once the headers and the whole body have arrived.
    private func parse(_ buf: Data) -> Request? {
        guard let headEnd = buf.range(of: Data("\r\n\r\n".utf8)) else { return nil }
        let head = String(decoding: buf[buf.startIndex..<headEnd.lowerBound], as: UTF8.self)
        let lines = head.components(separatedBy: "\r\n")
        let first = lines[0].split(separator: " ")
        guard first.count >= 2 else { return nil }
        var length = 0
        for l in lines.dropFirst() {
            let parts = l.split(separator: ":", maxSplits: 1)
            if parts.count == 2 && parts[0].lowercased() == "content-length" { length = Int(parts[1].trimmingCharacters(in: .whitespaces)) ?? 0 }
        }
        let bodyStart = headEnd.upperBound
        guard buf.count - (bodyStart - buf.startIndex) >= length else { return nil }
        let body = buf[bodyStart..<(bodyStart + length)]

        let target = String(first[1])
        let comps = URLComponents(string: "http://x" + target)
        var query: [String: String] = [:]
        for item in comps?.queryItems ?? [] { query[item.name] = item.value ?? "" }
        return Request(method: String(first[0]), path: comps?.path ?? target, query: query, body: Data(body))
    }

    private func send(_ conn: NWConnection, _ res: Response) {
        let reason = [200: "OK", 400: "Bad Request", 404: "Not Found", 500: "Error"][res.status] ?? "OK"
        var head = "HTTP/1.1 \(res.status) \(reason)\r\n"
        head += "Content-Type: \(res.type)\r\nContent-Length: \(res.body.count)\r\n"
        head += "Cache-Control: no-store\r\nConnection: close\r\n\r\n"
        var out = Data(head.utf8); out.append(res.body)
        conn.send(content: out, completion: .contentProcessed { _ in conn.cancel() })
    }
}

// MARK: - Routes

final class App {
    let store: Store
    let webDir: URL
    let updater: Updater

    init(store: Store, webDir: URL, updater: Updater) { self.store = store; self.webDir = webDir; self.updater = updater }

    func handle(_ req: Request) -> Response {
        let p = req.path, parts = p.split(separator: "/").map(String.init)
        switch (req.method, p) {
        case ("GET", "/"), ("GET", "/index.html"):
            return file(webDir.appendingPathComponent("index.html"), "text/html; charset=utf-8")
        case ("GET", "/api/state"):
            return .json(computeState(store.snapshot()))
        case ("POST", "/api/upload"):
            return upload(req)
        case ("GET", "/api/update"):
            return .json(updater.status(refresh: req.query["refresh"] == "1"))
        case ("POST", "/api/reveal"):
            let target = req.query["what"] == "records" ? store.dir.appendingPathComponent(RECORDS_NAME) : store.dir
            DispatchQueue.main.async { NSWorkspace.shared.activateFileViewerSelecting([target]) }
            return .json(["ok": true])
        case ("GET", "/api/storage"):
            let last = UserDefaults.standard.object(forKey: "lastDriveCopy") as? Date
            let home = FileManager.default.homeDirectoryForCurrentUser.path
            return .json(["folder": store.dir.path.replacingOccurrences(of: home, with: "~"),
                          "lastCopyDays": last.map { Int(Date().timeIntervalSince($0) / 86400) as Any } ?? NSNull()])
        case ("POST", "/api/copy-to-drive"):
            DispatchQueue.main.async { (NSApp.delegate as? AppDelegate)?.copyToDrive() }
            return .json(["ok": true])
        case ("POST", "/api/tick"):
            let obj = (try? JSONSerialization.jsonObject(with: req.body)) as? [String: Any]
            guard let id = obj?["id"] as? String else { return .error("Bad request") }
            let on = obj?["ticked"] as? Bool ?? true
            store.change { db in
                var t = Set(db.ticks ?? [])
                if on { t.insert(id) } else { t.remove(id) }
                db.ticks = Array(t).sorted()
            }
            return .json(["ok": true])
        case ("POST", "/api/update"):
            return updater.install()
        default: break
        }
        if req.method == "GET" && parts.first == "photo" && parts.count == 2 {
            let name = (parts[1].removingPercentEncoding ?? parts[1]) as NSString
            let ext = name.pathExtension.lowercased()
            let type = ["jpg": "image/jpeg", "jpeg": "image/jpeg", "png": "image/png", "heic": "image/heic"][ext] ?? "application/octet-stream"
            return file(store.photos.appendingPathComponent(name.lastPathComponent), type)
        }
        if parts.count >= 3 && parts[0] == "api" && parts[1] == "receipt" {
            if req.method == "POST" { return updateReceipt(parts[2], req.body) }
            if req.method == "DELETE" { return deleteReceipt(parts[2]) }
        }
        if parts.count >= 3 && parts[0] == "api" && parts[1] == "statement" {
            if req.method == "DELETE" {
                let original: String? = store.change { db in
                    let o = db.statements.first { $0.id == parts[2] }?.original
                    db.statements.removeAll { $0.id == parts[2] }
                    return o
                }
                if let o = original { store.keepDeleted(store.statementsDir.appendingPathComponent(o)) }
                return .json(["ok": true])
            }
            if req.method == "POST" && parts.count == 4 && parts[3] == "bank" {
                let obj = (try? JSONSerialization.jsonObject(with: req.body)) as? [String: Any]
                let bank = String(((obj?["bank"] as? String) ?? "").trimmed.prefix(40))
                if !bank.isEmpty {
                    store.change { db in for i in db.statements.indices where db.statements[i].id == parts[2] { db.statements[i].bank = bank } }
                }
                return .json(["ok": true])
            }
        }
        return .error("Not found", status: 404)
    }

    private func file(_ url: URL, _ type: String) -> Response {
        guard let data = try? Data(contentsOf: url) else { return .error("Not found", status: 404) }
        return Response(status: 200, type: type, body: data)
    }

    private func upload(_ req: Request) -> Response {
        let name = ((req.query["name"] ?? "file") as NSString).lastPathComponent
        let ext = (name as NSString).pathExtension.lowercased()
        do {
            if ext == "csv" || ext == "txt" || ext == "pdf" {
                let (bank, count) = try addStatement(store, filename: name, data: req.body)
                return .json(["kind": "statement", "bank": bank, "count": count])
            }
            if IMAGE_EXT.contains(ext) {
                return .json(["kind": "receipt", "id": try addReceipt(store, filename: name, data: req.body)])
            }
            return .error("\(name) isn't a photo or a CSV statement.")
        } catch let e as ImportError {
            return .error("\(name): \(e.message)")
        } catch {
            return .error("\(name): \(error.localizedDescription)")
        }
    }

    private func updateReceipt(_ id: String, _ body: Data) -> Response {
        guard let changes = (try? JSONSerialization.jsonObject(with: body)) as? [String: Any] else { return .error("Bad request") }
        let found: Bool = store.change { db in
            guard let i = db.receipts.firstIndex(where: { $0.id == id }) else { return false }
            var r = db.receipts[i]
            if let v = changes["merchant"] as? String { r.merchant = String(v.trimmed.prefix(60)) }
            if changes.keys.contains("total") {
                if let n = changes["total"] as? NSNumber { r.total = n.doubleValue }
                else { r.total = parseMoney(changes["total"] as? String).map(round2) }
            }
            if changes.keys.contains("date") { r.date = parseDate(changes["date"] as? String) }
            if let v = changes["binned"] as? Bool { r.binned = v }
            if let v = changes["cash"] as? Bool { r.cash = v }
            if changes.keys.contains("link") { r.link = changes["link"] as? String }
            db.receipts[i] = r
            return true
        }
        return found ? .json(["ok": true]) : .error("Not found", status: 404)
    }

    private func deleteReceipt(_ id: String) -> Response {
        store.change { $0.receipts.removeAll { $0.id == id } }
        if let files = try? FileManager.default.contentsOfDirectory(atPath: store.photos.path) {
            for f in files where f.hasPrefix(id) { store.keepDeleted(store.photos.appendingPathComponent(f)) }
        }
        return .json(["ok": true])
    }
}
