import AppKit
import Network
import WebKit

@MainActor
final class SSHWebWindow: NSWindowController, NSWindowDelegate, WKNavigationDelegate {
    let proxyPort: Int
    private let webView: WKWebView
    private let onClose: (SSHWebWindow) -> Void
    private let activity = NSProgressIndicator()
    private let errorLabel = NSTextField(wrappingLabelWithString: "")
    private let recovery = NSStackView()
    private let retryButton = NSButton()
    private let browserButton = NSButton()
    private var requestedURL: URL?
    private var navigation: WKNavigation?

    init(proxyPort: Int, onClose: @escaping (SSHWebWindow) -> Void) {
        self.proxyPort = proxyPort
        self.onClose = onClose
        webView = WKWebView(frame: .zero, configuration: Self.configuration(proxyPort: proxyPort))
        let display = NSScreen.main?.visibleFrame.size ?? NSSize(width: 1_080, height: 760)
        let window = NSWindow(
            contentRect: NSRect(
                x: 0, y: 0,
                width: min(1_040, display.width - 40),
                height: min(720, display.height - 40)
            ),
            styleMask: [.titled, .closable, .resizable, .miniaturizable],
            backing: .buffered,
            defer: false
        )
        super.init(window: window)
        window.isReleasedWhenClosed = false
        window.delegate = self
        webView.navigationDelegate = self

        let content = NSView()
        window.contentView = content
        for view in [webView, activity, recovery] {
            view.translatesAutoresizingMaskIntoConstraints = false
            content.addSubview(view)
        }
        activity.style = .spinning
        activity.isDisplayedWhenStopped = false
        recovery.orientation = .vertical
        recovery.alignment = .centerX
        recovery.spacing = 12
        recovery.isHidden = true
        errorLabel.isSelectable = true
        errorLabel.alignment = .center
        retryButton.target = self
        retryButton.action = #selector(retry)
        browserButton.target = self
        browserButton.action = #selector(openInBrowser)
        recovery.addArrangedSubview(errorLabel)
        recovery.addArrangedSubview(NSStackView(views: [retryButton, browserButton]))
        NSLayoutConstraint.activate([
            webView.topAnchor.constraint(equalTo: content.topAnchor),
            webView.bottomAnchor.constraint(equalTo: content.bottomAnchor),
            webView.leadingAnchor.constraint(equalTo: content.leadingAnchor),
            webView.trailingAnchor.constraint(equalTo: content.trailingAnchor),
            activity.centerXAnchor.constraint(equalTo: content.centerXAnchor),
            activity.centerYAnchor.constraint(equalTo: content.centerYAnchor),
            recovery.centerXAnchor.constraint(equalTo: content.centerXAnchor),
            recovery.centerYAnchor.constraint(equalTo: content.centerYAnchor),
            recovery.leadingAnchor.constraint(greaterThanOrEqualTo: content.leadingAnchor, constant: 24),
            recovery.trailingAnchor.constraint(lessThanOrEqualTo: content.trailingAnchor, constant: -24),
            errorLabel.widthAnchor.constraint(lessThanOrEqualToConstant: 480),
        ])
        window.contentMinSize = NSSize(width: 520, height: 380)
        window.center()
    }

    static func configuration(proxyPort: Int) -> WKWebViewConfiguration {
        let store = WKWebsiteDataStore.nonPersistent()
        var proxy = ProxyConfiguration(
            socksv5Proxy: .hostPort(host: "127.0.0.1", port: NWEndpoint.Port(rawValue: UInt16(proxyPort))!)
        )
        proxy.allowFailover = false
        store.proxyConfigurations = [proxy]

        let configuration = WKWebViewConfiguration()
        configuration.websiteDataStore = store
        return configuration
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError("init(coder:) is unavailable") }

    func open(_ url: URL, locale: Locale) {
        retryButton.title = AppLocalization.string("Erneut versuchen", locale: locale)
        browserButton.title = AppLocalization.string("Im Browser ohne SSH-Tunnel der App öffnen", locale: locale)
        requestedURL = url
        load(url)
        showWindow(nil)
        NSApp.activate()
    }

    func windowWillClose(_ notification: Notification) {
        webView.stopLoading()
        onClose(self)
    }

    func webView(_ webView: WKWebView, decidePolicyFor action: WKNavigationAction) async -> WKNavigationActionPolicy {
        guard action.targetFrame?.isMainFrame != false, let destination = action.request.url else {
            return .allow
        }
        guard destination.scheme?.lowercased() == "https" else {
            showFailure(URLError(.appTransportSecurityRequiresSecureConnection))
            return .cancel
        }
        if action.targetFrame == nil {
            webView.load(action.request)
            return .cancel
        }
        return .allow
    }

    func webView(_ webView: WKWebView, didStartProvisionalNavigation navigation: WKNavigation!) {
        self.navigation = navigation
        activity.startAnimation(nil)
    }

    func webView(_ webView: WKWebView, didCommit navigation: WKNavigation!) {
        updateTitle(for: webView.url)
    }

    func webView(_ webView: WKWebView, didFinish navigation: WKNavigation!) {
        guard navigation == self.navigation else { return }
        activity.stopAnimation(nil)
        recovery.isHidden = true
        webView.isHidden = false
        updateTitle(for: webView.url)
    }

    func webView(_ webView: WKWebView, didFailProvisionalNavigation navigation: WKNavigation!, withError error: any Error) {
        guard navigation == self.navigation else { return }
        showFailure(error)
    }

    func webView(_ webView: WKWebView, didFail navigation: WKNavigation!, withError error: any Error) {
        guard navigation == self.navigation else { return }
        showFailure(error)
    }

    func webViewWebContentProcessDidTerminate(_ webView: WKWebView) {
        showFailure(URLError(.networkConnectionLost))
    }

    @objc private func retry() {
        if let requestedURL { load(requestedURL) }
    }

    @objc private func openInBrowser() {
        if let requestedURL { NSWorkspace.shared.open(requestedURL) }
    }

    private func load(_ url: URL) {
        updateTitle(for: url)
        recovery.isHidden = true
        webView.isHidden = false
        activity.startAnimation(nil)
        navigation = webView.load(URLRequest(url: url))
    }

    private func updateTitle(for url: URL?) {
        guard let host = url?.host else { return }
        window?.title = url?.port.map { "\(host):\($0)" } ?? host
    }

    private func showFailure(_ error: any Error) {
        guard (error as NSError).code != NSURLErrorCancelled else { return }
        activity.stopAnimation(nil)
        webView.isHidden = true
        errorLabel.stringValue = error.localizedDescription
        recovery.isHidden = false
    }
}
