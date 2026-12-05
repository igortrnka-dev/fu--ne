// FU—NE for macOS: a native Mac app around https://www.fu-ne.app (AppKit + WebKit).
// Sidebar with the app's sections, a unified toolbar, loading progress, an offline screen,
// Find, zoom, print, several windows, macOS notifications and a Dock badge from the page,
// sign-in / payment flows (Stripe, Instagram) in a sheet, a built-in browser panel for every
// other site (browser-panel.swift) and a check for new versions. Ad-hoc signed by build.sh.
// The login lives in WebKit's persistent store, so it stays after quitting.
import AppKit
import Network
import UserNotifications
import WebKit

// MARK: - Brand and sections

let accent = NSColor(srgbRed: 0x26 / 255, green: 0xB2 / 255, blue: 0x65 / 255, alpha: 1)
let ink = NSColor(srgbRed: 0x16 / 255, green: 0x17 / 255, blue: 0x19 / 255, alpha: 1)
let site = URL(string: "https://www.fu-ne.app")!

struct Section {
    let title: String
    let path: String
    let symbol: String
}

/// The first five are Cmd+1–5 and the toolbar's quick jumps.
let mainSections: [Section] = [
    Section(title: "Prehľad", path: "/app", symbol: "house"),
    Section(title: "AI modelky", path: "/app/models", symbol: "person.2"),
    Section(title: "Obsah", path: "/app/content", symbol: "photo.on.rectangle.angled"),
    Section(title: "Instagram", path: "/app/instagram", symbol: "camera"),
    Section(title: "Asistent", path: "/app/assistant", symbol: "sparkles"),
]
let moreSections: [Section] = [
    Section(title: "Chat s fanúšikmi", path: "/app/chat", symbol: "bubble.left.and.bubble.right"),
    Section(title: "FaceUp", path: "/app/faceup", symbol: "face.smiling"),
    Section(title: "Video editor", path: "/app/video-editor", symbol: "film"),
    Section(title: "Pamäť a rutiny", path: "/app/assistant/routines", symbol: "clock.arrow.circlepath"),
]
let accountSections: [Section] = [
    Section(title: "Nastavenia", path: "/app/settings", symbol: "gearshape"),
    Section(title: "Predplatné", path: "/app/billing", symbol: "creditcard"),
]
let allSections = mainSections + moreSections + accountSections
func url(_ s: Section) -> URL { URL(string: s.path, relativeTo: site)!.absoluteURL }

func isOwn(_ url: URL?) -> Bool {
    guard let host = url?.host?.lowercased() else { return false }
    return host == "fu-ne.app" || host.hasSuffix(".fu-ne.app")
}

/// Sign-in and payment pages that come back to FU—NE: they open in a sheet, not in the browser.
/// Instagram and Facebook only for their sign-in (OAuth) pages; the rest of them opens in the browser panel.
func isFlow(_ url: URL?) -> Bool {
    guard let url, let host = url.host?.lowercased() else { return false }
    if ["checkout.stripe.com", "billing.stripe.com", "connect.stripe.com", "accounts.google.com", "appleid.apple.com", "api.instagram.com"].contains(host) { return true }
    if ["instagram.com", "www.instagram.com", "facebook.com", "www.facebook.com", "m.facebook.com"].contains(host) {
        let p = url.path.lowercased()
        return p.contains("/oauth") || p.contains("/dialog/")
    }
    return false
}

/// This build's version (Info.plist), e.g. "2.1".
let appVersion = Bundle.main.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String ?? "2.1"
/// Where the newest version is announced (the website's download page publishes it).
let updatesURL = URL(string: "https://fune-2az2.onrender.com/assets/download/version.json")!

func symbol(_ name: String, _ label: String) -> NSImage {
    NSImage(systemSymbolName: name, accessibilityDescription: label) ?? NSImage()
}

// MARK: - Shared web setup

/// Bridges the page's Notification API and app badge to macOS (notifications, Dock badge).
let bridgeScript = """
(() => {
  const post = (m) => { try { window.webkit.messageHandlers.fune.postMessage(m); } catch (e) {} };
  class FuneNotification extends EventTarget {
    constructor(title, opts = {}) {
      super();
      this.title = String(title || ""); this.body = String(opts.body || ""); this.tag = String(opts.tag || "");
      this.onclick = null; this.onclose = null; this.onshow = null; this.onerror = null;
      post({ type: "notify", title: this.title, body: this.body, tag: this.tag, url: location.href });
    }
    close() {}
    static get permission() { return "granted"; }
    static requestPermission(cb) { post({ type: "permission" }); if (cb) cb("granted"); return Promise.resolve("granted"); }
  }
  window.Notification = FuneNotification;
  navigator.setAppBadge = (n) => { post({ type: "badge", value: n == null ? "•" : String(n) }); return Promise.resolve(); };
  navigator.clearAppBadge = () => { post({ type: "badge", value: "" }); return Promise.resolve(); };
})();
"""

func makeConfiguration(handler: WKScriptMessageHandler, browserBridge: Bool = false) -> WKWebViewConfiguration {
    let c = WKWebViewConfiguration()
    c.websiteDataStore = .default()
    c.applicationNameForUserAgent = "Version/26.0 Safari/605.1.15 FUNE-Mac/\(appVersion)"
    c.mediaTypesRequiringUserActionForPlayback = []
    c.preferences.javaScriptCanOpenWindowsAutomatically = true
    c.preferences.isElementFullscreenEnabled = true
    c.userContentController.addUserScript(WKUserScript(source: bridgeScript, injectionTime: .atDocumentStart, forMainFrameOnly: true))
    c.userContentController.add(WeakHandler(handler), name: "fune")
    // The assistant's calls for the browser panel (browser-agent.swift): only in the main FU—NE view.
    if browserBridge { c.userContentController.add(WeakHandler(handler), name: "funeBrowser") }
    return c
}

/// WKUserContentController keeps its handlers strongly: this breaks the cycle.
final class WeakHandler: NSObject, WKScriptMessageHandler {
    weak var target: WKScriptMessageHandler?
    init(_ t: WKScriptMessageHandler) { target = t }
    func userContentController(_ c: WKUserContentController, didReceive m: WKScriptMessage) { target?.userContentController(c, didReceive: m) }
}

// MARK: - Progress bar

final class ProgressBar: NSView {
    private let fill = CALayer()
    override init(frame: NSRect) {
        super.init(frame: frame)
        wantsLayer = true
        fill.backgroundColor = accent.cgColor
        fill.shadowColor = accent.cgColor
        fill.shadowOpacity = 0.8
        fill.shadowRadius = 4
        fill.shadowOffset = .zero
        layer?.addSublayer(fill)
        alphaValue = 0
    }
    required init?(coder: NSCoder) { fatalError() }
    var value: Double = 0 { didSet { layout() } }
    override func layout() {
        super.layout()
        CATransaction.begin()
        CATransaction.setAnimationDuration(0.25)
        fill.frame = NSRect(x: 0, y: 0, width: bounds.width * CGFloat(max(0.04, min(1, value))), height: bounds.height)
        CATransaction.commit()
    }
    func show(_ on: Bool) {
        NSAnimationContext.runAnimationGroup { ctx in
            ctx.duration = on ? 0.15 : 0.45
            animator().alphaValue = on ? 1 : 0
        }
    }
}

// MARK: - Offline / error screen

final class ErrorView: NSView {
    let title = NSTextField(labelWithString: "")
    let message = NSTextField(wrappingLabelWithString: "")
    let icon = NSImageView()
    var onRetry: (() -> Void)?
    var onBrowser: (() -> Void)?
    private weak var retryButton: NSButton?
    // Return presses "Try again" only while this screen shows (otherwise it would take Return
    // from the browser panel's address bar).
    override var isHidden: Bool { didSet { retryButton?.keyEquivalent = isHidden ? "" : "\r" } }

    override init(frame: NSRect) {
        super.init(frame: frame)
        wantsLayer = true
        layer?.backgroundColor = ink.cgColor

        icon.symbolConfiguration = .init(pointSize: 54, weight: .light)
        icon.contentTintColor = accent
        title.font = .systemFont(ofSize: 24, weight: .semibold)
        title.textColor = .white
        title.alignment = .center
        message.font = .systemFont(ofSize: 14)
        message.textColor = NSColor(white: 1, alpha: 0.62)
        message.alignment = .center
        message.preferredMaxLayoutWidth = 420

        let retry = NSButton(title: "Skúsiť znova", target: self, action: #selector(retryTap))
        retry.bezelStyle = .rounded
        retry.controlSize = .large
        retry.bezelColor = accent
        retryButton = retry
        let browser = NSButton(title: "Otvoriť v prehliadači", target: self, action: #selector(browserTap))
        browser.bezelStyle = .rounded
        browser.controlSize = .large
        let buttons = NSStackView(views: [browser, retry])
        buttons.spacing = 12

        let stack = NSStackView(views: [icon, title, message, buttons])
        stack.orientation = .vertical
        stack.alignment = .centerX
        stack.spacing = 14
        stack.setCustomSpacing(22, after: message)
        stack.translatesAutoresizingMaskIntoConstraints = false
        addSubview(stack)
        NSLayoutConstraint.activate([
            stack.centerXAnchor.constraint(equalTo: centerXAnchor),
            stack.centerYAnchor.constraint(equalTo: centerYAnchor, constant: -20),
            stack.widthAnchor.constraint(lessThanOrEqualToConstant: 460),
        ])
    }
    required init?(coder: NSCoder) { fatalError() }

    func show(offline: Bool, detail: String) {
        icon.image = symbol(offline ? "wifi.slash" : "exclamationmark.triangle", "")
        title.stringValue = offline ? "Nie si pripojený k internetu" : "FU—NE sa nepodarilo načítať"
        message.stringValue = offline
            ? "Keď sa pripojenie vráti, stránka sa načíta sama. Môžeš to skúsiť aj hneď."
            : "\(detail)\nSkús to znova o chvíľu."
    }
    @objc private func retryTap() { onRetry?() }
    @objc private func browserTap() { onBrowser?() }
}

// MARK: - Find bar

final class FindBar: NSVisualEffectView, NSSearchFieldDelegate {
    let field = NSSearchField()
    let status = NSTextField(labelWithString: "")
    var onFind: ((String, Bool) -> Void)?
    var onClose: (() -> Void)?

    override init(frame: NSRect) {
        super.init(frame: frame)
        material = .headerView
        blendingMode = .withinWindow
        state = .active
        field.placeholderString = "Hľadať na stránke"
        field.delegate = self
        field.sendsSearchStringImmediately = true
        field.target = self
        field.action = #selector(search)
        status.textColor = .secondaryLabelColor
        status.font = .systemFont(ofSize: 12)
        let prev = NSButton(image: symbol("chevron.up", "Predchádzajúci"), target: self, action: #selector(prevTap))
        let next = NSButton(image: symbol("chevron.down", "Ďalší"), target: self, action: #selector(nextTap))
        for b in [prev, next] { b.bezelStyle = .texturedRounded }
        let done = NSButton(title: "Hotovo", target: self, action: #selector(closeTap))
        done.bezelStyle = .rounded
        done.keyEquivalent = "\u{1b}"
        let row = NSStackView(views: [field, status, prev, next, done])
        row.spacing = 8
        row.edgeInsets = NSEdgeInsets(top: 0, left: 12, bottom: 0, right: 12)
        row.translatesAutoresizingMaskIntoConstraints = false
        addSubview(row)
        NSLayoutConstraint.activate([
            row.leadingAnchor.constraint(equalTo: leadingAnchor),
            row.trailingAnchor.constraint(equalTo: trailingAnchor),
            row.centerYAnchor.constraint(equalTo: centerYAnchor),
            field.widthAnchor.constraint(greaterThanOrEqualToConstant: 240),
        ])
        let line = NSBox()
        line.boxType = .separator
        line.translatesAutoresizingMaskIntoConstraints = false
        addSubview(line)
        NSLayoutConstraint.activate([line.leadingAnchor.constraint(equalTo: leadingAnchor), line.trailingAnchor.constraint(equalTo: trailingAnchor), line.bottomAnchor.constraint(equalTo: bottomAnchor)])
    }
    required init?(coder: NSCoder) { fatalError() }
    @objc func search() { onFind?(field.stringValue, false) }
    @objc func prevTap() { onFind?(field.stringValue, true) }
    @objc func nextTap() { onFind?(field.stringValue, false) }
    @objc func closeTap() { onClose?() }
    func control(_ control: NSControl, textView: NSTextView, doCommandBy sel: Selector) -> Bool {
        if sel == #selector(NSResponder.insertNewline(_:)) {
            onFind?(field.stringValue, NSApp.currentEvent?.modifierFlags.contains(.shift) == true)
            return true
        }
        if sel == #selector(NSResponder.cancelOperation(_:)) { onClose?(); return true }
        return false
    }
}

// MARK: - Sign-in / payment sheet

/// Stripe checkout, Instagram login and the like, in a sheet over the window. When the flow
/// comes back to FU—NE, the sheet closes and the main view goes there.
final class FlowSheet: NSObject, WKNavigationDelegate, WKUIDelegate, WKScriptMessageHandler {
    let panel: NSWindow
    var view: WKWebView!
    weak var parent: BrowserWindowController?

    init(url: URL, parent: BrowserWindowController) {
        self.parent = parent
        panel = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 920, height: 720), styleMask: [.titled, .resizable], backing: .buffered, defer: false)
        super.init()
        let config = makeConfiguration(handler: self)
        view = WKWebView(frame: .zero, configuration: config)
        view.navigationDelegate = self
        view.uiDelegate = self
        let header = NSStackView()
        let label = NSTextField(labelWithString: "Prihlásenie a platba · \(url.host ?? "")")
        label.font = .systemFont(ofSize: 13, weight: .medium)
        label.textColor = .secondaryLabelColor
        label.lineBreakMode = .byTruncatingMiddle
        let cancel = NSButton(title: "Zrušiť", target: self, action: #selector(cancelTap))
        cancel.bezelStyle = .rounded
        cancel.keyEquivalent = "\u{1b}"
        let browser = NSButton(title: "Otvoriť v prehliadači", target: self, action: #selector(browserTap))
        browser.bezelStyle = .rounded
        header.setViews([label, browser, cancel], in: .leading)
        header.setHuggingPriority(.defaultLow, for: .horizontal)
        label.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
        header.edgeInsets = NSEdgeInsets(top: 10, left: 14, bottom: 10, right: 14)
        let root = NSStackView(views: [header, view])
        root.orientation = .vertical
        root.spacing = 0
        panel.contentView = root
        panel.minSize = NSSize(width: 560, height: 480)
        view.load(URLRequest(url: url))
    }

    @objc func cancelTap() { finish(nil) }
    @objc func browserTap() {
        if let u = view.url { NSWorkspace.shared.open(u) }
        finish(nil)
    }
    func finish(_ backTo: URL?) {
        if let sheetParent = panel.sheetParent { sheetParent.endSheet(panel) }
        if let u = backTo { parent?.load(u) }
        parent?.flowSheet = nil
    }

    func webView(_ webView: WKWebView, decidePolicyFor action: WKNavigationAction, decisionHandler: @escaping (WKNavigationActionPolicy) -> Void) {
        if let u = action.request.url, isOwn(u), action.targetFrame?.isMainFrame != false {
            decisionHandler(.cancel)
            finish(u)
            return
        }
        decisionHandler(.allow)
    }
    func webView(_ webView: WKWebView, createWebViewWith c: WKWebViewConfiguration, for action: WKNavigationAction, windowFeatures: WKWindowFeatures) -> WKWebView? {
        if action.request.url != nil { webView.load(action.request) }
        return nil
    }
    func webViewDidClose(_ webView: WKWebView) { finish(nil) }
    func userContentController(_ c: WKUserContentController, didReceive m: WKScriptMessage) {}
}

// MARK: - Sidebar

final class SidebarController: NSViewController, NSTableViewDelegate, NSTableViewDataSource {
    enum Row { case header(String), item(Section) }
    let rows: [Row] = [.header("FU—NE")] + mainSections.map { .item($0) } + [.header("Nástroje")] + moreSections.map { .item($0) } + [.header("Účet")] + accountSections.map { .item($0) }
    let table = NSTableView()
    var onPick: ((Section) -> Void)?
    private var syncing = false

    override func loadView() {
        let scroll = NSScrollView()
        scroll.drawsBackground = false
        scroll.hasVerticalScroller = true
        scroll.autohidesScrollers = true
        table.style = .sourceList
        table.headerView = nil
        table.rowSizeStyle = .medium
        table.addTableColumn(NSTableColumn(identifier: .init("c")))
        table.delegate = self
        table.dataSource = self
        table.backgroundColor = .clear
        table.floatsGroupRows = false
        scroll.documentView = table
        view = scroll
    }

    func numberOfRows(in tableView: NSTableView) -> Int { rows.count }
    func tableView(_ tableView: NSTableView, isGroupRow row: Int) -> Bool { if case .header = rows[row] { return true }; return false }
    func tableView(_ tableView: NSTableView, shouldSelectRow row: Int) -> Bool { if case .item = rows[row] { return true }; return false }

    func tableView(_ tableView: NSTableView, viewFor col: NSTableColumn?, row: Int) -> NSView? {
        switch rows[row] {
        case .header(let t):
            let l = NSTextField(labelWithString: t.uppercased())
            l.font = .systemFont(ofSize: 11, weight: .semibold)
            l.textColor = .tertiaryLabelColor
            return l
        case .item(let s):
            let cell = NSTableCellView()
            let img = NSImageView(image: symbol(s.symbol, s.title))
            img.contentTintColor = accent
            img.symbolConfiguration = .init(pointSize: 14, weight: .regular)
            let text = NSTextField(labelWithString: s.title)
            text.font = .systemFont(ofSize: 13.5)
            text.lineBreakMode = .byTruncatingTail
            let h = NSStackView(views: [img, text])
            h.spacing = 9
            h.translatesAutoresizingMaskIntoConstraints = false
            cell.addSubview(h)
            cell.imageView = img
            cell.textField = text
            NSLayoutConstraint.activate([
                h.leadingAnchor.constraint(equalTo: cell.leadingAnchor, constant: 4),
                h.trailingAnchor.constraint(lessThanOrEqualTo: cell.trailingAnchor, constant: -4),
                h.centerYAnchor.constraint(equalTo: cell.centerYAnchor),
                img.widthAnchor.constraint(equalToConstant: 20),
            ])
            return cell
        }
    }

    func tableViewSelectionDidChange(_ n: Notification) {
        guard !syncing, table.selectedRow >= 0, case .item(let s) = rows[table.selectedRow] else { return }
        onPick?(s)
    }

    /// Highlights the section the page is on (the longest matching path), without navigating.
    func sync(to url: URL?) {
        guard let path = url?.path, isOwn(url) else { return }
        var best: (Int, Int)? = nil
        for (i, r) in rows.enumerated() {
            guard case .item(let s) = r, path == s.path || path.hasPrefix(s.path + "/") else { continue }
            if best == nil || s.path.count > best!.1 { best = (i, s.path.count) }
        }
        syncing = true
        if let b = best { table.selectRowIndexes([b.0], byExtendingSelection: false) } else { table.deselectAll(nil) }
        syncing = false
    }
}

// MARK: - The web content

final class WebController: NSViewController, WKNavigationDelegate, WKUIDelegate, WKDownloadDelegate, WKScriptMessageHandler {
    var web: WKWebView!
    let progress = ProgressBar()
    let errorView = ErrorView()
    let findBar = FindBar()
    private var findTop: NSLayoutConstraint!
    private var observers: [NSKeyValueObservation] = []
    weak var owner: BrowserWindowController?
    var failedURL: URL?

    override func loadView() {
        let root = NSView()
        root.wantsLayer = true
        root.layer?.backgroundColor = ink.cgColor
        web = WKWebView(frame: .zero, configuration: makeConfiguration(handler: self, browserBridge: true))
        web.navigationDelegate = self
        web.uiDelegate = self
        web.allowsBackForwardNavigationGestures = true
        web.allowsMagnification = true
        web.underPageBackgroundColor = ink
        web.setValue(false, forKey: "drawsBackground")
        web.pageZoom = CGFloat(UserDefaults.standard.object(forKey: "pageZoom") as? Double ?? 1)

        for v in [web!, findBar, progress, errorView] as [NSView] {
            v.translatesAutoresizingMaskIntoConstraints = false
            root.addSubview(v)
        }
        errorView.isHidden = true
        findBar.isHidden = true
        let top = root.safeAreaLayoutGuide.topAnchor
        findTop = findBar.topAnchor.constraint(equalTo: top, constant: -44)
        NSLayoutConstraint.activate([
            findTop,
            findBar.leadingAnchor.constraint(equalTo: root.leadingAnchor),
            findBar.trailingAnchor.constraint(equalTo: root.trailingAnchor),
            findBar.heightAnchor.constraint(equalToConstant: 44),
            web.topAnchor.constraint(equalTo: findBar.bottomAnchor),
            web.leadingAnchor.constraint(equalTo: root.leadingAnchor),
            web.trailingAnchor.constraint(equalTo: root.trailingAnchor),
            web.bottomAnchor.constraint(equalTo: root.bottomAnchor),
            progress.topAnchor.constraint(equalTo: top),
            progress.leadingAnchor.constraint(equalTo: root.leadingAnchor),
            progress.trailingAnchor.constraint(equalTo: root.trailingAnchor),
            progress.heightAnchor.constraint(equalToConstant: 2.5),
            errorView.topAnchor.constraint(equalTo: top),
            errorView.leadingAnchor.constraint(equalTo: root.leadingAnchor),
            errorView.trailingAnchor.constraint(equalTo: root.trailingAnchor),
            errorView.bottomAnchor.constraint(equalTo: root.bottomAnchor),
        ])
        view = root

        errorView.onRetry = { [weak self] in self?.retry() }
        errorView.onBrowser = { [weak self] in NSWorkspace.shared.open(self?.failedURL ?? self?.web.url ?? site) }
        findBar.onFind = { [weak self] text, back in self?.find(text, backwards: back) }
        findBar.onClose = { [weak self] in self?.showFind(false) }

        observers = [
            web.observe(\.estimatedProgress) { [weak self] w, _ in self?.progress.value = w.estimatedProgress },
            web.observe(\.isLoading) { [weak self] w, _ in self?.progress.show(w.isLoading) },
            web.observe(\.title) { [weak self] w, _ in self?.owner?.titleChanged(w.title ?? "") },
            web.observe(\.url) { [weak self] w, _ in self?.owner?.urlChanged(w.url) },
            web.observe(\.canGoBack) { [weak self] _, _ in self?.owner?.refreshButtons() },
            web.observe(\.canGoForward) { [weak self] _, _ in self?.owner?.refreshButtons() },
        ]
    }

    func load(_ url: URL) {
        errorView.isHidden = true
        web.load(URLRequest(url: url))
    }

    func retry() {
        errorView.isHidden = true
        if let u = failedURL { web.load(URLRequest(url: u)) } else { web.reload() }
    }

    // MARK: Find
    func showFind(_ on: Bool) {
        findBar.isHidden = false
        NSAnimationContext.runAnimationGroup({ ctx in
            ctx.duration = 0.18
            ctx.allowsImplicitAnimation = true
            findTop.animator().constant = on ? 0 : -44
            view.layoutSubtreeIfNeeded()
        }, completionHandler: { [weak self] in
            guard let self else { return }
            self.findBar.isHidden = !on
            if on { self.view.window?.makeFirstResponder(self.findBar.field) } else { self.view.window?.makeFirstResponder(self.web) }
        })
    }
    func find(_ text: String, backwards: Bool) {
        guard !text.isEmpty else { findBar.status.stringValue = ""; return }
        let c = WKFindConfiguration()
        c.backwards = backwards
        c.wraps = true
        c.caseSensitive = false
        web.find(text, configuration: c) { [weak self] r in
            self?.findBar.status.stringValue = r.matchFound ? "" : "Nenašlo sa"
            self?.findBar.status.textColor = r.matchFound ? .secondaryLabelColor : .systemRed
        }
    }

    // MARK: Navigation
    func webView(_ webView: WKWebView, decidePolicyFor action: WKNavigationAction, decisionHandler: @escaping (WKNavigationActionPolicy) -> Void) {
        if action.shouldPerformDownload { decisionHandler(.download); return }
        guard let url = action.request.url, let scheme = url.scheme?.lowercased() else { decisionHandler(.allow); return }
        if !["http", "https", "about", "blob", "data"].contains(scheme) {
            NSWorkspace.shared.open(url) // mailto:, tel:, …
            decisionHandler(.cancel)
            return
        }
        // Frames inside the page (Stripe fields, embeds) load as they are.
        if action.targetFrame?.isMainFrame == false || ["about", "blob", "data"].contains(scheme) || isOwn(url) {
            decisionHandler(.allow)
            return
        }
        decisionHandler(.cancel)
        if isFlow(url) { owner?.openFlow(url) } else { owner?.openInPanel(url) }
    }

    func webView(_ webView: WKWebView, decidePolicyFor response: WKNavigationResponse, decisionHandler: @escaping (WKNavigationResponsePolicy) -> Void) {
        if !response.canShowMIMEType { decisionHandler(.download); return }
        if let http = response.response as? HTTPURLResponse,
           let d = http.value(forHTTPHeaderField: "Content-Disposition"), d.lowercased().hasPrefix("attachment") {
            decisionHandler(.download)
            return
        }
        decisionHandler(.allow)
    }

    func webView(_ webView: WKWebView, didFinish navigation: WKNavigation!) {
        errorView.isHidden = true
        failedURL = nil
    }

    func webView(_ webView: WKWebView, didFailProvisionalNavigation navigation: WKNavigation!, withError error: Error) { fail(error) }
    func webView(_ webView: WKWebView, didFail navigation: WKNavigation!, withError error: Error) { fail(error) }

    private func fail(_ error: Error) {
        let e = error as NSError
        // Cancelled loads, policy changes (downloads, links sent elsewhere) and plug-in handoffs aren't failures.
        if e.code == NSURLErrorCancelled || (e.domain == "WebKitErrorDomain" && [102, 204].contains(e.code)) { return }
        failedURL = (e.userInfo[NSURLErrorFailingURLErrorKey] as? URL) ?? web.url ?? site
        let offline = [NSURLErrorNotConnectedToInternet, NSURLErrorNetworkConnectionLost, NSURLErrorCannotFindHost, NSURLErrorTimedOut, NSURLErrorDNSLookupFailed, NSURLErrorCannotConnectToHost].contains(e.code)
        errorView.show(offline: offline, detail: e.localizedDescription)
        errorView.isHidden = false
    }

    func webViewWebContentProcessDidTerminate(_ webView: WKWebView) { webView.reload() }

    func webView(_ webView: WKWebView, createWebViewWith c: WKWebViewConfiguration, for action: WKNavigationAction, windowFeatures: WKWindowFeatures) -> WKWebView? {
        // target="_blank": FU—NE opens here, sign-in and payment pages in the sheet, anything else in the browser panel.
        if let u = action.request.url {
            if isOwn(u) { webView.load(action.request) } else if isFlow(u) { owner?.openFlow(u) } else if u.scheme?.hasPrefix("http") == true { owner?.openInPanel(u) } else { NSWorkspace.shared.open(u) }
        }
        return nil
    }

    // MARK: Downloads (to ~/Downloads; a number is added when the name is taken)
    func webView(_ webView: WKWebView, navigationAction: WKNavigationAction, didBecome download: WKDownload) { download.delegate = self }
    func webView(_ webView: WKWebView, navigationResponse: WKNavigationResponse, didBecome download: WKDownload) { download.delegate = self }
    func download(_ download: WKDownload, decideDestinationUsing response: URLResponse, suggestedFilename: String, completionHandler: @escaping (URL?) -> Void) {
        let dir = FileManager.default.urls(for: .downloadsDirectory, in: .userDomainMask)[0]
        var url = dir.appendingPathComponent(suggestedFilename.isEmpty ? "FU-NE" : suggestedFilename)
        let base = url.deletingPathExtension().lastPathComponent, ext = url.pathExtension
        var n = 2
        while FileManager.default.fileExists(atPath: url.path) {
            url = dir.appendingPathComponent(ext.isEmpty ? "\(base) \(n)" : "\(base) \(n).\(ext)")
            n += 1
        }
        completionHandler(url)
    }
    func download(_ download: WKDownload, didFailWithError error: Error, resumeData: Data?) { NSSound.beep() }
    func downloadDidFinish(_ download: WKDownload) {
        NSSound(named: "Glass")?.play()
        DistributedNotificationCenter.default().post(name: .init("com.apple.DownloadFileFinished"), object: FileManager.default.urls(for: .downloadsDirectory, in: .userDomainMask)[0].path)
    }

    // MARK: Uploads, microphone, page dialogs
    func webView(_ webView: WKWebView, runOpenPanelWith p: WKOpenPanelParameters, initiatedByFrame frame: WKFrameInfo, completionHandler: @escaping ([URL]?) -> Void) {
        let panel = NSOpenPanel()
        panel.canChooseFiles = true
        panel.canChooseDirectories = p.allowsDirectories
        panel.allowsMultipleSelection = p.allowsMultipleSelection
        guard let w = view.window else { completionHandler(panel.runModal() == .OK ? panel.urls : nil); return }
        panel.beginSheetModal(for: w) { completionHandler($0 == .OK ? panel.urls : nil) }
    }
    func webView(_ webView: WKWebView, requestMediaCapturePermissionFor origin: WKSecurityOrigin, initiatedByFrame frame: WKFrameInfo, type: WKMediaCaptureType, decisionHandler: @escaping (WKPermissionDecision) -> Void) {
        // Voice chat and dictation need the microphone: FU—NE gets it (macOS asks once), others are asked.
        let host = origin.host.lowercased()
        decisionHandler(host == "fu-ne.app" || host.hasSuffix(".fu-ne.app") ? .grant : .prompt)
    }
    func webView(_ webView: WKWebView, runJavaScriptAlertPanelWithMessage message: String, initiatedByFrame frame: WKFrameInfo, completionHandler: @escaping () -> Void) {
        let a = NSAlert()
        a.messageText = message
        a.addButton(withTitle: "OK")
        guard let w = view.window else { a.runModal(); completionHandler(); return }
        a.beginSheetModal(for: w) { _ in completionHandler() }
    }
    func webView(_ webView: WKWebView, runJavaScriptConfirmPanelWithMessage message: String, initiatedByFrame frame: WKFrameInfo, completionHandler: @escaping (Bool) -> Void) {
        let a = NSAlert()
        a.messageText = message
        a.addButton(withTitle: "OK")
        a.addButton(withTitle: "Zrušiť")
        guard let w = view.window else { completionHandler(a.runModal() == .alertFirstButtonReturn); return }
        a.beginSheetModal(for: w) { completionHandler($0 == .alertFirstButtonReturn) }
    }
    func webView(_ webView: WKWebView, runJavaScriptTextInputPanelWithPrompt prompt: String, defaultText: String?, initiatedByFrame frame: WKFrameInfo, completionHandler: @escaping (String?) -> Void) {
        let a = NSAlert()
        a.messageText = prompt
        let f = NSTextField(frame: NSRect(x: 0, y: 0, width: 300, height: 24))
        f.stringValue = defaultText ?? ""
        a.accessoryView = f
        a.addButton(withTitle: "OK")
        a.addButton(withTitle: "Zrušiť")
        guard let w = view.window else { completionHandler(a.runModal() == .alertFirstButtonReturn ? f.stringValue : nil); return }
        a.beginSheetModal(for: w) { completionHandler($0 == .alertFirstButtonReturn ? f.stringValue : nil) }
    }

    // MARK: Notifications and badge from the page
    func userContentController(_ c: WKUserContentController, didReceive m: WKScriptMessage) {
        if m.name == "funeBrowser" {
            // Only FU—NE's own page, in the main frame, may drive the panel.
            guard m.frameInfo.isMainFrame, isOwn(m.frameInfo.request.url ?? web.url), let body = m.body as? [String: Any],
                  let action = body["action"] as? String, let panel = owner?.panel else { return }
            let id = body["id"] as? String ?? ""
            panel.agent(action, body["args"] as? [String: Any] ?? [:]) { [weak self] result in
                guard !id.isEmpty, let self,
                      let idJSON = try? JSONSerialization.data(withJSONObject: [id]), let rJSON = try? JSONSerialization.data(withJSONObject: result),
                      let a = String(data: idJSON, encoding: .utf8), let r = String(data: rJSON, encoding: .utf8) else { return }
                self.web.evaluateJavaScript("window.__funeBrowserReply && window.__funeBrowserReply(\(a)[0], \(r))", completionHandler: nil)
            }
            return
        }
        guard let body = m.body as? [String: Any], let type = body["type"] as? String else { return }
        switch type {
        case "notify":
            AppDelegate.shared.notify(title: body["title"] as? String ?? "FU—NE", body: body["body"] as? String ?? "", tag: body["tag"] as? String ?? "", url: body["url"] as? String)
        case "permission":
            AppDelegate.shared.askNotificationPermission()
        case "badge":
            AppDelegate.shared.setBadge(from: self, value: body["value"] as? String ?? "")
        default: break
        }
    }
}

// MARK: - Window

final class BrowserWindowController: NSWindowController, NSToolbarDelegate, NSWindowDelegate {
    let split = NSSplitViewController()
    let sidebar = SidebarController()
    let content = WebController()
    let panel = BrowserPanel()
    private var panelItem: NSSplitViewItem!
    var flowSheet: FlowSheet?
    private var backItem: NSToolbarItem?
    private var forwardItem: NSToolbarItem?

    init(start: URL, autosave: Bool) {
        let w = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 1440, height: 920),
                         styleMask: [.titled, .closable, .miniaturizable, .resizable, .fullSizeContentView],
                         backing: .buffered, defer: false)
        w.title = "FU—NE"
        w.titlebarAppearsTransparent = true
        w.toolbarStyle = .unified
        w.appearance = NSAppearance(named: .darkAqua)
        w.backgroundColor = ink
        w.minSize = NSSize(width: 820, height: 560)
        w.isReleasedWhenClosed = false
        w.tabbingMode = .preferred
        super.init(window: w)
        w.delegate = self

        content.owner = self
        panel.owner = self
        let side = NSSplitViewItem(sidebarWithViewController: sidebar)
        side.minimumThickness = 190
        side.maximumThickness = 280
        side.canCollapse = true
        side.isCollapsed = UserDefaults.standard.bool(forKey: "sidebarCollapsed")
        let main = NSSplitViewItem(viewController: content)
        main.minimumThickness = 440
        // The browser panel on the right: closed until a link or ⌘⇧B opens it.
        panelItem = NSSplitViewItem(viewController: panel)
        panelItem.minimumThickness = 360
        panelItem.canCollapse = true
        panelItem.holdingPriority = .init(rawValue: 260)
        panelItem.isCollapsed = !UserDefaults.standard.bool(forKey: "panelOpen")
        split.addSplitViewItem(side)
        split.addSplitViewItem(main)
        split.addSplitViewItem(panelItem)
        split.splitView.autosaveName = "FUNESplit"
        w.contentViewController = split
        sidebar.onPick = { [weak self] s in self?.load(url(s)) }

        let tb = NSToolbar(identifier: "FUNEToolbar")
        tb.delegate = self
        tb.displayMode = .iconOnly
        tb.allowsUserCustomization = true
        tb.autosavesConfiguration = true
        w.toolbar = tb

        w.setContentSize(NSSize(width: 1440, height: 920))
        w.center()
        if autosave { w.setFrameAutosaveName("FUNEMainWindow") } else if let key = NSApp.keyWindow { w.setFrameTopLeftPoint(NSPoint(x: key.frame.minX + 28, y: key.frame.maxY - 28)) }
        content.load(start)
    }
    required init?(coder: NSCoder) { fatalError() }

    func load(_ u: URL) { content.load(u) }

    /// Shows or hides the browser panel; a narrow window gives it the sidebar's room.
    func showPanel(_ on: Bool) {
        guard panelItem.isCollapsed == on else { if on { panel.view.window?.makeFirstResponder(panel.address) }; return }
        if on, let w = window, w.frame.width < 1180, let side = split.splitViewItems.first, !side.isCollapsed { side.animator().isCollapsed = true }
        panelItem.animator().isCollapsed = !on
        UserDefaults.standard.set(on, forKey: "panelOpen")
        if !on { window?.makeFirstResponder(content.web) }
    }
    func openInPanel(_ u: URL) { panel.open(u) }
    @objc func togglePanel() { showPanel(panelItem.isCollapsed) }
    @objc func newPanelTab() { showPanel(true); panel.newTab(nil) }
    @objc func closePanelTab() { panel.closeCurrentTab() }
    @objc func openAddress() { showPanel(true); panel.focusAddress() }

    func openFlow(_ u: URL) {
        guard let w = window, flowSheet == nil else { return }
        let s = FlowSheet(url: u, parent: self)
        flowSheet = s
        w.beginSheet(s.panel)
    }

    func titleChanged(_ title: String) {
        let clean = title.replacingOccurrences(of: " · FU—NE", with: "").replacingOccurrences(of: "FU—NE", with: "").trimmingCharacters(in: .whitespaces)
        window?.title = "FU—NE"
        window?.subtitle = clean
        // A count in the title, like "(3) Chat", becomes the Dock badge.
        if let m = title.range(of: #"^\((\d+)\)"#, options: .regularExpression) {
            AppDelegate.shared.setBadge(from: content, value: String(title[m].dropFirst().dropLast()))
        }
    }
    func urlChanged(_ u: URL?) { sidebar.sync(to: u) }
    func refreshButtons() {
        backItem?.isEnabled = content.web.canGoBack
        forwardItem?.isEnabled = content.web.canGoForward
    }

    func windowWillClose(_ n: Notification) {
        UserDefaults.standard.set(split.splitViewItems.first?.isCollapsed ?? false, forKey: "sidebarCollapsed")
        UserDefaults.standard.set(!panelItem.isCollapsed, forKey: "panelOpen")
        AppDelegate.shared.windowClosed(self)
    }

    // MARK: Toolbar
    static let back = NSToolbarItem.Identifier("back"), forward = NSToolbarItem.Identifier("forward"), reload = NSToolbarItem.Identifier("reload")
    static let sections = NSToolbarItem.Identifier("sections"), browser = NSToolbarItem.Identifier("browser"), panelToggle = NSToolbarItem.Identifier("panel")

    func toolbarDefaultItemIdentifiers(_ t: NSToolbar) -> [NSToolbarItem.Identifier] {
        [.toggleSidebar, .sidebarTrackingSeparator, Self.back, Self.forward, .flexibleSpace, Self.sections, .flexibleSpace, Self.reload, Self.browser, Self.panelToggle]
    }
    func toolbarAllowedItemIdentifiers(_ t: NSToolbar) -> [NSToolbarItem.Identifier] {
        toolbarDefaultItemIdentifiers(t) + [.space]
    }
    func toolbar(_ t: NSToolbar, itemForItemIdentifier id: NSToolbarItem.Identifier, willBeInsertedIntoToolbar flag: Bool) -> NSToolbarItem? {
        func button(_ symbolName: String, _ label: String, _ action: Selector) -> NSToolbarItem {
            let i = NSToolbarItem(itemIdentifier: id)
            i.image = symbol(symbolName, label)
            i.label = label
            i.toolTip = label
            i.isBordered = true
            i.target = self
            i.action = action
            return i
        }
        switch id {
        case Self.back: backItem = button("chevron.left", "Späť", #selector(goBack)); return backItem
        case Self.forward: forwardItem = button("chevron.right", "Dopredu", #selector(goForward)); return forwardItem
        case Self.reload: return button("arrow.clockwise", "Obnoviť", #selector(reloadPage))
        case Self.browser: return button("safari", "Otvoriť v Safari", #selector(openInBrowser))
        case Self.panelToggle: return button("sidebar.right", "Prehliadač (⌘⇧B)", #selector(togglePanel))
        case Self.sections:
            let g = NSToolbarItemGroup(itemIdentifier: id, images: mainSections.map { symbol($0.symbol, $0.title) }, selectionMode: .momentary,
                                       labels: mainSections.map(\.title), target: self, action: #selector(sectionTap(_:)))
            g.label = "Sekcie"
            g.controlRepresentation = .expanded
            for (n, s) in mainSections.enumerated() { g.subitems[n].toolTip = "\(s.title)  ⌘\(n + 1)" }
            return g
        default: return nil
        }
    }

    @objc func sectionTap(_ g: NSToolbarItemGroup) {
        let i = g.selectedIndex
        if i >= 0 && i < mainSections.count { load(url(mainSections[i])) }
    }
    @objc func goBack() { content.web.goBack() }
    @objc func goForward() { content.web.goForward() }
    @objc func reloadPage() { if content.errorView.isHidden { content.web.reload() } else { content.retry() } }
    @objc func openInBrowser() { NSWorkspace.shared.open(content.web.url ?? site) }

    // Menu actions routed to the key window.
    @objc func goHome() { load(url(mainSections[0])) }
    @objc func goSection(_ sender: NSMenuItem) { if allSections.indices.contains(sender.tag) { load(url(allSections[sender.tag])) } }
    @objc func zoomIn() { setZoom(content.web.pageZoom + 0.1) }
    @objc func zoomOut() { setZoom(content.web.pageZoom - 0.1) }
    @objc func zoomReset() { setZoom(1) }
    func setZoom(_ z: CGFloat) {
        let v = max(0.5, min(3, (z * 10).rounded() / 10))
        UserDefaults.standard.set(Double(v), forKey: "pageZoom")
        for c in AppDelegate.shared.windows { c.content.web.pageZoom = v }
    }
    @objc func showFind() { content.showFind(true) }
    @objc func findNext() { content.find(content.findBar.field.stringValue, backwards: false) }
    @objc func findPrevious() { content.find(content.findBar.field.stringValue, backwards: true) }
    @objc func printPage() {
        guard let w = window else { return }
        let op = content.web.printOperation(with: NSPrintInfo.shared)
        op.view?.frame = content.web.bounds
        op.runModal(for: w, delegate: nil, didRun: nil, contextInfo: nil)
    }
    @objc func copyLink() {
        NSPasteboard.general.clearContents()
        NSPasteboard.general.setString((content.web.url ?? site).absoluteString, forType: .string)
    }
    @objc func toggleSidebarMenu() { split.toggleSidebar(nil) }
}

// MARK: - App

final class AppDelegate: NSObject, NSApplicationDelegate, UNUserNotificationCenterDelegate {
    static var shared: AppDelegate!
    var windows: [BrowserWindowController] = []
    private var badges: [ObjectIdentifier: String] = [:]
    private let monitor = NWPathMonitor()

    func applicationDidFinishLaunching(_ note: Notification) {
        AppDelegate.shared = self
        NSApp.appearance = NSAppearance(named: .darkAqua)
        buildMenu()
        UNUserNotificationCenter.current().delegate = self
        newWindow(nil)
        // Back online: a window showing the offline screen loads again by itself.
        monitor.pathUpdateHandler = { path in
            guard path.status == .satisfied else { return }
            DispatchQueue.main.async { for c in AppDelegate.shared.windows where !c.content.errorView.isHidden { c.content.retry() } }
        }
        monitor.start(queue: .global(qos: .utility))
        NSApp.activate(ignoringOtherApps: true)
        // A newer version on the website: say so (once a day at most, and not for a skipped one).
        DispatchQueue.main.asyncAfter(deadline: .now() + 4) { self.checkForUpdates(manual: false) }
    }

    // MARK: Updates
    @objc func checkUpdatesMenu() { checkForUpdates(manual: true) }
    func checkForUpdates(manual: Bool) {
        let d = UserDefaults.standard
        if !manual, Date().timeIntervalSince1970 - d.double(forKey: "updateCheckedAt") < 20 * 3600 { return }
        d.set(Date().timeIntervalSince1970, forKey: "updateCheckedAt")
        var req = URLRequest(url: updatesURL, cachePolicy: .reloadIgnoringLocalCacheData, timeoutInterval: 15)
        req.setValue("FUNE-Mac/\(appVersion)", forHTTPHeaderField: "User-Agent")
        URLSession.shared.dataTask(with: req) { data, _, _ in
            let info = data.flatMap { try? JSONSerialization.jsonObject(with: $0) as? [String: Any] }
            let latest = info?["version"] as? String
            let page = (info?["url"] as? String).flatMap(URL.init(string:)) ?? URL(string: "https://www.fu-ne.app/mac")!
            let notes = info?["notes"] as? String ?? ""
            DispatchQueue.main.async {
                guard let latest, latest.compare(appVersion, options: .numeric) == .orderedDescending else {
                    if manual {
                        let a = NSAlert()
                        a.messageText = latest == nil ? "Aktualizácie sa teraz nepodarilo overiť" : "Máš najnovšiu verziu"
                        a.informativeText = latest == nil ? "Skús to neskôr alebo pozri www.fu-ne.app/mac." : "FU—NE \(appVersion) je aktuálna."
                        a.runModal()
                    }
                    return
                }
                if !manual, d.string(forKey: "skippedVersion") == latest { return }
                let a = NSAlert()
                a.messageText = "Je dostupná nová verzia FU—NE \(latest)"
                a.informativeText = (notes.isEmpty ? "" : "\(notes)\n\n") + "Máš verziu \(appVersion). Stiahni novú a nahraď ňou appku v Aplikáciách."
                a.addButton(withTitle: "Stiahnuť")
                a.addButton(withTitle: "Neskôr")
                a.addButton(withTitle: "Preskočiť túto verziu")
                switch a.runModal() {
                case .alertFirstButtonReturn: NSWorkspace.shared.open(page)
                case .alertThirdButtonReturn: d.set(latest, forKey: "skippedVersion")
                default: break
                }
            }
        }.resume()
    }

    @objc func newWindow(_ sender: Any?) {
        let c = BrowserWindowController(start: url(mainSections[0]), autosave: windows.isEmpty)
        windows.append(c)
        c.showWindow(nil)
    }
    func windowClosed(_ c: BrowserWindowController) {
        windows.removeAll { $0 === c }
        badges[ObjectIdentifier(c.content)] = nil
        refreshBadge()
    }
    func applicationShouldHandleReopen(_ sender: NSApplication, hasVisibleWindows flag: Bool) -> Bool {
        if !flag {
            if let c = windows.first { c.showWindow(nil) } else { newWindow(nil) }
        }
        return true
    }
    func applicationShouldTerminateAfterLastWindowClosed(_ sender: NSApplication) -> Bool { false }
    func applicationSupportsSecureRestorableState(_ app: NSApplication) -> Bool { true }

    // MARK: Notifications and the Dock badge
    func askNotificationPermission() {
        UNUserNotificationCenter.current().requestAuthorization(options: [.alert, .sound, .badge]) { _, _ in }
    }
    func notify(title: String, body: String, tag: String, url: String?) {
        let center = UNUserNotificationCenter.current()
        center.requestAuthorization(options: [.alert, .sound, .badge]) { ok, _ in
            guard ok else { return }
            let c = UNMutableNotificationContent()
            c.title = title
            c.body = body
            c.sound = .default
            if let url { c.userInfo = ["url": url] }
            center.add(UNNotificationRequest(identifier: tag.isEmpty ? UUID().uuidString : "fune-\(tag)", content: c, trigger: nil))
        }
    }
    func userNotificationCenter(_ center: UNUserNotificationCenter, willPresent n: UNNotification, withCompletionHandler done: @escaping (UNNotificationPresentationOptions) -> Void) {
        done([.banner, .sound])
    }
    func userNotificationCenter(_ center: UNUserNotificationCenter, didReceive r: UNNotificationResponse, withCompletionHandler done: @escaping () -> Void) {
        DispatchQueue.main.async {
            NSApp.activate(ignoringOtherApps: true)
            if let s = r.notification.request.content.userInfo["url"] as? String, let u = URL(string: s), isOwn(u) {
                if let c = self.windows.first { c.showWindow(nil); c.load(u) }
            }
            done()
        }
    }
    func setBadge(from w: WebController, value: String) {
        badges[ObjectIdentifier(w)] = value.isEmpty || value == "0" ? nil : value
        refreshBadge()
    }
    private func refreshBadge() {
        let numbers = badges.values.compactMap(Int.init)
        NSApp.dockTile.badgeLabel = numbers.isEmpty ? (badges.isEmpty ? nil : "•") : String(numbers.reduce(0, +))
    }

    // MARK: About
    @objc func about() {
        let credits = NSAttributedString(string: "Agentúra AI modeliek: obsah, fanúšikovia, Instagram a asistent na jednom mieste.\nwww.fu-ne.app",
                                         attributes: [.font: NSFont.systemFont(ofSize: 11), .foregroundColor: NSColor.secondaryLabelColor])
        NSApp.orderFrontStandardAboutPanel(options: [
            .applicationName: "FU—NE",
            .applicationVersion: appVersion,
            .version: "macOS",
            .credits: credits,
            .init(rawValue: "Copyright"): "© 2026 FU—NE",
        ])
        NSApp.activate(ignoringOtherApps: true)
    }

    // MARK: Menus
    func buildMenu() {
        let main = NSMenu()
        func sub(_ title: String, _ items: [NSMenuItem]) -> NSMenu {
            let item = NSMenuItem(); main.addItem(item)
            let m = NSMenu(title: title)
            items.forEach(m.addItem)
            item.submenu = m
            return m
        }
        func item(_ t: String, _ a: Selector?, _ k: String = "", _ mods: NSEvent.ModifierFlags = .command, tag: Int = 0) -> NSMenuItem {
            let i = NSMenuItem(title: t, action: a, keyEquivalent: k)
            i.keyEquivalentModifierMask = mods
            i.tag = tag
            return i
        }

        _ = sub("FU—NE", [
            item("O aplikácii FU—NE", #selector(about)),
            item("Skontrolovať aktualizácie…", #selector(checkUpdatesMenu)),
            .separator(),
            item("Skryť FU—NE", #selector(NSApplication.hide(_:)), "h"),
            item("Skryť ostatné", #selector(NSApplication.hideOtherApplications(_:)), "h", [.command, .option]),
            item("Zobraziť všetko", #selector(NSApplication.unhideAllApplications(_:))),
            .separator(),
            item("Ukončiť FU—NE", #selector(NSApplication.terminate(_:)), "q"),
        ])
        _ = sub("Súbor", [
            item("Nové okno", #selector(newWindow(_:)), "n"),
            item("Nová karta prehliadača", #selector(BrowserWindowController.newPanelTab), "t"),
            item("Otvoriť adresu…", #selector(BrowserWindowController.openAddress), "l"),
            item("Zavrieť kartu prehliadača", #selector(BrowserWindowController.closePanelTab), "w", [.command, .option]),
            item("Zavrieť okno", #selector(NSWindow.performClose(_:)), "w"),
            .separator(),
            item("Kopírovať odkaz", #selector(BrowserWindowController.copyLink), "c", [.command, .shift]),
            item("Otvoriť v Safari", #selector(BrowserWindowController.openInBrowser), "o", [.command, .shift]),
            .separator(),
            item("Tlačiť…", #selector(BrowserWindowController.printPage), "p"),
        ])
        let find = NSMenuItem(title: "Hľadať", action: nil, keyEquivalent: "")
        let findMenu = NSMenu(title: "Hľadať")
        findMenu.addItem(item("Hľadať…", #selector(BrowserWindowController.showFind), "f"))
        findMenu.addItem(item("Hľadať ďalej", #selector(BrowserWindowController.findNext), "g"))
        findMenu.addItem(item("Hľadať predchádzajúce", #selector(BrowserWindowController.findPrevious), "g", [.command, .shift]))
        find.submenu = findMenu
        _ = sub("Upraviť", [
            item("Späť", Selector(("undo:")), "z"),
            item("Znova", Selector(("redo:")), "z", [.command, .shift]),
            .separator(),
            item("Vystrihnúť", #selector(NSText.cut(_:)), "x"),
            item("Kopírovať", #selector(NSText.copy(_:)), "c"),
            item("Vložiť", #selector(NSText.paste(_:)), "v"),
            item("Vybrať všetko", #selector(NSText.selectAll(_:)), "a"),
            .separator(),
            find,
        ])
        _ = sub("Zobraziť", [
            item("Zobraziť/skryť bočný panel", #selector(BrowserWindowController.toggleSidebarMenu), "s", [.command, .control]),
            item("Zobraziť/skryť prehliadač", #selector(BrowserWindowController.togglePanel), "b", [.command, .shift]),
            .separator(),
            item("Obnoviť", #selector(BrowserWindowController.reloadPage), "r"),
            .separator(),
            item("Zväčšiť", #selector(BrowserWindowController.zoomIn), "+"),
            item("Zmenšiť", #selector(BrowserWindowController.zoomOut), "-"),
            item("Skutočná veľkosť", #selector(BrowserWindowController.zoomReset), "0"),
            .separator(),
            item("Celá obrazovka", #selector(NSWindow.toggleFullScreen(_:)), "f", [.command, .control]),
        ])
        var go: [NSMenuItem] = [
            item("Späť", #selector(BrowserWindowController.goBack), "["),
            item("Dopredu", #selector(BrowserWindowController.goForward), "]"),
            item("Domov", #selector(BrowserWindowController.goHome), "h", [.command, .shift]),
            .separator(),
        ]
        for (n, s) in allSections.enumerated() {
            let key = n < mainSections.count ? String(n + 1) : ""
            let i = item(s.title, #selector(BrowserWindowController.goSection(_:)), key, .command, tag: n)
            i.image = symbol(s.symbol, s.title)
            go.append(i)
            if n == mainSections.count - 1 || n == mainSections.count + moreSections.count - 1 { go.append(.separator()) }
        }
        _ = sub("Prejsť", go)
        let win = sub("Okno", [
            item("Minimalizovať", #selector(NSWindow.performMiniaturize(_:)), "m"),
            item("Zväčšiť okno", #selector(NSWindow.performZoom(_:))),
            .separator(),
            item("Presunúť všetko dopredu", #selector(NSApplication.arrangeInFront(_:))),
        ])
        NSApp.windowsMenu = win
        let help = sub("Pomoc", [item("FU—NE na webe", #selector(openSite))])
        NSApp.helpMenu = help
        NSApp.mainMenu = main
    }
    @objc func openSite() { NSWorkspace.shared.open(site) }
}

let app = NSApplication.shared
let delegate = AppDelegate()
app.delegate = delegate
app.setActivationPolicy(.regular)
app.run()
