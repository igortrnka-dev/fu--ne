// The assistant at work in the browser panel. The FU—NE page (only our own site) posts a call
// ({id, action, args}) through the "funeBrowser" bridge; the panel does it and the answer goes back
// to the page, which hands it to the server (fune-app lib/ai/browser-tools.ts). Limits, kept here
// whatever the server asks: read only on Instagram, TikTok, Facebook and Threads; no typing into
// password or card fields; a click or Enter that sends, posts, pays or saves only with
// confirmed_by_user. A bar in the panel shows the assistant is working, with Stop.
import AppKit
import WebKit

/// Sites where the assistant only reads what is open (their rules forbid automated actions).
func isReadOnlyHost(_ url: URL?) -> Bool {
    guard let h = url?.host?.lowercased() else { return false }
    return ["instagram.com", "tiktok.com", "facebook.com", "threads.net", "threads.com"].contains { h == $0 || h.hasSuffix(".\($0)") }
}

let readScript = """
(() => {
  const vis = (el) => { const r = el.getBoundingClientRect(); const s = getComputedStyle(el); return r.width > 0 && r.height > 0 && s.visibility !== 'hidden' && s.display !== 'none'; };
  document.querySelectorAll('[data-fune-i]').forEach((e) => e.removeAttribute('data-fune-i'));
  const els = [...document.querySelectorAll('a[href], button, input:not([type=hidden]), textarea, select, [role=button], [role=link], [role=tab], [contenteditable=true]')].filter(vis).slice(0, 140);
  const elements = els.map((e, i) => {
    e.setAttribute('data-fune-i', String(i));
    const t = (e.innerText || e.value || e.getAttribute('aria-label') || e.placeholder || e.title || e.getAttribute('alt') || '').trim().replace(/\\s+/g, ' ').slice(0, 90);
    const o = { i, tag: e.tagName.toLowerCase(), text: t };
    if (e.type) o.type = e.type;
    if (e.href) o.href = String(e.href).slice(0, 180);
    return o;
  });
  const text = (document.body ? document.body.innerText : '').replace(/[ \\t]+/g, ' ').replace(/\\n{3,}/g, '\\n\\n').slice(0, 8000);
  return JSON.stringify({ url: location.href, title: document.title, text, elements });
})()
"""

func inspectScript(_ i: Int) -> String { """
(() => {
  const e = document.querySelector('[data-fune-i="\\(i)"]');
  if (!e) return JSON.stringify({ missing: true });
  const t = ((e.innerText || e.value || e.getAttribute('aria-label') || '') + '').toLowerCase();
  const submit = e.type === 'submit' || (e.tagName === 'BUTTON' && !!e.form && (e.getAttribute('type') || 'submit') === 'submit');
  const words = /(send|post|publish|share|pay|buy|order|checkout|subscribe|delete|remove|confirm|save|submit|sign up|odosla|zverejni|zdieľa|zdiela|zaplati|kúpi|kupi|objedna|zmaza|vymaza|potvrdi|ulož|uloz|registr)/;
  const ac = ((e.autocomplete || '') + ' ' + (e.name || '') + ' ' + (e.id || '')).toLowerCase();
  const secret = e.type === 'password' || /cc-|card|cvc|cvv|iban/.test(ac);
  const search = e.type === 'search' || /search|query|(^|\\b)q(\\b|$)|hľada|hlada/.test(ac) || !!e.closest('[role=search]');
  return JSON.stringify({ tag: e.tagName.toLowerCase(), commit: submit || words.test(t), secret, search });
})()
""" }

func clickScript(_ i: Int) -> String { """
(() => { const e = document.querySelector('[data-fune-i="\\(i)"]'); if (!e) return 'missing'; e.scrollIntoView({ block: 'center' }); e.click(); return 'ok'; })()
""" }

func typeScript(_ i: Int, _ text: String, submit: Bool) -> String {
    let t = (try? String(data: JSONSerialization.data(withJSONObject: [text]), encoding: .utf8)) ?? "[\"\"]"
    return """
(() => {
  const e = document.querySelector('[data-fune-i="\\(i)"]'); if (!e) return 'missing';
  const text = \(t)[0];
  e.scrollIntoView({ block: 'center' }); e.focus();
  if (e.isContentEditable) { document.execCommand('selectAll'); document.execCommand('insertText', false, text); }
  else {
    const proto = e.tagName === 'TEXTAREA' ? HTMLTextAreaElement.prototype : HTMLInputElement.prototype;
    const set = Object.getOwnPropertyDescriptor(proto, 'value').set; set.call(e, text);
    e.dispatchEvent(new Event('input', { bubbles: true })); e.dispatchEvent(new Event('change', { bubbles: true }));
  }
  if (\(submit ? "true" : "false")) {
    const k = { key: 'Enter', code: 'Enter', keyCode: 13, which: 13, bubbles: true };
    e.dispatchEvent(new KeyboardEvent('keydown', k)); e.dispatchEvent(new KeyboardEvent('keypress', k)); e.dispatchEvent(new KeyboardEvent('keyup', k));
    if (e.form) { e.form.requestSubmit ? e.form.requestSubmit() : e.form.submit(); }
  }
  return 'ok';
})()
"""
}

/// The bar over the panel while the assistant works there.
final class AgentBar: NSVisualEffectView {
    var onStop: (() -> Void)?
    let label = NSTextField(labelWithString: "Asistent pracuje v prehliadači")
    override init(frame: NSRect) {
        super.init(frame: frame)
        material = .hudWindow
        blendingMode = .withinWindow
        state = .active
        wantsLayer = true
        layer?.cornerRadius = 12
        layer?.borderWidth = 1
        layer?.borderColor = accent.withAlphaComponent(0.7).cgColor
        let icon = NSImageView(image: symbol("sparkles", "Asistent"))
        icon.contentTintColor = accent
        label.font = .systemFont(ofSize: 12.5, weight: .medium)
        label.textColor = .labelColor
        let stop = NSButton(title: "Zastaviť", target: self, action: #selector(stopTap))
        stop.bezelStyle = .rounded
        stop.controlSize = .small
        let row = NSStackView(views: [icon, label, stop])
        row.spacing = 8
        row.edgeInsets = NSEdgeInsets(top: 6, left: 10, bottom: 6, right: 8)
        row.translatesAutoresizingMaskIntoConstraints = false
        addSubview(row)
        NSLayoutConstraint.activate([row.leadingAnchor.constraint(equalTo: leadingAnchor), row.trailingAnchor.constraint(equalTo: trailingAnchor), row.topAnchor.constraint(equalTo: topAnchor), row.bottomAnchor.constraint(equalTo: bottomAnchor)])
    }
    required init?(coder: NSCoder) { fatalError() }
    @objc func stopTap() { onStop?() }
}

extension BrowserPanel {
    /// One call from the assistant. `done` gets a JSON-ready dictionary.
    func agent(_ action: String, _ args: [String: Any], done: @escaping ([String: Any]) -> Void) {
        if action == "reset" { agentStopped = false; done([:]); return }
        if agentStopped { done(["error": "The member pressed Stop in the browser. Don't use the browser again in this reply; tell them what you did so far."]); return }
        owner?.showPanel(true)
        showAgentBar()
        let finish: ([String: Any]) -> Void = { [weak self] r in self?.hideAgentBarSoon(); done(r) }
        guard let web = currentWeb else { finish(["error": "The browser has no tab."]); return }
        let readOnly = isReadOnlyHost(web.url)

        switch action {
        case "open":
            guard let s = args["url"] as? String, let u = URL(string: s), let sc = u.scheme?.lowercased(), ["http", "https"].contains(sc), u.host != nil else { finish(["error": "Give a full http(s) address."]); return }
            let tab: WKWebView
            if (args["new_tab"] as? Bool) == true || (web.url != nil && web.url?.scheme != "about") { tab = newTab(u).web } else { web.load(URLRequest(url: u)); tab = web }
            waitLoaded(tab) { finish(["url": tab.url?.absoluteString ?? s, "title": tab.title ?? ""]) }
        case "read":
            web.evaluateJavaScript(readScript) { v, e in
                guard let json = v as? String, let d = json.data(using: .utf8), var o = (try? JSONSerialization.jsonObject(with: d)) as? [String: Any] else { finish(["error": "The page can't be read: \(e?.localizedDescription ?? "no answer")."]); return }
                if readOnly { o["note"] = "Read only here: browser_click, browser_type and browser_scroll are off on this site." }
                finish(o)
            }
        case "look":
            let c = WKSnapshotConfiguration()
            c.snapshotWidth = NSNumber(value: min(1100, Double(web.bounds.width)))
            web.takeSnapshot(with: c) { img, _ in
                guard let img, let tiff = img.tiffRepresentation, let rep = NSBitmapImageRep(data: tiff), let jpg = rep.representation(using: .jpeg, properties: [.compressionFactor: 0.72]) else { finish(["error": "No screenshot."]); return }
                finish(["image": jpg.base64EncodedString(), "url": web.url?.absoluteString ?? "", "title": web.title ?? ""])
            }
        case "click", "type":
            if readOnly { finish(["error": "Read only on \(web.url?.host ?? "this site"): the assistant doesn't click or type on Instagram, TikTok or Facebook. Ask the member to do it."]); return }
            guard let i = (args["element"] as? NSNumber)?.intValue else { finish(["error": "Pass element (its number from browser_read)."]); return }
            let confirmed = (args["confirmed_by_user"] as? Bool) == true
            web.evaluateJavaScript(inspectScript(i)) { [weak self] v, _ in
                guard let self, let s = v as? String, let d = s.data(using: .utf8), let info = (try? JSONSerialization.jsonObject(with: d)) as? [String: Any] else { finish(["error": "That element can't be read; browser_read again."]); return }
                if info["missing"] != nil { finish(["error": "No element \(i) on the page now; browser_read again."]); return }
                if action == "type" {
                    if (info["secret"] as? Bool) == true { finish(["error": "That is a password or card field: the member types it themselves."]); return }
                    let submit = (args["submit"] as? Bool) == true
                    if submit, !confirmed, (info["search"] as? Bool) != true { finish(["error": "Pressing Enter here sends the form. Ask the member first, then pass confirmed_by_user."]); return }
                    let text = String((args["text"] as? String ?? "").prefix(4000))
                    web.evaluateJavaScript(typeScript(i, text, submit: submit)) { _, _ in self.waitLoaded(web, settle: 0.8) { finish(["ok": true, "url": web.url?.absoluteString ?? "", "title": web.title ?? ""]) } }
                } else {
                    if (info["commit"] as? Bool) == true, !confirmed { finish(["error": "This click sends, posts, pays or saves something. Ask the member first, then pass confirmed_by_user."]); return }
                    web.evaluateJavaScript(clickScript(i)) { _, _ in
                        // A link with target=_blank opens a new tab: report the tab that is shown now.
                        self.waitLoaded(self.currentWeb ?? web, settle: 1.0) { let w = self.currentWeb ?? web; finish(["ok": true, "url": w.url?.absoluteString ?? "", "title": w.title ?? ""]) }
                    }
                }
            }
        case "scroll":
            if readOnly { finish(["error": "Read only on this site: no scrolling for the assistant. Read what is open, or ask the member to scroll."]); return }
            let down = (args["direction"] as? String) != "up"
            web.evaluateJavaScript("window.scrollBy({ top: (\(down ? 1 : -1)) * innerHeight * 0.85, behavior: 'instant' }); Math.round(scrollY)") { v, _ in finish(["ok": true, "scrollY": v ?? 0]) }
        case "back":
            if web.canGoBack { web.goBack(); waitLoaded(web) { finish(["url": web.url?.absoluteString ?? "", "title": web.title ?? ""]) } } else { finish(["error": "There is no page to go back to."]) }
        default:
            finish(["error": "Unknown browser action \(action)."])
        }
    }

    /// Calls `then` once the page has loaded (or after 15 s), with a short settle for scripts.
    func waitLoaded(_ web: WKWebView, settle: Double = 0.6, then: @escaping () -> Void) {
        let start = Date()
        func tick() {
            if (!web.isLoading && Date().timeIntervalSince(start) > settle) || Date().timeIntervalSince(start) > 15 { then(); return }
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.2, execute: tick)
        }
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.25, execute: tick)
    }
}
