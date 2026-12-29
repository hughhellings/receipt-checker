# Receipt Checker

A simple Mac app that checks your receipts against your bank statements, so you know the paper is safe to throw away.

1. Download your monthly statements (PDF or CSV) from online banking. Amex, Santander, MBNA, First Direct, Nationwide and most other UK banks and cards work.
2. Take photos of your receipts.
3. Drag the statements and photos into the app.

Every receipt then shows as one of:

- **Verified.** The charge on your statement matches the receipt. Throw the paper away. The photo is kept in **Verified**.

The **Statements** section works like ticking off a paper statement. Each statement shows how many charges are left. Charges tick themselves when a receipt matches, and you can tick any charge by hand.
- **Doesn't match.** You were charged a different amount from the receipt, for example £8.85 charged when the receipt says £6.85.
- **Not found.** There's no matching charge. Maybe it was paid in cash or with another card.
- **Waiting.** Your statements don't cover that date yet.

**It's private.** Receipts are read by your Mac's built-in text recognition. Nothing is uploaded anywhere, and there's no account or bank login.

## Where your things are saved

Everything is saved on your Mac in a **Receipt Checker** folder in your home folder. Click *Receipt Checker folder* at the bottom of the app's sidebar to open it.

- **Receipt Checker Records.md** is a readable record of every statement, with ✓ for each charge that's ticked off, plus your verified receipts and anything that needs checking. It updates itself.
- **Receipt photos** holds every receipt photo, sorted by month and named by date, shop and amount.
- **Statements** holds the statement files you added.
- **Backups** holds an automatic copy of everything for each day you use the app. The last 90 days are kept.

Deleted receipts aren't erased. They're kept in *App data/deleted*. Updating the app never touches your folder.

**For a spare copy,** plug in a USB stick and click **Copy to USB stick** in the sidebar (or *File → Copy Everything to a USB Stick or Drive…*). The app reminds you if you haven't made a copy for a month. Time Machine backs up the folder too, if you use it.

## Install

Open **Terminal** (press ⌘ Space, type *Terminal*, press Return), paste this line and press Return:

```bash
curl -fsSL https://raw.githubusercontent.com/hughhellings/receipt-checker/main/install.sh | bash
```

That puts **Receipt Checker** in Applications and opens it. Drag it to the Dock to keep it handy.

<details>
<summary>Or download it by hand</summary>

1. Download **ReceiptChecker.zip** from the [latest release](https://github.com/hughhellings/receipt-checker/releases/latest).
2. Double-click the zip, then drag **Receipt Checker** into Applications.
3. The first time you open it, macOS will say it can't check the app (it isn't from the App Store). Open **System Settings → Privacy & Security**, scroll down and click **Open Anyway**.
</details>

## Updates

The app checks for new versions by itself. When one is ready, a banner appears with an **Update now** button. Click it and the app updates and reopens. Your receipts are kept.

Works on macOS 12 (Monterey) or newer, on Intel and Apple Silicon Macs.

---

## For developers

Everything is plain Swift with no dependencies:

- `Sources/Engine.swift` covers reading statements, receipt text recognition (Apple Vision) and matching.
- `Sources/Server.swift` is a small local web server on 127.0.0.1 for the app's window.
- `Sources/Updater.swift` handles self-updating from GitHub releases.
- `Resources/web/index.html` is the interface.

Build with `./build.sh`, which writes `build/Receipt Checker.app` and `build/ReceiptChecker.zip`.

**To ship a fix:** bump `VERSION`, run `./build.sh`, then:

```bash
gh release create v$(cat VERSION) build/ReceiptChecker.zip --title "v$(cat VERSION)" --notes "What changed"
```

The installed app sees the new release and offers the update.

The release zip must be named `ReceiptChecker.zip`, because the install script and updater look for it.
