import AppKit
import SwiftUI
import WebKit

/// Markdown through the bundled renderer (from CommandCenter: micromark, no
/// network, raw HTML escaped). Links open in the browser; when the renderer
/// cannot load, the caller shows the plain text.
struct MarkdownWebView: NSViewRepresentable {
    let source: String
    let onFailure: @MainActor () -> Void

    func makeCoordinator() -> Coordinator { Coordinator(onFailure: onFailure) }

    func makeNSView(context: Context) -> WKWebView {
        let view = WKWebView(frame: .zero, configuration: WKWebViewConfiguration())
        view.navigationDelegate = context.coordinator
        context.coordinator.load(into: view)
        return view
    }

    func updateNSView(_ view: WKWebView, context: Context) { context.coordinator.show(source, in: view) }

    @MainActor
    final class Coordinator: NSObject, WKNavigationDelegate {
        private let onFailure: @MainActor () -> Void
        private var directory: URL?
        private var isLoaded = false
        private var shown: String?
        private var wanted = ""

        init(onFailure: @escaping @MainActor () -> Void) { self.onFailure = onFailure }

        private func fail() {
            let report = onFailure
            Task { @MainActor in report() }
        }

        func load(into view: WKWebView) {
            guard let directory = Bundle.main.resourceURL?.appendingPathComponent(TowerInfo.rendererDirectory, isDirectory: true),
                  FileManager.default.fileExists(atPath: directory.appendingPathComponent("index.html").path) else { return fail() }
            self.directory = directory.standardizedFileURL
            view.loadFileURL(directory.appendingPathComponent("index.html"), allowingReadAccessTo: directory)
            Task { [weak self] in
                try? await Task.sleep(for: TowerInfo.rendererTimeout)
                if let self, !self.isLoaded { self.fail() }
            }
        }

        func show(_ source: String, in view: WKWebView) {
            wanted = source
            guard isLoaded, shown != source else { return }
            shown = source
            let body: [String: Any] = ["source": source, "keepScroll": false, "marks": ["terms": [String](), "find": "", "current": 0, "reveal": false] as [String: Any]]
            guard let data = try? JSONSerialization.data(withJSONObject: body) else { return fail() }
            view.evaluateJavaScript("window.aibccShow(\(String(decoding: data, as: UTF8.self))); 0") { [weak self] _, error in
                if error != nil { MainActor.assumeIsolated { self?.fail() } }
            }
        }

        func webView(_ view: WKWebView, didFinish _: WKNavigation!) {
            isLoaded = true
            show(wanted, in: view)
        }

        func webView(_: WKWebView, didFail _: WKNavigation!, withError _: any Error) { fail() }
        func webView(_: WKWebView, didFailProvisionalNavigation _: WKNavigation!, withError _: any Error) { fail() }
        func webViewWebContentProcessDidTerminate(_: WKWebView) { isLoaded = false; fail() }

        func webView(_: WKWebView, decidePolicyFor action: WKNavigationAction) async -> WKNavigationActionPolicy {
            guard let url = action.request.url else { return .cancel }
            if action.navigationType == .linkActivated {
                if ["http", "https"].contains(url.scheme?.lowercased() ?? "") { NSWorkspace.shared.open(url) }
                return .cancel
            }
            guard let directory, url.isFileURL, url.standardizedFileURL.path.hasPrefix(directory.path + "/") else { return .cancel }
            return .allow
        }
    }
}
