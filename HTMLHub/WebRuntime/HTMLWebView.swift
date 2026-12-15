import SwiftUI
import WebKit
import UIKit

final class WebViewBridgeController: ObservableObject {
    weak var webView: WKWebView?
    @Published var canGoBack: Bool = false
    @Published var canGoForward: Bool = false
    @Published var isLoading: Bool = false
    @Published var pageTitle: String = ""
    @Published var tocItems: [TOCItem] = []
    @Published var currentScrollProgress: Double = 0

    func reload() {
        webView?.reload()
    }

    func goBack() {
        webView?.goBack()
    }

    func goForward() {
        webView?.goForward()
    }

    func applyReaderPreferences(_ prefs: ReaderPreferences, enabled: Bool) {
        guard let webView = webView else { return }
        let themeRaw = enabled ? prefs.theme.rawValue : "original"
        let scale = enabled ? prefs.fontScale : 1.0
        let lineHeight = enabled ? prefs.lineHeight : 1.65
        let js = "window.__htmlhub && window.__htmlhub.applyReaderStyle('\(themeRaw)', \(scale), \(lineHeight));"
        webView.evaluateJavaScript(js, completionHandler: nil)
    }

    func refreshTOC() {
        guard let webView = webView else { return }
        webView.evaluateJavaScript("window.__htmlhub ? window.__htmlhub.extractTOC() : []") { [weak self] result, _ in
            guard let rawList = result as? [[String: Any]] else { return }
            let items: [TOCItem] = rawList.compactMap { dict in
                guard let id = dict["id"] as? String,
                      let text = dict["text"] as? String,
                      let level = dict["level"] as? Int else { return nil }
                return TOCItem(id: id, level: level, text: text, elementId: id)
            }
            Task { @MainActor in
                self?.tocItems = items
            }
        }
    }

    func scrollToHeading(_ elementId: String) {
        let escaped = elementId.replacingOccurrences(of: "'", with: "\\'")
        webView?.evaluateJavaScript("window.__htmlhub && window.__htmlhub.scrollToHeading('\(escaped)');", completionHandler: nil)
    }

    func restoreScrollProgress(_ ratio: Double) {
        guard ratio > 0.01 else { return }
        webView?.evaluateJavaScript("window.__htmlhub && window.__htmlhub.scrollToProgress(\(ratio));", completionHandler: nil)
    }

    func findInPage(_ query: String) {
        let escaped = query
            .replacingOccurrences(of: "\\", with: "\\\\")
            .replacingOccurrences(of: "'", with: "\\'")
        webView?.evaluateJavaScript("window.find && window.find('\(escaped)', false, false, true);", completionHandler: nil)
    }

    @MainActor
    func evaluateJavaScriptAsync(_ script: String) async throws -> String {
        guard let webView = webView else {
            throw ProjectStoreError.ioError("WebView 未初始化")
        }
        return try await withCheckedThrowingContinuation { continuation in
            webView.evaluateJavaScript(script) { value, error in
                if let error = error {
                    continuation.resume(throwing: error)
                } else if let value = value {
                    continuation.resume(returning: "\(value)")
                } else {
                    continuation.resume(returning: "undefined")
                }
            }
        }
    }
}

private final class WeakScriptMessageHandler: NSObject, WKScriptMessageHandler {
    weak var delegate: WKScriptMessageHandler?

    init(_ delegate: WKScriptMessageHandler) {
        self.delegate = delegate
    }

    func userContentController(_ userContentController: WKUserContentController, didReceive message: WKScriptMessage) {
        delegate?.userContentController(userContentController, didReceive: message)
    }
}

struct HTMLWebView: UIViewRepresentable {
    let url: URL
    let project: HTMLProject
    let reloadSignal: UUID
    @ObservedObject var controller: WebViewBridgeController
    let onConsoleLog: (String, String) -> Void
    let onScrollProgress: (Double) -> Void

    func makeCoordinator() -> Coordinator {
        Coordinator(self)
    }

    func makeUIView(context: Context) -> WKWebView {
        let config = WKWebViewConfiguration()
        config.allowsInlineMediaPlayback = true
        config.mediaTypesRequiringUserActionForPlayback = []
        config.preferences.javaScriptCanOpenWindowsAutomatically = true

        let ucc = WKUserContentController()
        let script = WKUserScript(
            source: Self.injectedBridgeScript,
            injectionTime: .atDocumentStart,
            forMainFrameOnly: false
        )
        ucc.addUserScript(script)
        let weakHandler = WeakScriptMessageHandler(context.coordinator)
        ucc.add(weakHandler, name: "htmlhubConsole")
        ucc.add(weakHandler, name: "htmlhubReader")
        config.userContentController = ucc

        let webView = WKWebView(frame: .zero, configuration: config)
        webView.navigationDelegate = context.coordinator
        webView.uiDelegate = context.coordinator
        webView.allowsBackForwardNavigationGestures = true
        webView.scrollView.contentInsetAdjustmentBehavior = .automatic
        webView.isOpaque = false
        webView.backgroundColor = .systemBackground

        controller.webView = webView
        context.coordinator.lastLoadedURL = url
        context.coordinator.lastReloadSignal = reloadSignal

        var request = URLRequest(url: url, cachePolicy: .reloadIgnoringLocalCacheData)
        request.cachePolicy = .reloadIgnoringLocalCacheData
        webView.load(request)
        return webView
    }

    func updateUIView(_ webView: WKWebView, context: Context) {
        context.coordinator.parent = self
        controller.webView = webView

        if context.coordinator.lastLoadedURL != url {
            context.coordinator.lastLoadedURL = url
            context.coordinator.hasRestoredInitialScroll = false
            let request = URLRequest(url: url, cachePolicy: .reloadIgnoringLocalCacheData)
            webView.load(request)
        } else if context.coordinator.lastReloadSignal != reloadSignal {
            context.coordinator.lastReloadSignal = reloadSignal
            webView.reloadFromOrigin()
        }

        if project.mode == .reader {
            controller.applyReaderPreferences(project.readerPreferences, enabled: true)
        } else {
            controller.applyReaderPreferences(project.readerPreferences, enabled: false)
        }
    }

    static func dismantleUIView(_ uiView: WKWebView, coordinator: Coordinator) {
        uiView.configuration.userContentController.removeScriptMessageHandler(forName: "htmlhubConsole")
        uiView.configuration.userContentController.removeScriptMessageHandler(forName: "htmlhubReader")
        uiView.navigationDelegate = nil
        uiView.uiDelegate = nil
    }

    final class Coordinator: NSObject, WKNavigationDelegate, WKUIDelegate, WKScriptMessageHandler {
        var parent: HTMLWebView
        var lastLoadedURL: URL?
        var lastReloadSignal: UUID?
        var hasRestoredInitialScroll: Bool = false

        init(_ parent: HTMLWebView) {
            self.parent = parent
        }

        func webView(_ webView: WKWebView, didStartProvisionalNavigation navigation: WKNavigation!) {
            Task { @MainActor in
                self.parent.controller.isLoading = true
                self.parent.controller.canGoBack = webView.canGoBack
                self.parent.controller.canGoForward = webView.canGoForward
            }
        }

        func webView(_ webView: WKWebView, didFinish navigation: WKNavigation!) {
            let title = webView.title ?? self.parent.project.name
            Task { @MainActor in
                self.parent.controller.isLoading = false
                self.parent.controller.pageTitle = title
                self.parent.controller.canGoBack = webView.canGoBack
                self.parent.controller.canGoForward = webView.canGoForward

                if self.parent.project.mode == .reader {
                    self.parent.controller.applyReaderPreferences(self.parent.project.readerPreferences, enabled: true)
                    self.parent.controller.refreshTOC()
                    if !self.hasRestoredInitialScroll {
                        self.hasRestoredInitialScroll = true
                        self.parent.controller.restoreScrollProgress(self.parent.project.readingProgress)
                    }
                }
            }
        }

        func webView(_ webView: WKWebView, didFail navigation: WKNavigation!, withError error: Error) {
            Task { @MainActor in
                self.parent.controller.isLoading = false
                self.parent.onConsoleLog("error", "页面加载失败: \(error.localizedDescription)")
            }
        }

        func webView(_ webView: WKWebView, didFailProvisionalNavigation navigation: WKNavigation!, withError error: Error) {
            let nsErr = error as NSError
            if nsErr.code == NSURLErrorCancelled { return }
            Task { @MainActor in
                self.parent.controller.isLoading = false
                self.parent.onConsoleLog("error", "页面加载中断: \(error.localizedDescription)")
            }
        }

        func userContentController(_ userContentController: WKUserContentController, didReceive message: WKScriptMessage) {
            if message.name == "htmlhubConsole", let dict = message.body as? [String: Any] {
                let level = dict["level"] as? String ?? "log"
                let text = dict["message"] as? String ?? ""
                Task { @MainActor in
                    self.parent.onConsoleLog(level, text)
                }
            } else if message.name == "htmlhubReader", let dict = message.body as? [String: Any] {
                if let progress = dict["progress"] as? Double {
                    Task { @MainActor in
                        self.parent.controller.currentScrollProgress = progress
                        self.parent.onScrollProgress(progress)
                    }
                }
            }
        }

        // MARK: - WKUIDelegate (alert / confirm / prompt / target=_blank)

        func webView(
            _ webView: WKWebView,
            createWebViewWith configuration: WKWebViewConfiguration,
            for navigationAction: WKNavigationAction,
            windowFeatures: WKWindowFeatures
        ) -> WKWebView? {
            if navigationAction.targetFrame == nil {
                webView.load(navigationAction.request)
            }
            return nil
        }

        func webView(
            _ webView: WKWebView,
            runJavaScriptAlertPanelWithMessage message: String,
            initiatedByFrame frame: WKFrameInfo,
            completionHandler: @escaping () -> Void
        ) {
            guard let vc = topViewController() else {
                completionHandler()
                return
            }
            let alert = UIAlertController(title: parent.project.name, message: message, preferredStyle: .alert)
            alert.addAction(UIAlertAction(title: "确定", style: .default) { _ in completionHandler() })
            vc.present(alert, animated: true)
        }

        func webView(
            _ webView: WKWebView,
            runJavaScriptConfirmPanelWithMessage message: String,
            initiatedByFrame frame: WKFrameInfo,
            completionHandler: @escaping (Bool) -> Void
        ) {
            guard let vc = topViewController() else {
                completionHandler(false)
                return
            }
            let alert = UIAlertController(title: parent.project.name, message: message, preferredStyle: .alert)
            alert.addAction(UIAlertAction(title: "取消", style: .cancel) { _ in completionHandler(false) })
            alert.addAction(UIAlertAction(title: "确定", style: .default) { _ in completionHandler(true) })
            vc.present(alert, animated: true)
        }

        func webView(
            _ webView: WKWebView,
            runJavaScriptTextInputPanelWithPrompt prompt: String,
            defaultText: String?,
            initiatedByFrame frame: WKFrameInfo,
            completionHandler: @escaping (String?) -> Void
        ) {
            guard let vc = topViewController() else {
                completionHandler(nil)
                return
            }
            let alert = UIAlertController(title: parent.project.name, message: prompt, preferredStyle: .alert)
            alert.addTextField { $0.text = defaultText }
            alert.addAction(UIAlertAction(title: "取消", style: .cancel) { _ in completionHandler(nil) })
            alert.addAction(UIAlertAction(title: "确定", style: .default) { _ in
                completionHandler(alert.textFields?.first?.text)
            })
            vc.present(alert, animated: true)
        }

        private func topViewController() -> UIViewController? {
            let scenes = UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }
            let root = scenes.first(where: { $0.activationState == .foregroundActive })?
                .windows.first(where: { $0.isKeyWindow })?.rootViewController
                ?? scenes.first?.windows.first?.rootViewController
            var top = root
            while let presented = top?.presentedViewController {
                top = presented
            }
            return top
        }
    }

    static let injectedBridgeScript = """
    (function() {
      if (window.__htmlhub) return;
      function sendConsole(level, args) {
        try {
          const msg = Array.from(args).map(function(a) {
            if (typeof a === 'string') return a;
            if (a instanceof Error) return a.stack || a.message;
            try { return JSON.stringify(a); } catch(_) { return String(a); }
          }).join(' ');
          window.webkit && window.webkit.messageHandlers && window.webkit.messageHandlers.htmlhubConsole &&
            window.webkit.messageHandlers.htmlhubConsole.postMessage({ level: level, message: msg });
        } catch(_) {}
      }
      ['log', 'info', 'warn', 'error'].forEach(function(lv) {
        const orig = console[lv];
        console[lv] = function() {
          sendConsole(lv, arguments);
          if (orig) return orig.apply(console, arguments);
        };
      });
      window.addEventListener('error', function(e) {
        sendConsole('error', [e.message + ' (' + (e.filename || '') + ':' + (e.lineno || 0) + ')']);
      });
      window.addEventListener('unhandledrejection', function(e) {
        sendConsole('error', ['UnhandledPromiseRejection:', e.reason]);
      });

      let scrollTimer = null;
      window.addEventListener('scroll', function() {
        if (scrollTimer) return;
        scrollTimer = setTimeout(function() {
          scrollTimer = null;
          try {
            const maxScroll = Math.max(1, document.documentElement.scrollHeight - window.innerHeight);
            const ratio = Math.min(1, Math.max(0, window.scrollY / maxScroll));
            window.webkit && window.webkit.messageHandlers && window.webkit.messageHandlers.htmlhubReader &&
              window.webkit.messageHandlers.htmlhubReader.postMessage({ progress: ratio });
          } catch(_) {}
        }, 250);
      }, { passive: true });

      window.__htmlhub = {
        applyReaderStyle: function(theme, fontScale, lineHeight) {
          let styleEl = document.getElementById('__htmlhub_reader_style');
          if (theme === 'original' && Math.abs(fontScale - 1.0) < 0.01) {
            if (styleEl) styleEl.remove();
            return;
          }
          if (!styleEl) {
            styleEl = document.createElement('style');
            styleEl.id = '__htmlhub_reader_style';
            (document.head || document.documentElement).appendChild(styleEl);
          }
          const themes = {
            light: { bg: '#ffffff', fg: '#1e293b', link: '#2563eb', code: '#f1f5f9' },
            sepia: { bg: '#f7f1e3', fg: '#3d3124', link: '#9a5b13', code: '#ede3cd' },
            dark:  { bg: '#0f172a', fg: '#e2e8f0', link: '#60a5fa', code: '#1e293b' }
          };
          let css = `html { font-size: ${Math.round(fontScale * 100)}% !important; } body { line-height: ${lineHeight} !important; }`;
          if (themes[theme]) {
            const t = themes[theme];
            css += `
              html, body { background-color: ${t.bg} !important; color: ${t.fg} !important; }
              p, li, span, div, article, section, h1, h2, h3, h4, h5, h6, td, th, blockquote { color: ${t.fg} !important; }
              a { color: ${t.link} !important; }
              code, pre { background-color: ${t.code} !important; }
            `;
          }
          styleEl.textContent = css;
        },
        extractTOC: function() {
          const nodes = document.querySelectorAll('h1, h2, h3, h4');
          const out = [];
          nodes.forEach(function(el, idx) {
            const text = (el.textContent || '').trim();
            if (!text) return;
            if (!el.id) el.id = '__hh_toc_' + idx;
            out.push({ id: el.id, level: parseInt(el.tagName.substring(1), 10) || 1, text: text });
          });
          return out;
        },
        scrollToHeading: function(id) {
          const el = document.getElementById(id);
          if (el) el.scrollIntoView({ behavior: 'smooth', block: 'start' });
        },
        scrollToProgress: function(ratio) {
          const maxScroll = Math.max(0, document.documentElement.scrollHeight - window.innerHeight);
          window.scrollTo({ top: Math.round(maxScroll * ratio), behavior: 'auto' });
        }
      };
    })();
    """
}
