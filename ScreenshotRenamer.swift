import Cocoa
import Vision
import ServiceManagement

// MARK: - Types

enum OutFormat {
    case png
    case jpeg
    var ext: String { self == .png ? "png" : "jpg" }
    var label: String { self == .png ? "PNG" : "JPEG" }
}

struct SaveOptions {
    var name: String
    var format: OutFormat
    var quality: CGFloat      // 0.0 ... 1.0 (JPEG only)
    var maxWidth: Int?        // nil = keep full size
    var autoTrash: Bool       // move the saved file to Trash after a delay
}

// What the user chose in the rename window.
enum FinishAction {
    case save(SaveOptions)
    case keepOriginal(autoTrash: Bool)
    case discard
}

// How long before an auto-trash screenshot is moved to the Trash.
let autoTrashDelaySeconds: TimeInterval = 5 * 60

// MARK: - Helpers

func fileSize(_ url: URL) -> Int? {
    return (try? url.resourceValues(forKeys: [.fileSizeKey]))?.fileSize
}

func humanSize(_ bytes: Int) -> String {
    let f = ByteCountFormatter()
    f.allowedUnits = [.useKB, .useMB]
    f.countStyle = .file
    return f.string(fromByteCount: Int64(bytes))
}

func loadCGImage(_ url: URL) -> CGImage? {
    guard let src = CGImageSourceCreateWithURL(url as CFURL, nil) else { return nil }
    return CGImageSourceCreateImageAtIndex(src, 0, nil)
}

// Downscale so the width is at most maxWidth (keeps aspect ratio). No-op if already smaller.
func scaledCGImage(_ cg: CGImage, maxWidth: Int) -> CGImage {
    guard cg.width > maxWidth, maxWidth > 0 else { return cg }
    let scale = Double(maxWidth) / Double(cg.width)
    let w = maxWidth
    let h = max(1, Int((Double(cg.height) * scale).rounded()))
    let cs = CGColorSpaceCreateDeviceRGB()
    guard let ctx = CGContext(data: nil, width: w, height: h,
                              bitsPerComponent: 8, bytesPerRow: 0, space: cs,
                              bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue) else { return cg }
    ctx.interpolationQuality = .high
    ctx.draw(cg, in: CGRect(x: 0, y: 0, width: w, height: h))
    return ctx.makeImage() ?? cg
}

// JPEG has no transparency; flatten onto white so window shadows don't turn black.
func flattenOntoWhite(_ cg: CGImage) -> CGImage {
    let w = cg.width, h = cg.height
    let cs = CGColorSpaceCreateDeviceRGB()
    guard let ctx = CGContext(data: nil, width: w, height: h,
                              bitsPerComponent: 8, bytesPerRow: 0, space: cs,
                              bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue) else { return cg }
    ctx.setFillColor(CGColor(red: 1, green: 1, blue: 1, alpha: 1))
    ctx.fill(CGRect(x: 0, y: 0, width: w, height: h))
    ctx.draw(cg, in: CGRect(x: 0, y: 0, width: w, height: h))
    return ctx.makeImage() ?? cg
}

func encodeImage(_ cg: CGImage, format: OutFormat, quality: CGFloat) -> Data? {
    switch format {
    case .png:
        let rep = NSBitmapImageRep(cgImage: cg)
        return rep.representation(using: .png, properties: [:])
    case .jpeg:
        let rep = NSBitmapImageRep(cgImage: flattenOntoWhite(cg))
        return rep.representation(using: .jpeg, properties: [.compressionFactor: quality])
    }
}

// Full render pipeline: optional downscale, then encode.
func renderImage(_ source: CGImage, _ opt: SaveOptions) -> Data? {
    var img = source
    if let mw = opt.maxWidth { img = scaledCGImage(img, maxWidth: mw) }
    return encodeImage(img, format: opt.format, quality: opt.quality)
}

// MARK: - OCR name suggestion (on-device, offline)

// Tidy a recognized line into something usable as a file name.
func cleanSuggestion(_ raw: String) -> String {
    var t = raw.replacingOccurrences(of: "\n", with: " ")
    t = t.replacingOccurrences(of: "/", with: "-")
    t = t.replacingOccurrences(of: ":", with: "-")
    while t.contains("  ") { t = t.replacingOccurrences(of: "  ", with: " ") }
    // strip leading/trailing whitespace and decorative punctuation
    t = t.trimmingCharacters(in: CharacterSet(charactersIn: " \t-–—•·|>#*"))
    if t.count > 50 {
        // Truncate at a word boundary near 50 chars.
        let idx = t.index(t.startIndex, offsetBy: 50)
        var cut = String(t[..<idx])
        if let sp = cut.range(of: " ", options: .backwards) { cut = String(cut[..<sp.lowerBound]) }
        t = cut.trimmingCharacters(in: .whitespaces)
    }
    return t
}

// Read the most prominent text in the image and suggest a name. Runs off the main
// thread; the completion is called on an arbitrary queue.
func suggestName(from cg: CGImage, completion: @escaping (String?) -> Void) {
    let request = VNRecognizeTextRequest { req, _ in
        guard let observations = req.results as? [VNRecognizedTextObservation], !observations.isEmpty else {
            completion(nil); return
        }
        var bestScore: CGFloat = -1
        var bestText: String? = nil
        for o in observations {
            guard let cand = o.topCandidates(1).first else { continue }
            let raw = cand.string.trimmingCharacters(in: .whitespacesAndNewlines)
            let words = raw.split(separator: " ")
            if raw.count < 3 || raw.count > 60 { continue }   // skip stray chars & paragraphs
            if words.count > 8 { continue }                    // titles are short
            let letters = raw.filter { $0.isLetter }.count
            if letters < 2 { continue }                        // skip pure numbers/symbols
            let height = o.boundingBox.height                  // bigger text = more prominent
            let topness = o.boundingBox.origin.y               // 1.0 = top of the shot
            let conf = CGFloat(cand.confidence)
            let score = height * 3.0 + topness * 0.5 + conf * 0.2
            if score > bestScore {
                bestScore = score
                bestText = raw
            }
        }
        if let t = bestText.map(cleanSuggestion), !t.isEmpty {
            completion(t)
        } else {
            completion(nil)
        }
    }
    request.recognitionLevel = .accurate
    request.usesLanguageCorrection = true
    let handler = VNImageRequestHandler(cgImage: cg, options: [:])
    DispatchQueue.global(qos: .userInitiated).async {
        do { try handler.perform([request]) }
        catch { completion(nil) }
    }
}

// MARK: - Rename modal

final class RenameController: NSObject, NSWindowDelegate {
    let window: NSWindow
    private let field: NSTextField
    private let formatControl: NSSegmentedControl
    private let qualitySlider: NSSlider
    private let qualityValue: NSTextField
    private let qualityLabel: NSTextField
    private let resizePopup: NSPopUpButton
    private let autoTrashCheckbox: NSButton
    private let estimateLabel: NSTextField

    private let sourceCG: CGImage?
    private let originalBytes: Int
    private var estimateWork: DispatchWorkItem?

    private let onFinish: (FinishAction) -> Void
    private var decided = false

    // Resize popup index -> max width (nil = original)
    private let widthOptions: [Int?] = [nil, 2560, 1920, 1280]

    init(url: URL, onFinish: @escaping (FinishAction) -> Void) {
        self.onFinish = onFinish
        self.sourceCG = loadCGImage(url)
        self.originalBytes = fileSize(url) ?? 0

        let W: CGFloat = 460, H: CGFloat = 560
        let content = NSView(frame: NSRect(x: 0, y: 0, width: W, height: H))

        // Preview
        let imageView = NSImageView(frame: NSRect(x: 20, y: 294, width: 420, height: 250))
        imageView.imageScaling = .scaleProportionallyDown
        imageView.image = NSImage(contentsOf: url)
        imageView.wantsLayer = true
        imageView.layer?.borderColor = NSColor.separatorColor.cgColor
        imageView.layer?.borderWidth = 1
        imageView.layer?.cornerRadius = 6
        content.addSubview(imageView)

        // Title
        let title = NSTextField(labelWithString: "Name this screenshot")
        title.frame = NSRect(x: 20, y: 266, width: 420, height: 20)
        title.font = NSFont.systemFont(ofSize: 13, weight: .semibold)
        content.addSubview(title)

        // Name field
        let field = NSTextField(frame: NSRect(x: 20, y: 232, width: 420, height: 26))
        field.placeholderString = "e.g. Login screen bug"
        field.font = NSFont.systemFont(ofSize: 13)
        content.addSubview(field)
        self.field = field

        // Format row
        let formatLbl = NSTextField(labelWithString: "Format")
        formatLbl.frame = NSRect(x: 20, y: 200, width: 60, height: 20)
        formatLbl.font = NSFont.systemFont(ofSize: 12)
        formatLbl.textColor = .secondaryLabelColor
        content.addSubview(formatLbl)

        let seg = NSSegmentedControl(labels: ["PNG", "JPEG"], trackingMode: .selectOne, target: nil, action: nil)
        seg.frame = NSRect(x: 86, y: 196, width: 170, height: 26)
        seg.selectedSegment = 1   // default: JPEG
        content.addSubview(seg)
        self.formatControl = seg

        // Quality row
        let qLbl = NSTextField(labelWithString: "Quality")
        qLbl.frame = NSRect(x: 20, y: 166, width: 60, height: 20)
        qLbl.font = NSFont.systemFont(ofSize: 12)
        qLbl.textColor = .secondaryLabelColor
        content.addSubview(qLbl)
        self.qualityLabel = qLbl

        let slider = NSSlider(value: 80, minValue: 30, maxValue: 100, target: nil, action: nil)
        slider.frame = NSRect(x: 86, y: 164, width: 250, height: 24)
        content.addSubview(slider)
        self.qualitySlider = slider

        let qVal = NSTextField(labelWithString: "80%")
        qVal.frame = NSRect(x: 344, y: 166, width: 96, height: 20)
        qVal.font = NSFont.systemFont(ofSize: 12)
        qVal.textColor = .secondaryLabelColor
        content.addSubview(qVal)
        self.qualityValue = qVal

        // Resize row
        let rLbl = NSTextField(labelWithString: "Resize")
        rLbl.frame = NSRect(x: 20, y: 132, width: 60, height: 20)
        rLbl.font = NSFont.systemFont(ofSize: 12)
        rLbl.textColor = .secondaryLabelColor
        content.addSubview(rLbl)

        let popup = NSPopUpButton(frame: NSRect(x: 86, y: 128, width: 354, height: 26), pullsDown: false)
        popup.addItems(withTitles: [
            "Keep full size",
            "Max width 2560 px",
            "Max width 1920 px (recommended for web)",
            "Max width 1280 px"
        ])
        popup.selectItem(at: 3)   // default: Max width 1280 px
        content.addSubview(popup)
        self.resizePopup = popup

        // Auto-trash checkbox (on by default — most screenshots are throwaways)
        let autoTrash = NSButton(checkboxWithTitle: "Move to Trash after 5 min (for quick throwaways)", target: nil, action: nil)
        autoTrash.frame = NSRect(x: 20, y: 60, width: 420, height: 20)
        autoTrash.font = NSFont.systemFont(ofSize: 12)
        autoTrash.state = .on
        content.addSubview(autoTrash)
        self.autoTrashCheckbox = autoTrash

        // Estimate
        let est = NSTextField(labelWithString: "")
        est.frame = NSRect(x: 20, y: 94, width: 420, height: 20)
        est.font = NSFont.systemFont(ofSize: 12, weight: .medium)
        content.addSubview(est)
        self.estimateLabel = est

        // Buttons
        let saveButton = NSButton(title: "Save to Desktop", target: nil, action: nil)
        saveButton.frame = NSRect(x: 300, y: 18, width: 140, height: 32)
        saveButton.bezelStyle = .rounded
        saveButton.keyEquivalent = "\r"
        content.addSubview(saveButton)

        let skipButton = NSButton(title: "Keep original", target: nil, action: nil)
        skipButton.frame = NSRect(x: 160, y: 18, width: 130, height: 32)
        skipButton.bezelStyle = .rounded
        skipButton.keyEquivalent = "\u{1b}" // Esc
        content.addSubview(skipButton)

        // Cancel = "not the shot I wanted": bins it to the Trash without saving.
        let discardButton = NSButton(title: "Cancel", target: nil, action: nil)
        discardButton.frame = NSRect(x: 20, y: 18, width: 130, height: 32)
        discardButton.bezelStyle = .rounded
        discardButton.font = NSFont.systemFont(ofSize: 13, weight: .semibold)
        discardButton.bezelColor = .systemRed
        discardButton.attributedTitle = NSAttributedString(string: "Cancel", attributes: [
            .foregroundColor: NSColor.white,
            .font: NSFont.systemFont(ofSize: 13, weight: .semibold),
        ])
        if #available(macOS 11.0, *) { discardButton.hasDestructiveAction = true }
        discardButton.toolTip = "Not the shot you wanted? Moves it to the Trash without saving (⌘⌫)."
        discardButton.keyEquivalent = "\u{8}"                 // Delete/Backspace…
        discardButton.keyEquivalentModifierMask = .command    // …with ⌘ = move to Trash
        content.addSubview(discardButton)

        // Window
        let win = NSWindow(contentRect: content.frame,
                           styleMask: [.titled, .closable],
                           backing: .buffered,
                           defer: false)
        win.contentView = content
        win.title = "Rename Screenshot"
        win.isReleasedWhenClosed = false
        win.level = .floating
        // Always show on the Space the user is currently looking at (and over
        // full-screen apps), so multi-desktop users actually see the prompt.
        win.collectionBehavior = [.moveToActiveSpace, .fullScreenAuxiliary]
        win.center()
        self.window = win

        super.init()

        saveButton.target = self;    saveButton.action = #selector(saveTapped)
        skipButton.target = self;    skipButton.action = #selector(skipTapped)
        discardButton.target = self; discardButton.action = #selector(discardTapped)
        seg.target = self;           seg.action = #selector(optionChanged)
        slider.target = self;        slider.action = #selector(optionChanged)
        popup.target = self;         popup.action = #selector(optionChanged)
        win.delegate = self

        updateQualityEnabled()
    }

    func show() {
        window.makeKeyAndOrderFront(nil)
        window.makeFirstResponder(field)
        scheduleEstimate()
        runOCRSuggestion()
    }

    // Read text from the screenshot and pre-fill the name box (only if the user
    // hasn't started typing). The suggestion is pre-selected so a keystroke replaces
    // it and Return accepts it.
    private func runOCRSuggestion() {
        guard field.stringValue.isEmpty, let cg = sourceCG else { return }
        field.placeholderString = "Reading text…"
        suggestName(from: cg) { [weak self] name in
            DispatchQueue.main.async {
                guard let self = self else { return }
                self.field.placeholderString = "e.g. Login screen bug"
                guard let name = name, !name.isEmpty, self.field.stringValue.isEmpty else { return }
                self.field.stringValue = name
                if let editor = self.field.currentEditor() {
                    editor.selectedRange = NSRange(location: 0, length: (name as NSString).length)
                }
            }
        }
    }

    private var autoTrashOn: Bool { autoTrashCheckbox.state == .on }

    private func currentOptions() -> SaveOptions {
        let fmt: OutFormat = formatControl.selectedSegment == 1 ? .jpeg : .png
        let q = CGFloat(qualitySlider.doubleValue / 100.0)
        let mw = widthOptions[min(max(resizePopup.indexOfSelectedItem, 0), widthOptions.count - 1)]
        let name = field.stringValue.trimmingCharacters(in: .whitespacesAndNewlines)
        return SaveOptions(name: name, format: fmt, quality: q, maxWidth: mw, autoTrash: autoTrashOn)
    }

    private func updateQualityEnabled() {
        let isJPEG = formatControl.selectedSegment == 1
        qualitySlider.isEnabled = isJPEG
        if isJPEG {
            let pct = Int(qualitySlider.doubleValue.rounded())
            qualityValue.stringValue = "\(pct)%"
            qualityLabel.textColor = .secondaryLabelColor
            qualityValue.textColor = .secondaryLabelColor
        } else {
            qualityValue.stringValue = "lossless"
            qualityLabel.textColor = .tertiaryLabelColor
            qualityValue.textColor = .tertiaryLabelColor
        }
    }

    @objc private func optionChanged() {
        updateQualityEnabled()
        scheduleEstimate()
    }

    private func scheduleEstimate() {
        estimateWork?.cancel()
        guard let cg = sourceCG else {
            estimateLabel.stringValue = originalBytes > 0 ? "Original \(humanSize(originalBytes))" : ""
            return
        }
        estimateLabel.textColor = .secondaryLabelColor
        estimateLabel.stringValue = "Calculating…"
        let opt = currentOptions()
        let orig = originalBytes
        let work = DispatchWorkItem { [weak self] in
            let data = renderImage(cg, opt)
            DispatchQueue.main.async {
                guard let self = self else { return }
                guard let d = data else {
                    self.estimateLabel.stringValue = orig > 0 ? "Original \(humanSize(orig))" : ""
                    return
                }
                let newSize = d.count
                var text = "≈ \(humanSize(newSize)) as \(opt.format.label)"
                if orig > 0 {
                    let pct = Int((Double(newSize) / Double(orig) * 100).rounded())
                    text += "   ·   original \(humanSize(orig)) (\(pct)% of original)"
                    self.estimateLabel.textColor = newSize < orig ? .systemGreen : .secondaryLabelColor
                }
                self.estimateLabel.stringValue = text
            }
        }
        estimateWork = work
        DispatchQueue.global(qos: .userInitiated).asyncAfter(deadline: .now() + 0.12, execute: work)
    }

    @objc private func saveTapped() {
        guard !decided else { return }
        decided = true
        estimateWork?.cancel()
        let opt = currentOptions()
        window.orderOut(nil)
        onFinish(.save(opt))
    }

    @objc private func skipTapped() {
        guard !decided else { return }
        decided = true
        estimateWork?.cancel()
        window.orderOut(nil)
        onFinish(.keepOriginal(autoTrash: autoTrashOn))
    }

    @objc private func discardTapped() {
        guard !decided else { return }
        decided = true
        estimateWork?.cancel()
        window.orderOut(nil)
        onFinish(.discard)
    }

    func windowShouldClose(_ sender: NSWindow) -> Bool {
        if !decided {
            decided = true
            estimateWork?.cancel()
            // Closing the window is the safe choice: keep the original, never discard.
            onFinish(.keepOriginal(autoTrash: autoTrashOn))
        }
        return true
    }
}

// MARK: - App delegate

final class AppDelegate: NSObject, NSApplicationDelegate {
    private let fm = FileManager.default
    private let inboxURL: URL
    private let desktopURL: URL
    private var statusItem: NSStatusItem?
    private var known = Set<String>()
    private var source: DispatchSourceFileSystemObject?
    private var dirFD: Int32 = -1
    private var queue: [URL] = []
    private var controller: RenameController?
    private var presenting = false

    override init() {
        let appSup = fm.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
        inboxURL = appSup.appendingPathComponent("ScreenshotRenamer/Inbox", isDirectory: true)
        desktopURL = fm.urls(for: .desktopDirectory, in: .userDomainMask)[0]
        super.init()
    }

    func applicationDidFinishLaunching(_ notification: Notification) {
        // If another copy is already running (e.g. launched twice at login), bow out
        // so we don't get two rename windows per screenshot.
        if let bid = Bundle.main.bundleIdentifier,
           NSRunningApplication.runningApplications(withBundleIdentifier: bid)
               .contains(where: { $0.processIdentifier != getpid() }) {
            NSApp.terminate(nil)
            return
        }
        enableLoginItemOnFirstRun()
        try? fm.createDirectory(at: inboxURL, withIntermediateDirectories: true, attributes: nil)
        setupMenu()
        setScreenshotLocation(inboxURL.path)
        seedKnown()
        startWatching()
    }

    // Menu bar

    private func setupMenu() {
        let item = NSStatusBar.system.statusItem(withLength: NSStatusItem.variableLength)
        if let img = NSImage(systemSymbolName: "camera.viewfinder", accessibilityDescription: "Screenshot Renamer") {
            img.isTemplate = true
            item.button?.image = img
        } else {
            item.button?.title = "📸"
        }
        let menu = NSMenu()
        let header = NSMenuItem(title: "Screenshot Renamer — running", action: nil, keyEquivalent: "")
        header.isEnabled = false
        menu.addItem(header)
        menu.addItem(.separator())
        menu.addItem(withTitle: "Open Inbox Folder", action: #selector(openInbox), keyEquivalent: "")
        menu.addItem(withTitle: "Restore Default Screenshot Folder", action: #selector(restoreDefault), keyEquivalent: "")
        menu.addItem(.separator())
        if #available(macOS 13.0, *) {
            let login = NSMenuItem(title: "Start at Login", action: #selector(toggleLoginItem), keyEquivalent: "")
            login.state = SMAppService.mainApp.status == .enabled ? .on : .off
            menu.addItem(login)
            self.loginMenuItem = login
            menu.addItem(.separator())
        }
        menu.addItem(withTitle: "Quit", action: #selector(quitApp), keyEquivalent: "q")
        for mi in menu.items { if mi.action != nil { mi.target = self } }
        item.menu = menu
        self.statusItem = item
    }

    @objc private func openInbox() { NSWorkspace.shared.open(inboxURL) }

    @objc private func restoreDefault() {
        runProcess("/usr/bin/defaults", ["delete", "com.apple.screencapture", "location"])
        // Bring back the floating thumbnail we turned off (see setScreenshotLocation).
        runProcess("/usr/bin/defaults", ["delete", "com.apple.screencapture", "show-thumbnail"])
        runProcess("/usr/bin/killall", ["SystemUIServer"])
        let a = NSAlert()
        a.messageText = "Screenshots restored to the Desktop"
        a.informativeText = "New screenshots will save straight to the Desktop again. Quit Screenshot Renamer if you no longer want the rename prompt."
        a.runModal()
    }

    @objc private func quitApp() { NSApp.terminate(nil) }

    // Start at login (macOS 13+, via SMAppService). Turned on automatically the first
    // time the app runs; after that the menu toggle is the source of truth.

    private var loginMenuItem: NSMenuItem?
    private let loginSetupKey = "didSetUpLoginItem"

    private func enableLoginItemOnFirstRun() {
        guard #available(macOS 13.0, *) else { return }
        let d = UserDefaults.standard
        guard !d.bool(forKey: loginSetupKey) else { return }
        d.set(true, forKey: loginSetupKey)
        if SMAppService.mainApp.status != .enabled { try? SMAppService.mainApp.register() }
    }

    @objc private func toggleLoginItem() {
        guard #available(macOS 13.0, *) else { return }
        let svc = SMAppService.mainApp
        do {
            if svc.status == .enabled { try svc.unregister() } else { try svc.register() }
        } catch {
            let a = NSAlert()
            a.messageText = "Couldn't change Start at Login"
            a.informativeText = "\(error.localizedDescription)\n\nYou can also add it in System Settings → General → Login Items."
            a.runModal()
        }
        if svc.status == .requiresApproval { SMAppService.openSystemSettingsLoginItems() }
        loginMenuItem?.state = svc.status == .enabled ? .on : .off
    }

    // Screenshot location

    private func setScreenshotLocation(_ path: String) {
        runProcess("/usr/bin/defaults", ["write", "com.apple.screencapture", "location", path])
        // While the floating thumbnail is showing, macOS holds the file back for ~5 s, so
        // the rename window couldn't appear until then. Turning it off makes it instant.
        runProcess("/usr/bin/defaults", ["write", "com.apple.screencapture", "show-thumbnail", "-bool", "false"])
        runProcess("/usr/bin/killall", ["SystemUIServer"])
    }

    @discardableResult
    private func runProcess(_ launchPath: String, _ args: [String]) -> Int32 {
        let p = Process()
        p.launchPath = launchPath
        p.arguments = args
        do { try p.run(); p.waitUntilExit(); return p.terminationStatus }
        catch { return -1 }
    }

    // Watching

    private func seedKnown() {
        if let items = try? fm.contentsOfDirectory(at: inboxURL, includingPropertiesForKeys: nil) {
            for u in items { known.insert(u.lastPathComponent) }
        }
    }

    private func startWatching() {
        dirFD = open(inboxURL.path, O_EVTONLY)
        guard dirFD >= 0 else {
            NSLog("ScreenshotRenamer: could not open inbox for watching")
            return
        }
        let src = DispatchSource.makeFileSystemObjectSource(
            fileDescriptor: dirFD,
            eventMask: [.write],
            queue: DispatchQueue.main)
        src.setEventHandler { [weak self] in self?.scan() }
        src.setCancelHandler { [weak self] in
            if let fd = self?.dirFD, fd >= 0 { close(fd) }
        }
        src.resume()
        self.source = src
    }

    private func scan() {
        guard let items = try? fm.contentsOfDirectory(at: inboxURL, includingPropertiesForKeys: nil) else { return }
        for url in items {
            let name = url.lastPathComponent
            if name.hasPrefix(".") { continue }
            if url.pathExtension.lowercased() != "png" { continue }
            if known.contains(name) { continue }
            known.insert(name)
            waitUntilStable(url) { [weak self] in self?.enqueue(url) }
        }
    }

    // Wait until the file stops growing (screenshot fully written)
    private func waitUntilStable(_ url: URL, attempts: Int = 0, completion: @escaping () -> Void) {
        let first = fileSize(url)
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.1) { [weak self] in
            guard let self = self else { return }
            guard self.fm.fileExists(atPath: url.path) else { return }
            let second = fileSize(url)
            if let a = first, let b = second, a == b, a > 0 {
                completion()
            } else if attempts < 150 {
                self.waitUntilStable(url, attempts: attempts + 1, completion: completion)
            }
        }
    }

    private func enqueue(_ url: URL) {
        queue.append(url)
        presentNext()
    }

    private func presentNext() {
        guard !presenting, !queue.isEmpty else { return }
        presenting = true
        let url = queue.removeFirst()
        let c = RenameController(
            url: url,
            onFinish: { [weak self] action in self?.finish(url: url, action: action) })
        self.controller = c
        NSApp.activate(ignoringOtherApps: true)
        c.show()
    }

    // Build a non-colliding destination on the Desktop for the given stem + extension.
    private func uniqueDesktopURL(stem: String, ext: String) -> URL {
        var dest = desktopURL.appendingPathComponent("\(stem).\(ext)")
        var i = 2
        while fm.fileExists(atPath: dest.path) {
            dest = desktopURL.appendingPathComponent("\(stem) \(i).\(ext)")
            i += 1
        }
        return dest
    }

    private func cleanStem(_ raw: String, fallbackFrom url: URL) -> String {
        var stem = raw
            .replacingOccurrences(of: "/", with: "-")
            .replacingOccurrences(of: ":", with: "-")
            .trimmingCharacters(in: .whitespacesAndNewlines)
        for e in ["png", "jpg", "jpeg"] {
            if stem.lowercased().hasSuffix(".\(e)") { stem = String(stem.dropLast(e.count + 1)) }
        }
        if stem.isEmpty { stem = url.deletingPathExtension().lastPathComponent }
        if stem.isEmpty { stem = "Screenshot" }
        return stem
    }

    // Move a file to the user's Trash (recoverable). Falls back to removal only if that fails.
    private func moveToTrash(_ url: URL) {
        do { try fm.trashItem(at: url, resultingItemURL: nil) }
        catch { try? fm.removeItem(at: url) }
    }

    // After a delay, move the saved file to the Trash — but only if it's still sitting
    // exactly where we saved it (if the user moved or renamed it, it's spared).
    private func scheduleAutoTrash(_ dest: URL) {
        DispatchQueue.main.asyncAfter(deadline: .now() + autoTrashDelaySeconds) { [weak self] in
            guard let self = self else { return }
            guard self.fm.fileExists(atPath: dest.path) else { return }
            try? self.fm.trashItem(at: dest, resultingItemURL: nil)
        }
    }

    private func finish(url: URL, action: FinishAction) {
        defer {
            controller = nil
            presenting = false
            known.remove(url.lastPathComponent)
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.2) { [weak self] in self?.presentNext() }
        }

        switch action {
        case .discard:
            // Bin the mis-grab without saving. Goes to the Trash so it's recoverable.
            moveToTrash(url)

        case .keepOriginal(let autoTrash):
            let stem = url.deletingPathExtension().lastPathComponent
            let dest = uniqueDesktopURL(stem: stem.isEmpty ? "Screenshot" : stem, ext: "png")
            moveOrCopy(from: url, to: dest)
            if autoTrash { scheduleAutoTrash(dest) }

        case .save(let options):
            let stem = cleanStem(options.name, fallbackFrom: url)
            let dest = uniqueDesktopURL(stem: stem, ext: options.format.ext)
            var savedTo: URL?

            // Re-encode with the chosen format / quality / size, unless it's a plain
            // full-size PNG (then just move the original — no re-encode needed).
            let isPlainPNG = options.format == .png && options.maxWidth == nil
            if isPlainPNG {
                moveOrCopy(from: url, to: dest)
                savedTo = dest
            } else if let cg = loadCGImage(url), let data = renderImage(cg, options) {
                do {
                    try data.write(to: dest)
                    try? fm.removeItem(at: url)
                    savedTo = dest
                } catch {
                    // If writing the encoded file fails, fall back to the original.
                    let fallback = uniqueDesktopURL(stem: stem, ext: "png")
                    moveOrCopy(from: url, to: fallback)
                    savedTo = fallback
                }
            } else {
                let fallback = uniqueDesktopURL(stem: stem, ext: "png")
                moveOrCopy(from: url, to: fallback)
                savedTo = fallback
            }

            if options.autoTrash, let saved = savedTo { scheduleAutoTrash(saved) }
        }
    }

    private func moveOrCopy(from url: URL, to dest: URL) {
        do {
            try fm.moveItem(at: url, to: dest)
        } catch {
            try? fm.copyItem(at: url, to: dest)
            try? fm.removeItem(at: url)
        }
    }
}

// MARK: - Main

let app = NSApplication.shared
let delegate = AppDelegate()
app.delegate = delegate
app.setActivationPolicy(.accessory) // no dock icon; menu-bar only
app.run()
