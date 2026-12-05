// The built-in browser: a panel on the right of the FU—NE window (⌘⇧B) with tabs, an address bar,
// back / forward / reload and "Open in Safari". Links that leave FU—NE (Fanvue, Instagram, TikTok,
// Pinterest, help pages) open here instead of in Safari. Sign-ins stay (WebKit's persistent store),
// downloads go to ~/Downloads, and a photo or video can be dragged from here into FU—NE.
import AppKit
import WebKit

/// A plain Safari user agent: sites see a normal browser.
let panelUserAgent = "Version/26.0 Safari/605.1.15"

/// What a new tab shows: a few places the team uses, and the address bar ready to type.
let startPage = """
<!doctype html><html><head><meta charset="utf-8"><meta name="viewport" content="width=device-width">
<style>
:root{color-scheme:dark}*{box-sizing:border-box}body{margin:0;min-height:100vh;display:grid;place-items:center;background:#161719;color:#E1E4DE;font:15px -apple-system,system-ui,sans-serif}
main{width:min(560px,92vw);text-align:center}h1{font-weight:500;font-size:22px;letter-spacing:-.02em;margin:0 0 6px}p{margin:0 0 26px;color:#8E8F96;font-size:13.5px}
.g{display:grid;grid-template-columns:repeat(3,1fr);gap:10px}a{display:grid;gap:6px;place-items:center;padding:16px 8px;border-radius:14px;background:#1E1F22;color:#E1E4DE;text-decoration:none;box-shadow:inset 0 0 0 1px #2A2B2F;transition:background .15s,box-shadow .15s}
a:hover{background:#232427;box-shadow:inset 0 0 0 1px #26B265}b{display:grid;place-items:center;width:38px;height:38px;border-radius:11px;font-size:17px;background:#26B26522;color:#26B265}
</style></head><body><main><h1>Prehliadač</h1><p>Napíš adresu hore, alebo otvor:</p><div class="g">
<a href="https://www.instagram.com/"><b>IG</b>Instagram</a><a href="https://www.tiktok.com/"><b>TT</b>TikTok</a><a href="https://www.pinterest.com/"><b>P</b>Pinterest</a>
<a href="https://www.fanvue.com/"><b>F</b>Fanvue</a><a href="https://www.google.com/"><b>G</b>Google</a><a href="https://www.youtube.com/"><b>YT</b>YouTube</a>
</div></main></body></html>
"""

/// Text from the address bar as a URL: an address (https:// is added) or a Google search.
func addressURL(_ text: String) -> URL? {
    let t = text.trimmingCharacters(in: .whitespacesAndNewlines)
    if t.isEmpty { return nil }
    if let u = URL(string: t), let s = u.scheme?.lowercased(), ["http", "https"].contains(s), u.host != nil { return u }
    if !t.contains(" "), t.contains("."), let u = URL(string: "https://\(t)"), u.host != nil { return u }
    var c = URLComponents(string: "https://www.google.com/search")!
    c.queryItems = [URLQueryItem(name: "q", value: t)]
    return c.url
}

/// Downloads from the browser panel: to ~/Downloads, a number added when the name is taken.
final class PanelDownloads: NSObject, WKDownloadDelegate {
    static let shared = PanelDownloads()
    func download(_ download: WKDownload, decideDestinationUsing response: URLResponse, suggestedFilename: String, completionHandler: @escaping (URL?) -> Void) {
        let dir = FileManager.default.urls(for: .downloadsDirectory, in: .userDomainMask)[0]
        var url = dir.appendingPathComponent(suggestedFilename.isEmpty ? "Stiahnuté" : suggestedFilename)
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
}

/// One tab: its web view and the button in the tab strip.
final class PanelTab {
    let web: WKWebView
    let button = NSButton()
    var observers: [NSKeyValueObservation] = []
    init(web: WKWebView) { self.web = web }
}

final class BrowserPanel: NSViewController, WKNavigationDelegate, WKUIDelegate, NSTextFieldDelegate {
    weak var owner: BrowserWindowController?
    private(set) var tabs: [PanelTab] = []
    private var current: PanelTab?
    let address = NSTextField()
    private let strip = NSStackView()
    private let holder = NSView()
    private let progress = ProgressBar()
    private var backButton: NSButton!
    private var forwardButton: NSButton!
    private var progressObservers: [NSKeyValueObservation] = []
    /// The assistant's work here (browser-agent.swift): Stop, and the bar that shows it is working.
    var agentStopped = false
    let agentBar = AgentBar()
    private var agentHide: DispatchWorkItem?
    var currentWeb: WKWebView? { current?.web }

    override func loadView() {
        let root = NSView()
        root.wantsLayer = true
        root.layer?.backgroundColor = ink.cgColor

        func button(_ name: String, _ tip: String, _ action: Selector) -> NSButton {
            let b = NSButton(image: symbol(name, tip), target: self, action: action)
            b.bezelStyle = .texturedRounded
            b.isBordered = false
            b.toolTip = tip
            b.contentTintColor = .secondaryLabelColor
            b.setContentHuggingPriority(.required, for: .horizontal)
            return b
        }
        backButton = button("chevron.left", "Späť", #selector(back))
        forwardButton = button("chevron.right", "Dopredu", #selector(forward))
        let reload = button("arrow.clockwise", "Obnoviť", #selector(reloadTap))
        let safari = button("safari", "Otvoriť v Safari", #selector(openInSafari))
        let close = button("xmark", "Zavrieť prehliadač (⌘⇧B)", #selector(closePanel))

        address.placeholderString = "Hľadať alebo zadať adresu"
        address.bezelStyle = .roundedBezel
        address.focusRingType = .none
        address.font = .systemFont(ofSize: 13)
        address.lineBreakMode = .byTruncatingTail
        address.usesSingleLineMode = true
        address.delegate = self
        address.target = self
        address.action = #selector(go)
        address.setContentHuggingPriority(.defaultLow, for: .horizontal)

        let bar = NSStackView(views: [backButton, forwardButton, reload, address, safari, close])
        bar.spacing = 6
        bar.edgeInsets = NSEdgeInsets(top: 8, left: 10, bottom: 6, right: 10)

        strip.spacing = 4
        strip.alignment = .centerY
        strip.edgeInsets = NSEdgeInsets(top: 0, left: 10, bottom: 6, right: 10)
        let plus = button("plus", "Nová karta (⌘T)", #selector(newTabTap))
        let tabsRow = NSStackView(views: [strip, plus])
        tabsRow.spacing = 2
        tabsRow.edgeInsets = NSEdgeInsets(top: 0, left: 0, bottom: 0, right: 10)
        let scroll = NSScrollView()
        scroll.hasHorizontalScroller = false
        scroll.drawsBackground = false
        scroll.documentView = tabsRow
        tabsRow.translatesAutoresizingMaskIntoConstraints = false

        let line = NSBox()
        line.boxType = .separator

        agentBar.isHidden = true
        agentBar.onStop = { [weak self] in
            self?.agentStopped = true
            self?.currentWeb?.stopLoading()
            self?.agentBar.isHidden = true
        }
        for v in [bar, scroll, line, holder, progress, agentBar] as [NSView] {
            v.translatesAutoresizingMaskIntoConstraints = false
            root.addSubview(v)
        }
        let top = root.safeAreaLayoutGuide.topAnchor
        NSLayoutConstraint.activate([
            bar.topAnchor.constraint(equalTo: top),
            bar.leadingAnchor.constraint(equalTo: root.leadingAnchor),
            bar.trailingAnchor.constraint(equalTo: root.trailingAnchor),
            scroll.topAnchor.constraint(equalTo: bar.bottomAnchor),
            scroll.leadingAnchor.constraint(equalTo: root.leadingAnchor),
            scroll.trailingAnchor.constraint(equalTo: root.trailingAnchor),
            scroll.heightAnchor.constraint(equalToConstant: 30),
            tabsRow.topAnchor.constraint(equalTo: scroll.contentView.topAnchor),
            tabsRow.leadingAnchor.constraint(equalTo: scroll.contentView.leadingAnchor),
            tabsRow.heightAnchor.constraint(equalToConstant: 30),
            line.topAnchor.constraint(equalTo: scroll.bottomAnchor),
            line.leadingAnchor.constraint(equalTo: root.leadingAnchor),
            line.trailingAnchor.constraint(equalTo: root.trailingAnchor),
            holder.topAnchor.constraint(equalTo: line.bottomAnchor),
            holder.leadingAnchor.constraint(equalTo: root.leadingAnchor),
            holder.trailingAnchor.constraint(equalTo: root.trailingAnchor),
            holder.bottomAnchor.constraint(equalTo: root.bottomAnchor),
            progress.topAnchor.constraint(equalTo: line.bottomAnchor),
            progress.leadingAnchor.constraint(equalTo: root.leadingAnchor),
            progress.trailingAnchor.constraint(equalTo: root.trailingAnchor),
            progress.heightAnchor.constraint(equalToConstant: 2.5),
            agentBar.topAnchor.constraint(equalTo: line.bottomAnchor, constant: 10),
            agentBar.centerXAnchor.constraint(equalTo: root.centerXAnchor),
        ])
        view = root

        // The tabs open last time come back.
        let saved = (UserDefaults.standard.array(forKey: "panelTabs") as? [String] ?? []).compactMap(URL.init(string:))
        if saved.isEmpty { newTab(nil) } else { saved.forEach { newTab($0, select: false) }; select(tabs[min(UserDefaults.standard.integer(forKey: "panelTab"), tabs.count - 1)]) }
    }

    // MARK: Tabs
    private func makeWeb(_ config: WKWebViewConfiguration? = nil) -> WKWebView {
        let c = config ?? {
            let c = WKWebViewConfiguration()
            c.websiteDataStore = .default()
            c.applicationNameForUserAgent = panelUserAgent
            c.mediaTypesRequiringUserActionForPlayback = .all
            c.preferences.javaScriptCanOpenWindowsAutomatically = false
            c.preferences.isElementFullscreenEnabled = true
            return c
        }()
        let w = WKWebView(frame: .zero, configuration: c)
        w.navigationDelegate = self
        w.uiDelegate = self
        w.allowsBackForwardNavigationGestures = true
        w.allowsMagnification = true
        w.underPageBackgroundColor = ink
        return w
    }

    @discardableResult
    func newTab(_ url: URL?, select pick: Bool = true, config: WKWebViewConfiguration? = nil) -> PanelTab {
        let t = PanelTab(web: makeWeb(config))
        t.button.bezelStyle = .recessed
        t.button.setButtonType(.pushOnPushOff)
        t.button.font = .systemFont(ofSize: 12)
        t.button.lineBreakMode = .byTruncatingTail
        t.button.target = self
        t.button.action = #selector(tabTap(_:))
        t.button.title = "Nová karta"
        t.button.toolTip = "Kliknutím s ⌥ kartu zavrieš"
        t.button.widthAnchor.constraint(lessThanOrEqualToConstant: 170).isActive = true
        t.button.widthAnchor.constraint(greaterThanOrEqualToConstant: 70).isActive = true
        let menu = NSMenu()
        menu.addItem(withTitle: "Zavrieť kartu", action: #selector(closeTabMenu(_:)), keyEquivalent: "").target = self
        menu.addItem(withTitle: "Otvoriť v Safari", action: #selector(safariTabMenu(_:)), keyEquivalent: "").target = self
        menu.items.forEach { $0.representedObject = t }
        t.button.menu = menu
        t.observers = [
            t.web.observe(\.title) { [weak self, weak t] w, _ in t?.button.title = (w.title?.isEmpty == false ? w.title! : (w.url?.host ?? "Nová karta")); self?.save() },
            t.web.observe(\.url) { [weak self, weak t] w, _ in
                guard let self, let t, t === self.current else { return }
                self.showAddress(w.url)
                self.save()
            },
            t.web.observe(\.canGoBack) { [weak self] _, _ in self?.refreshButtons() },
            t.web.observe(\.canGoForward) { [weak self] _, _ in self?.refreshButtons() },
        ]
        tabs.append(t)
        strip.addArrangedSubview(t.button)
        if let url { t.web.load(URLRequest(url: url)) } else if config == nil { t.web.loadHTMLString(startPage, baseURL: nil) }
        if pick { select(t) }
        if url == nil && config == nil && pick { DispatchQueue.main.async { self.view.window?.makeFirstResponder(self.address) } }
        save()
        return t
    }

    func select(_ t: PanelTab) {
        current?.web.removeFromSuperview()
        current = t
        for x in tabs { x.button.state = x === t ? .on : .off }
        t.web.translatesAutoresizingMaskIntoConstraints = false
        holder.addSubview(t.web)
        NSLayoutConstraint.activate([
            t.web.topAnchor.constraint(equalTo: holder.topAnchor),
            t.web.leadingAnchor.constraint(equalTo: holder.leadingAnchor),
            t.web.trailingAnchor.constraint(equalTo: holder.trailingAnchor),
            t.web.bottomAnchor.constraint(equalTo: holder.bottomAnchor),
        ])
        progressObservers = [
            t.web.observe(\.estimatedProgress) { [weak self] w, _ in self?.progress.value = w.estimatedProgress },
            t.web.observe(\.isLoading) { [weak self] w, _ in self?.progress.show(w.isLoading) },
        ]
        progress.show(t.web.isLoading)
        showAddress(t.web.url)
        refreshButtons()
        UserDefaults.standard.set(tabs.firstIndex { $0 === t } ?? 0, forKey: "panelTab")
    }

    func close(_ t: PanelTab) {
        guard let i = tabs.firstIndex(where: { $0 === t }) else { return }
        t.web.stopLoading()
        t.web.removeFromSuperview()
        t.button.removeFromSuperview()
        t.observers = []
        tabs.remove(at: i)
        if tabs.isEmpty { newTab(nil); owner?.showPanel(false); return }
        if current === t { select(tabs[min(i, tabs.count - 1)]) }
        save()
    }

    private func save() {
        UserDefaults.standard.set(tabs.compactMap { $0.web.url?.absoluteString }.filter { $0.hasPrefix("http") }, forKey: "panelTabs")
    }
    private func showAddress(_ u: URL?) {
        if view.window?.firstResponder == address.currentEditor() { return }
        address.stringValue = u.map { $0.scheme?.hasPrefix("http") == true ? $0.absoluteString : "" } ?? ""
    }
    private func refreshButtons() {
        backButton.isEnabled = current?.web.canGoBack ?? false
        forwardButton.isEnabled = current?.web.canGoForward ?? false
    }

    /// Opens an address in a new tab (links from FU—NE) and shows the panel.
    func open(_ url: URL) {
        if let t = current, t.web.url == nil || t.web.url?.scheme == "about" { t.web.load(URLRequest(url: url)) } else { newTab(url) }
        owner?.showPanel(true)
    }
    func focusAddress() { view.window?.makeFirstResponder(address) }

    func showAgentBar() {
        agentHide?.cancel()
        agentBar.isHidden = false
    }
    /// The bar stays a few seconds after the last step, so a run of steps doesn't make it blink.
    func hideAgentBarSoon() {
        agentHide?.cancel()
        let w = DispatchWorkItem { [weak self] in self?.agentBar.isHidden = true }
        agentHide = w
        DispatchQueue.main.asyncAfter(deadline: .now() + 6, execute: w)
    }

    @objc func tabTap(_ b: NSButton) {
        guard let t = tabs.first(where: { $0.button === b }) else { return }
        if NSEvent.modifierFlags.contains(.option) { close(t) } else { select(t) }
    }
    @objc func closeTabMenu(_ i: NSMenuItem) { if let t = i.representedObject as? PanelTab { close(t) } }
    @objc func safariTabMenu(_ i: NSMenuItem) { if let t = i.representedObject as? PanelTab, let u = t.web.url, u.scheme?.hasPrefix("http") == true { NSWorkspace.shared.open(u) } }
    @objc func newTabTap() { newTab(nil) }
    @objc func closeCurrentTab() { if let t = current { close(t) } }
    @objc func back() { current?.web.goBack() }
    @objc func forward() { current?.web.goForward() }
    @objc func reloadTap() { current?.web.reload() }
    @objc func go() {
        guard let u = addressURL(address.stringValue) else { return }
        current?.web.load(URLRequest(url: u))
        view.window?.makeFirstResponder(current?.web)
    }
    @objc func openInSafari() { if let u = current?.web.url, u.scheme?.hasPrefix("http") == true { NSWorkspace.shared.open(u) } }
    @objc func closePanel() { owner?.showPanel(false) }

    // MARK: Navigation
    func webView(_ webView: WKWebView, decidePolicyFor action: WKNavigationAction, decisionHandler: @escaping (WKNavigationActionPolicy) -> Void) {
        if action.shouldPerformDownload { decisionHandler(.download); return }
        guard let url = action.request.url, let scheme = url.scheme?.lowercased() else { decisionHandler(.allow); return }
        if !["http", "https", "about", "blob", "data"].contains(scheme) {
            NSWorkspace.shared.open(url) // mailto:, tel:, app links
            decisionHandler(.cancel)
            return
        }
        // ⌘-click: a new tab.
        if action.navigationType == .linkActivated, action.modifierFlags.contains(.command), action.targetFrame?.isMainFrame == true {
            decisionHandler(.cancel)
            newTab(url, select: false)
            return
        }
        decisionHandler(.allow)
    }
    func webView(_ webView: WKWebView, decidePolicyFor response: WKNavigationResponse, decisionHandler: @escaping (WKNavigationResponsePolicy) -> Void) {
        if !response.canShowMIMEType { decisionHandler(.download); return }
        if let http = response.response as? HTTPURLResponse, let d = http.value(forHTTPHeaderField: "Content-Disposition"), d.lowercased().hasPrefix("attachment") {
            decisionHandler(.download)
            return
        }
        decisionHandler(.allow)
    }
    func webView(_ webView: WKWebView, navigationAction: WKNavigationAction, didBecome download: WKDownload) { download.delegate = PanelDownloads.shared }
    func webView(_ webView: WKWebView, navigationResponse: WKNavigationResponse, didBecome download: WKDownload) { download.delegate = PanelDownloads.shared }
    func webViewWebContentProcessDidTerminate(_ webView: WKWebView) { webView.reload() }

    /// target="_blank" and window.open: a new tab (a sign-in popup keeps its opener).
    func webView(_ webView: WKWebView, createWebViewWith c: WKWebViewConfiguration, for action: WKNavigationAction, windowFeatures: WKWindowFeatures) -> WKWebView? {
        let t = newTab(nil, config: c)
        return t.web
    }
    func webViewDidClose(_ webView: WKWebView) { if let t = tabs.first(where: { $0.web === webView }) { close(t) } }

    // MARK: Page dialogs, uploads, camera and microphone
    func webView(_ webView: WKWebView, runOpenPanelWith p: WKOpenPanelParameters, initiatedByFrame frame: WKFrameInfo, completionHandler: @escaping ([URL]?) -> Void) {
        let panel = NSOpenPanel()
        panel.canChooseFiles = true
        panel.canChooseDirectories = p.allowsDirectories
        panel.allowsMultipleSelection = p.allowsMultipleSelection
        guard let w = view.window else { completionHandler(panel.runModal() == .OK ? panel.urls : nil); return }
        panel.beginSheetModal(for: w) { completionHandler($0 == .OK ? panel.urls : nil) }
    }
    func webView(_ webView: WKWebView, requestMediaCapturePermissionFor origin: WKSecurityOrigin, initiatedByFrame frame: WKFrameInfo, type: WKMediaCaptureType, decisionHandler: @escaping (WKPermissionDecision) -> Void) {
        decisionHandler(.prompt)
    }
    func webView(_ webView: WKWebView, runJavaScriptAlertPanelWithMessage message: String, initiatedByFrame frame: WKFrameInfo, completionHandler: @escaping () -> Void) {
        let a = NSAlert()
        a.messageText = frame.securityOrigin.host
        a.informativeText = message
        a.addButton(withTitle: "OK")
        guard let w = view.window else { a.runModal(); completionHandler(); return }
        a.beginSheetModal(for: w) { _ in completionHandler() }
    }
    func webView(_ webView: WKWebView, runJavaScriptConfirmPanelWithMessage message: String, initiatedByFrame frame: WKFrameInfo, completionHandler: @escaping (Bool) -> Void) {
        let a = NSAlert()
        a.messageText = frame.securityOrigin.host
        a.informativeText = message
        a.addButton(withTitle: "OK")
        a.addButton(withTitle: "Zrušiť")
        guard let w = view.window else { completionHandler(a.runModal() == .alertFirstButtonReturn); return }
        a.beginSheetModal(for: w) { completionHandler($0 == .alertFirstButtonReturn) }
    }

    func control(_ control: NSControl, textView: NSTextView, doCommandBy sel: Selector) -> Bool {
        if sel == #selector(NSResponder.cancelOperation(_:)) {
            showAddressForce()
            view.window?.makeFirstResponder(current?.web)
            return true
        }
        return false
    }
    private func showAddressForce() { address.stringValue = current?.web.url.map { $0.scheme?.hasPrefix("http") == true ? $0.absoluteString : "" } ?? "" }
}
