// Receipt Checker: the Mac app window.

import AppKit
import WebKit

final class AppDelegate: NSObject, NSApplicationDelegate, WKUIDelegate, WKNavigationDelegate, NSWindowDelegate {
    var window: NSWindow!
    var web: WKWebView!
    var server: HTTPServer!
    var app: App!

    func applicationDidFinishLaunching(_ note: Notification) {
        // Her files live in a visible folder in her home folder: ~/Receipt Checker
        let env = ProcessInfo.processInfo.environment["RECEIPT_CHECKER_DATA"]
        let dataDir = env.map { URL(fileURLWithPath: $0) }
            ?? FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent("Receipt Checker")
        let webDir = Bundle.main.resourceURL!.appendingPathComponent("web")
        let store = Store(dir: dataDir)
        let support = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
        if let old = ProcessInfo.processInfo.environment["RECEIPT_CHECKER_OLD_DATA"] {
            migrateOldData(from: URL(fileURLWithPath: old), to: store)          // for testing the move
        } else if env == nil {
            migrateOldData(from: support.appendingPathComponent("Receipt Checker"), to: store)
        }
        app = App(store: store, webDir: webDir, updater: Updater())

        buildMenu()
        buildWindow()

        server = HTTPServer { [unowned self] req in self.app.handle(req) }
        do {
            try server.start { [weak self] port in
                self?.web.load(URLRequest(url: URL(string: "http://127.0.0.1:\(port)/")!))
            }
        } catch {
            let a = NSAlert(); a.messageText = "Receipt Checker couldn't start"; a.informativeText = error.localizedDescription
            a.runModal(); NSApp.terminate(nil)
        }
    }

    func applicationShouldTerminateAfterLastWindowClosed(_ sender: NSApplication) -> Bool { true }

    func buildWindow() {
        let cfg = WKWebViewConfiguration()
        cfg.websiteDataStore = .nonPersistent()
        web = WKWebView(frame: .zero, configuration: cfg)
        web.uiDelegate = self
        web.navigationDelegate = self
        web.allowsBackForwardNavigationGestures = false
        web.setValue(false, forKey: "drawsBackground")

        window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 1120, height: 780),
                          styleMask: [.titled, .closable, .miniaturizable, .resizable, .fullSizeContentView],
                          backing: .buffered, defer: false)
        window.title = "Receipt Checker"
        window.titlebarAppearsTransparent = true
        window.titleVisibility = .hidden
        window.backgroundColor = NSColor(red: 0.988, green: 0.988, blue: 0.988, alpha: 1)
        window.minSize = NSSize(width: 720, height: 520)
        window.contentView = web
        window.delegate = self
        window.setFrameAutosaveName("ReceiptCheckerMain")
        if !window.setFrameUsingName("ReceiptCheckerMain") { window.center() }
        window.makeKeyAndOrderFront(nil)
        NSApp.activate(ignoringOtherApps: true)
    }

    func buildMenu() {
        let main = NSMenu()
        let appItem = NSMenuItem(); main.addItem(appItem)
        let appMenu = NSMenu()
        appMenu.addItem(withTitle: "About Receipt Checker", action: #selector(NSApplication.orderFrontStandardAboutPanel(_:)), keyEquivalent: "")
        appMenu.addItem(.separator())
        appMenu.addItem(withTitle: "Show My Receipt Checker Folder", action: #selector(showData), keyEquivalent: "")
        appMenu.addItem(.separator())
        appMenu.addItem(withTitle: "Hide Receipt Checker", action: #selector(NSApplication.hide(_:)), keyEquivalent: "h")
        appMenu.addItem(withTitle: "Quit Receipt Checker", action: #selector(NSApplication.terminate(_:)), keyEquivalent: "q")
        appItem.submenu = appMenu

        let fileItem = NSMenuItem(); main.addItem(fileItem)
        let fileMenu = NSMenu(title: "File")
        fileMenu.addItem(withTitle: "Add Receipts or Statements…", action: #selector(chooseFiles), keyEquivalent: "o")
        fileMenu.addItem(.separator())
        fileMenu.addItem(withTitle: "Show My Receipt Checker Folder", action: #selector(showData), keyEquivalent: "")
        fileMenu.addItem(withTitle: "Copy Everything to a USB Stick or Drive…", action: #selector(copyToDrive), keyEquivalent: "")
        fileMenu.addItem(.separator())
        fileMenu.addItem(withTitle: "Close Window", action: #selector(NSWindow.performClose(_:)), keyEquivalent: "w")
        fileItem.submenu = fileMenu

        let editItem = NSMenuItem(); main.addItem(editItem)
        let edit = NSMenu(title: "Edit")
        edit.addItem(withTitle: "Undo", action: Selector(("undo:")), keyEquivalent: "z")
        edit.addItem(withTitle: "Redo", action: Selector(("redo:")), keyEquivalent: "Z")
        edit.addItem(.separator())
        edit.addItem(withTitle: "Cut", action: #selector(NSText.cut(_:)), keyEquivalent: "x")
        edit.addItem(withTitle: "Copy", action: #selector(NSText.copy(_:)), keyEquivalent: "c")
        edit.addItem(withTitle: "Paste", action: #selector(NSText.paste(_:)), keyEquivalent: "v")
        edit.addItem(withTitle: "Select All", action: #selector(NSText.selectAll(_:)), keyEquivalent: "a")
        editItem.submenu = edit

        let viewItem = NSMenuItem(); main.addItem(viewItem)
        let view = NSMenu(title: "View")
        view.addItem(withTitle: "Reload", action: #selector(reload), keyEquivalent: "r")
        view.addItem(withTitle: "Bigger Text", action: #selector(zoomIn), keyEquivalent: "+")
        view.addItem(withTitle: "Smaller Text", action: #selector(zoomOut), keyEquivalent: "-")
        view.addItem(withTitle: "Normal Text Size", action: #selector(zoomReset), keyEquivalent: "0")
        viewItem.submenu = view

        let winItem = NSMenuItem(); main.addItem(winItem)
        let win = NSMenu(title: "Window")
        win.addItem(withTitle: "Minimise", action: #selector(NSWindow.performMiniaturize(_:)), keyEquivalent: "m")
        win.addItem(withTitle: "Zoom", action: #selector(NSWindow.performZoom(_:)), keyEquivalent: "")
        winItem.submenu = win
        NSApp.windowsMenu = win

        NSApp.mainMenu = main
    }

    @objc func showData() { NSWorkspace.shared.activateFileViewerSelecting([app.store.dir]) }
    @objc func copyToDriveFromPage() { copyToDrive() }
    @objc func reload() { web.reload() }

    /// Copies the whole Receipt Checker folder onto a USB stick or external drive she picks.
    @objc func copyToDrive() {
        let panel = NSOpenPanel()
        panel.canChooseDirectories = true; panel.canChooseFiles = false; panel.canCreateDirectories = true
        panel.prompt = "Copy Here"
        panel.message = "Choose your USB stick or drive (or a folder on it). A dated copy of everything will be put there."
        if let vols = try? FileManager.default.contentsOfDirectory(at: URL(fileURLWithPath: "/Volumes"), includingPropertiesForKeys: nil),
           let usb = vols.first(where: { $0.lastPathComponent != "Macintosh HD" }) { panel.directoryURL = usb }
        panel.beginSheetModal(for: window) { [weak self] r in
            guard r == .OK, let dest = panel.url, let self = self else { return }
            let f = DateFormatter(); f.dateFormat = "yyyy-MM-dd HH.mm"
            let target = dest.appendingPathComponent("Receipt Checker copy \(f.string(from: Date()))")
            DispatchQueue.global().async {
                var err: Error?
                do { try FileManager.default.copyItem(at: self.app.store.dir, to: target) } catch { err = error }
                DispatchQueue.main.async {
                    let a = NSAlert()
                    if let e = err {
                        a.messageText = "The copy didn't work"
                        a.informativeText = "\(e.localizedDescription)\n\nCheck the USB stick is plugged in and has space, then try again."
                    } else {
                        a.messageText = "All copied ✓"
                        a.informativeText = "Everything is safely copied to \"\(target.lastPathComponent)\" on \(dest.lastPathComponent)."
                        UserDefaults.standard.set(Date(), forKey: "lastDriveCopy")
                    }
                    a.beginSheetModal(for: self.window, completionHandler: nil)
                }
            }
        }
    }
    @objc func chooseFiles() { web.evaluateJavaScript("document.getElementById('picker').click()") }
    @objc func zoomIn() { web.pageZoom = min(web.pageZoom + 0.1, 2.0) }
    @objc func zoomOut() { web.pageZoom = max(web.pageZoom - 0.1, 0.7) }
    @objc func zoomReset() { web.pageZoom = 1.0 }

    // MARK: web view needs these for file choosing, confirm() and prompt() to work

    func webView(_ webView: WKWebView, runOpenPanelWith parameters: WKOpenPanelParameters, initiatedByFrame frame: WKFrameInfo,
                 completionHandler: @escaping ([URL]?) -> Void) {
        let panel = NSOpenPanel()
        panel.allowsMultipleSelection = parameters.allowsMultipleSelection
        panel.canChooseDirectories = false
        panel.message = "Choose receipt photos or statements (PDF or CSV)"
        panel.beginSheetModal(for: window) { r in completionHandler(r == .OK ? panel.urls : nil) }
    }

    func webView(_ webView: WKWebView, runJavaScriptAlertPanelWithMessage message: String, initiatedByFrame frame: WKFrameInfo,
                 completionHandler: @escaping () -> Void) {
        let a = NSAlert(); a.messageText = message
        a.beginSheetModal(for: window) { _ in completionHandler() }
    }

    func webView(_ webView: WKWebView, runJavaScriptConfirmPanelWithMessage message: String, initiatedByFrame frame: WKFrameInfo,
                 completionHandler: @escaping (Bool) -> Void) {
        let a = NSAlert(); a.messageText = message
        a.addButton(withTitle: "OK"); a.addButton(withTitle: "Cancel")
        a.beginSheetModal(for: window) { r in completionHandler(r == .alertFirstButtonReturn) }
    }

    func webView(_ webView: WKWebView, runJavaScriptTextInputPanelWithPrompt prompt: String, defaultText: String?,
                 initiatedByFrame frame: WKFrameInfo, completionHandler: @escaping (String?) -> Void) {
        let a = NSAlert(); a.messageText = prompt
        let field = NSTextField(frame: NSRect(x: 0, y: 0, width: 260, height: 24))
        field.stringValue = defaultText ?? ""
        a.accessoryView = field
        a.addButton(withTitle: "OK"); a.addButton(withTitle: "Cancel")
        a.window.initialFirstResponder = field
        a.beginSheetModal(for: window) { r in completionHandler(r == .alertFirstButtonReturn ? field.stringValue : nil) }
    }

    // Links to websites (like GitHub) open in her normal browser, not inside the app.
    func webView(_ webView: WKWebView, decidePolicyFor action: WKNavigationAction, decisionHandler: @escaping (WKNavigationActionPolicy) -> Void) {
        if let url = action.request.url, url.host != "127.0.0.1", ["http", "https"].contains(url.scheme ?? "") {
            NSWorkspace.shared.open(url); decisionHandler(.cancel); return
        }
        if action.request.url?.isFileURL == true { decisionHandler(.cancel); return }   // a file dropped outside the drop box
        decisionHandler(.allow)
    }
}

let application = NSApplication.shared
let delegate = AppDelegate()
application.delegate = delegate
application.setActivationPolicy(.regular)
application.run()
