import Foundation
import WebKit

@MainActor
final class OfficialSeasonSearchPage: NSObject, WKNavigationDelegate {
    private let webView: WKWebView
    private var loaded = false
    private var navigationError: Error?

    private override init() {
        let configuration = WKWebViewConfiguration()
        configuration.websiteDataStore = .nonPersistent()
        webView = WKWebView(frame: CGRect(x: 0, y: 0, width: 390, height: 844), configuration: configuration)
        super.init()
        webView.navigationDelegate = self
    }

    static func read(_ url: URL) async throws -> String {
        let page = OfficialSeasonSearchPage()
        return try await page.renderedResults(url)
    }

    private func renderedResults(_ url: URL) async throws -> String {
        webView.load(URLRequest(url: url, timeoutInterval: 12))
        defer { webView.stopLoading() }
        for _ in 0..<24 {
            try Task.checkCancellation()
            if let navigationError { throw navigationError }
            if loaded, let result = try await webView.evaluateJavaScript(Self.readResults) as? String {
                return result
            }
            try await Task.sleep(for: .milliseconds(500))
        }
        throw PublicMetadataError.invalidResponse
    }

    func webView(_ webView: WKWebView, didFinish navigation: WKNavigation!) {
        loaded = true
    }

    func webView(_ webView: WKWebView, didFail navigation: WKNavigation!, withError error: Error) {
        navigationError = error
    }

    func webView(_ webView: WKWebView, didFailProvisionalNavigation navigation: WKNavigation!, withError error: Error) {
        navigationError = error
    }

    // Read the result links and pagination rendered on the public search page.
    private static let readResults = """
    (() => {
        const current = new URL(location.href);
        if (!['hongguoduanju.com', 'www.hongguoduanju.com'].includes(current.hostname) ||
            !current.pathname.startsWith('/search/')) return null;
        const entries = new Map();
        for (const link of document.querySelectorAll('a[href^="/detail?"]')) {
            const id = new URL(link.href).searchParams.get('series_id');
            const title = link.textContent.trim() || link.querySelector('img')?.alt?.trim();
            if (id && title) entries.set(id, title);
        }
        if (!entries.size && !/未找到|没有找到|暂无搜索结果|没有搜索到|未搜索到/.test(document.body.innerText)) return null;
        const pageNum = Number(current.searchParams.get('page')) || 1;
        let totalPages = pageNum;
        for (const link of document.querySelectorAll('a[href*="page="]')) {
            const destination = new URL(link.href);
            if (destination.origin !== current.origin || destination.pathname !== current.pathname) continue;
            totalPages = Math.max(totalPages, Number(destination.searchParams.get('page')) || 1);
        }
        const searchList = Array.from(entries, ([series_id, series_title]) => ({video_data: {series_id, series_title}}));
        return JSON.stringify({searchList, pageNum, totalPages});
    })()
    """
}
