import SwiftUI
import UIKit
import WebKit

/// A small browser. Inside our own app the translation can float anywhere, with no black box.
@MainActor
final class Browser: NSObject, ObservableObject, WKNavigationDelegate, WKUIDelegate {
    @Published var address = ""
    @Published private(set) var loading = false
    @Published private(set) var canGoBack = false
    @Published private(set) var expanded = false
    /// Where the video is, as a fraction of the screen, measured from the top left.
    var onFocus: ((ReadRegion?) -> Void)?

    let web: WKWebView
    private var poll: Timer?

    override init() {
        let configuration = WKWebViewConfiguration()
        configuration.allowsInlineMediaPlayback = true
        configuration.preferences.isElementFullscreenEnabled = true
        configuration.userContentController.addUserScript(WKUserScript(
            source: Self.script, injectionTime: .atDocumentEnd, forMainFrameOnly: false, in: .defaultClient))
        web = WKWebView(frame: .zero, configuration: configuration)
        super.init()
        web.navigationDelegate = self
        web.uiDelegate = self
        web.allowsBackForwardNavigationGestures = true
        web.scrollView.contentInsetAdjustmentBehavior = .never
    }

    func start() {
        if web.url == nil { open("https://www.google.com") }
        poll?.invalidate()
        poll = Timer.scheduledTimer(withTimeInterval: 0.7, repeats: true) { [weak self] _ in
            Task { @MainActor in self?.findVideo() }
        }
    }

    func stop() {
        poll?.invalidate()
        poll = nil
        if expanded { toggleExpanded() }
        web.pauseAllMediaPlayback(completionHandler: nil)
        onFocus?(nil)
    }

    func open(_ text: String) {
        let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return }
        var url: URL?
        if trimmed.contains("://") {
            url = URL(string: trimmed)
        } else if trimmed.contains("."), !trimmed.contains(" ") {
            url = URL(string: "https://" + trimmed)
        }
        if url == nil {
            var search = URLComponents(string: "https://www.google.com/search")!
            search.queryItems = [URLQueryItem(name: "q", value: trimmed)]
            url = search.url
        }
        if let url { web.load(URLRequest(url: url)) }
    }

    func toggleExpanded() {
        expanded.toggle()
        run("window.__lts && window.__lts.expand(\(expanded))")
        web.window?.windowScene?.requestGeometryUpdate(
            .iOS(interfaceOrientations: expanded ? .landscapeRight : .portrait)) { _ in }
    }

    func clearData() {
        WKWebsiteDataStore.default().removeData(ofTypes: WKWebsiteDataStore.allWebsiteDataTypes(), modifiedSince: .distantPast) {}
    }

    private func run(_ script: String) {
        web.evaluateJavaScript(script, in: nil, in: .defaultClient) { _ in }
    }

    private func findVideo() {
        web.evaluateJavaScript("window.__lts ? window.__lts.rect() : null", in: nil, in: .defaultClient) { [weak self] result in
            var box: [Double]?
            if case .success(let value) = result { box = (value as? [NSNumber])?.map(\.doubleValue) }
            Task { @MainActor in self?.report(box) }
        }
    }

    private func report(_ box: [Double]?) {
        guard let box, box.count == 4, let window = web.window, window.bounds.width > 0 else {
            onFocus?(nil)
            return
        }
        let r = web.convert(CGRect(x: box[0], y: box[1], width: box[2], height: box[3]), to: window).intersection(window.bounds)
        guard !r.isNull, r.width > 80, r.height > 60 else {
            onFocus?(nil)
            return
        }
        onFocus?(ReadRegion(x: r.minX / window.bounds.width, y: r.minY / window.bounds.height,
                            width: r.width / window.bounds.width, height: r.height / window.bounds.height))
    }

    private func update() {
        canGoBack = web.canGoBack
        address = web.url?.absoluteString ?? address
    }

    // MARK: WebKit

    func webView(_ webView: WKWebView, didStartProvisionalNavigation navigation: WKNavigation!) { loading = true }

    func webView(_ webView: WKWebView, didCommit navigation: WKNavigation!) {
        if expanded { toggleExpanded() }
        update()
    }

    func webView(_ webView: WKWebView, didFinish navigation: WKNavigation!) {
        loading = false
        update()
    }

    func webView(_ webView: WKWebView, didFail navigation: WKNavigation!, withError error: Error) { loading = false }

    func webView(_ webView: WKWebView, didFailProvisionalNavigation navigation: WKNavigation!, withError error: Error) { loading = false }

    func webView(_ webView: WKWebView, decidePolicyFor navigationAction: WKNavigationAction) async -> WKNavigationActionPolicy {
        let scheme = navigationAction.request.url?.scheme?.lowercased() ?? ""
        return ["http", "https", "about", "blob", "data"].contains(scheme) ? .allow : .cancel
    }

    /// Links meant for a new tab open here; pop-ups that no link asked for are dropped.
    func webView(_ webView: WKWebView, createWebViewWith configuration: WKWebViewConfiguration,
                 for navigationAction: WKNavigationAction, windowFeatures: WKWindowFeatures) -> WKWebView? {
        if navigationAction.navigationType == .linkActivated { webView.load(navigationAction.request) }
        return nil
    }

    private static let script = """
    (() => {
      let saved = [];
      const pick = () => {
        let best = null, top = 0;
        for (const e of document.querySelectorAll('video,iframe')) {
          const r = e.getBoundingClientRect();
          const w = Math.min(r.right, innerWidth) - Math.max(r.left, 0), h = Math.min(r.bottom, innerHeight) - Math.max(r.top, 0);
          if (w < 120 || h < 80) continue;
          const video = e.tagName === 'VIDEO';
          const score = w * h * (video ? 3 : 1) * (video && !e.paused ? 4 : 1);
          if (score > top) { top = score; best = e; }
        }
        return best;
      };
      const restore = () => {
        for (const [e, css, controls] of saved) { e.style.cssText = css; if (controls !== null) e.controls = controls; }
        saved = [];
      };
      const expand = on => {
        restore();
        if (!on) { for (const f of document.querySelectorAll('iframe')) f.contentWindow?.postMessage({ __lts: false }, '*'); return; }
        const e = pick();
        if (!e) return;
        const video = e.tagName === 'VIDEO';
        saved.push([e, e.style.cssText, video ? e.controls : null]);
        for (let p = e.parentElement; p; p = p.parentElement) {
          saved.push([p, p.style.cssText, null]);
          for (const k of ['transform', 'filter', 'perspective', 'contain', 'backdrop-filter']) p.style.setProperty(k, 'none', 'important');
          p.style.setProperty('will-change', 'auto', 'important');
          p.style.setProperty('overflow', 'visible', 'important');
          p.style.setProperty('z-index', '2147483647', 'important');
        }
        const s = { position: 'fixed', left: '0', top: '0', right: 'auto', bottom: 'auto', width: '100vw', height: '100vh', 'max-width': 'none',
          'max-height': 'none', margin: '0', transform: 'none', 'z-index': '2147483647', background: '#000', 'object-fit': 'contain' };
        for (const k in s) e.style.setProperty(k, s[k], 'important');
        if (video) e.controls = true; else e.contentWindow?.postMessage({ __lts: true }, '*');
      };
      const rect = () => {
        const e = pick();
        if (!e || e.webkitDisplayingFullscreen) return null;
        const r = e.getBoundingClientRect(), v = window.visualViewport, z = v ? v.scale : 1;
        return [(r.left - (v ? v.offsetLeft : 0)) * z, (r.top - (v ? v.offsetTop : 0)) * z, r.width * z, r.height * z];
      };
      window.addEventListener('message', m => { if (m.data && typeof m.data.__lts === 'boolean' && window !== top) expand(m.data.__lts); });
      window.__lts = { expand, rect };
    })();
    """
}

struct WebContainer: UIViewRepresentable {
    let web: WKWebView
    func makeUIView(context: Context) -> WKWebView { web }
    func updateUIView(_ uiView: WKWebView, context: Context) {}
}

struct BrowserScreen: View {
    @EnvironmentObject private var model: AppModel
    @ObservedObject var browser: Browser
    @State private var typing = ""
    @State private var showingStyle = false
    @FocusState private var editing: Bool

    var body: some View {
        VStack(spacing: 0) {
            if !browser.expanded { bar }
            WebContainer(web: browser.web)
                .ignoresSafeArea(edges: browser.expanded ? .all : .bottom)
        }
        .background(browser.expanded ? Color.black : Color(.systemBackground))
        .overlay(alignment: .topTrailing) {
            if browser.expanded {
                Button { browser.toggleExpanded() } label: {
                    Image(systemName: "arrow.down.right.and.arrow.up.left")
                        .padding(12)
                        .background(.black.opacity(0.4), in: Circle())
                        .foregroundStyle(.white.opacity(0.8))
                }
                .padding(8)
                .accessibilityLabel("ออกจากเต็มจอ")
            }
        }
        .statusBarHidden(browser.expanded)
        .persistentSystemOverlays(browser.expanded ? .hidden : .automatic)
        .onAppear {
            browser.start()
            model.overlay.show()
        }
        .onChange(of: browser.address) { _, new in if !editing { typing = new } }
        .sheet(isPresented: $showingStyle) { style.presentationDetents([.medium]) }
    }

    private var bar: some View {
        VStack(spacing: 8) {
            HStack(spacing: 14) {
                Button { model.closeBrowser() } label: { Image(systemName: "xmark") }.accessibilityLabel("ปิดเบราว์เซอร์")
                Button { browser.web.goBack() } label: { Image(systemName: "chevron.left") }
                    .disabled(!browser.canGoBack).accessibilityLabel("ย้อนกลับ")
                TextField("พิมพ์ชื่อเว็บหรือคำค้น", text: $typing)
                    .textFieldStyle(.roundedBorder)
                    .keyboardType(.webSearch)
                    .textInputAutocapitalization(.never)
                    .autocorrectionDisabled()
                    .focused($editing)
                    .submitLabel(.go)
                    .onSubmit { browser.open(typing) }
                Button { browser.web.reload() } label: { Image(systemName: browser.loading ? "ellipsis" : "arrow.clockwise") }
                    .accessibilityLabel("โหลดใหม่")
            }
            HStack {
                Label(model.capturing ? "หยุดแปล" : "เริ่มแปล", systemImage: model.capturing ? "stop.circle.fill" : "record.circle")
                    .foregroundStyle(model.capturing ? Color.red : Color.accentColor)
                    .overlay { BroadcastButton() }
                Spacer()
                Button { showingStyle = true } label: { Label("แถบคำแปล", systemImage: "textformat.size") }
                Spacer()
                Button { browser.toggleExpanded() } label: { Label("เต็มจอ", systemImage: "arrow.up.left.and.arrow.down.right") }
            }
            .font(.subheadline)
        }
        .padding(.horizontal, 14)
        .padding(.vertical, 8)
    }

    private var style: some View {
        Form {
            Section {
                LabeledContent("ขนาดตัวอักษร") { Slider(value: $model.overlayFont, in: 14...36, step: 1) }
                LabeledContent("ความทึบพื้นหลัง") { Slider(value: $model.overlayShade, in: 0...0.9, step: 0.1) }
                Button("วางกลับที่เดิม") { model.overlay.resetPosition() }
            } footer: {
                Text("ลากแถบคำแปลไปตรงไหนก็ได้ แนวตั้งกับแนวนอนจำตำแหน่งแยกกัน แต่อย่าวางทับซับเดิม เพราะแอปจะมองไม่เห็นซับ")
            }
            Section { Button("ล้างประวัติและคุกกี้ของเบราว์เซอร์", role: .destructive) { browser.clearData() } }
        }
    }
}

/// The translation inside our browser. It lives in its own window so that it stays above full-screen video.
@MainActor
final class SubtitleOverlay {
    private final class PassthroughWindow: UIWindow {
        override func hitTest(_ point: CGPoint, with event: UIEvent?) -> UIView? {
            let hit = super.hitTest(point, with: event)
            return hit === rootViewController?.view || hit === self ? nil : hit
        }
    }

    private final class Controller: UIViewController {
        let box = UIView()
        let label = UILabel()
        var fontSize: CGFloat = 22 { didSet { view.setNeedsLayout() } }

        override func viewDidLoad() {
            super.viewDidLoad()
            view.backgroundColor = .clear
            box.layer.cornerRadius = 8
            label.numberOfLines = 4
            label.layer.shadowColor = UIColor.black.cgColor
            label.layer.shadowOpacity = 1
            label.layer.shadowRadius = 2
            label.layer.shadowOffset = .zero
            label.textAlignment = .center
            label.adjustsFontSizeToFitWidth = true
            label.minimumScaleFactor = 0.6
            box.addSubview(label)
            view.addSubview(box)
            box.addGestureRecognizer(UIPanGestureRecognizer(target: self, action: #selector(drag)))
        }

        override var supportedInterfaceOrientations: UIInterfaceOrientationMask { .all }

        private var key: String { view.bounds.width > view.bounds.height ? "overlayWide" : "overlayTall" }

        /// Centre of the box as a fraction of the screen.
        private var position: CGPoint {
            get {
                let saved = UserDefaults.standard.array(forKey: key) as? [Double]
                if let saved, saved.count == 2 { return CGPoint(x: saved[0], y: saved[1]) }
                return CGPoint(x: 0.5, y: view.bounds.width > view.bounds.height ? 0.72 : 0.55)
            }
            set { UserDefaults.standard.set([Double(newValue.x), Double(newValue.y)], forKey: key) }
        }

        func setText(_ text: String) {
            box.isHidden = text.isEmpty
            label.attributedText = NSAttributedString(string: text, attributes: [
                .font: UIFont.systemFont(ofSize: fontSize, weight: .semibold), .foregroundColor: UIColor.white,
            ])
            label.textAlignment = .center
            view.setNeedsLayout()
        }

        override func viewDidLayoutSubviews() {
            super.viewDidLayoutSubviews()
            let area = view.bounds
            guard area.width > 0 else { return }
            let fit = label.sizeThatFits(CGSize(width: area.width * 0.86, height: .greatestFiniteMagnitude))
            let size = CGSize(width: min(fit.width, area.width * 0.86) + 20, height: min(fit.height, area.height * 0.5) + 10)
            box.bounds = CGRect(origin: .zero, size: size)
            label.frame = box.bounds.insetBy(dx: 10, dy: 5)
            box.center = clamp(CGPoint(x: position.x * area.width, y: position.y * area.height))
        }

        private func clamp(_ p: CGPoint) -> CGPoint {
            let w = box.bounds.width / 2, h = box.bounds.height / 2
            return CGPoint(x: min(max(p.x, w), max(w, view.bounds.width - w)), y: min(max(p.y, h), max(h, view.bounds.height - h)))
        }

        @objc private func drag(_ pan: UIPanGestureRecognizer) {
            let move = pan.translation(in: view)
            pan.setTranslation(.zero, in: view)
            box.center = clamp(CGPoint(x: box.center.x + move.x, y: box.center.y + move.y))
            // Close to the middle it snaps, so the text is easy to centre.
            if pan.state == .ended, abs(box.center.x - view.bounds.midX) < 24 { box.center.x = view.bounds.midX }
            position = CGPoint(x: box.center.x / view.bounds.width, y: box.center.y / view.bounds.height)
        }

        func resetPosition() {
            UserDefaults.standard.removeObject(forKey: "overlayWide")
            UserDefaults.standard.removeObject(forKey: "overlayTall")
            view.setNeedsLayout()
        }
    }

    private var window: PassthroughWindow?
    private let controller = Controller()
    private var text = ""

    func show() {
        guard window == nil, let scene = UIApplication.shared.connectedScenes.compactMap({ $0 as? UIWindowScene }).first else { return }
        let w = PassthroughWindow(windowScene: scene)
        w.windowLevel = .alert + 10
        w.backgroundColor = .clear
        w.rootViewController = controller
        w.isHidden = false
        window = w
        controller.setText(text)
    }

    func hide() {
        window?.isHidden = true
        window = nil
    }

    func setText(_ new: String) {
        text = new
        if window != nil { controller.setText(new) }
    }

    func setStyle(font: Double, shade: Double) {
        controller.loadViewIfNeeded()
        controller.fontSize = font
        controller.box.backgroundColor = UIColor.black.withAlphaComponent(shade)
        if window != nil { controller.setText(text) }
    }

    func resetPosition() { controller.resetPosition() }
}
