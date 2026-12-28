import SwiftUI
import WebKit
import PDFKit
import Markdown

/// Full block-level Markdown parsing via Apple's swift-markdown package.
/// Preview HTML is local-only; scripts and remote navigation are disabled.
struct MarkdownPreviewView: NSViewRepresentable {
    let source: String

    func makeNSView(context: Context) -> WKWebView {
        let configuration = WKWebViewConfiguration()
        configuration.defaultWebpagePreferences.allowsContentJavaScript = false
        let webView = WKWebView(frame: .zero, configuration: configuration)
        webView.navigationDelegate = context.coordinator
        webView.loadHTMLString(Self.page, baseURL: nil)
        return webView
    }

    func updateNSView(_ webView: WKWebView, context: Context) {
        let coordinator = context.coordinator
        guard coordinator.lastSource != source else { return }
        coordinator.lastSource = source
        if coordinator.ready { coordinator.refresh(webView) }
    }

    private static let page = makePage()

    fileprivate static func makePage(styles: String = "", content: String = "") -> String {
        let css = """
        :root { color-scheme: light dark; }
        body { font: 15px -apple-system, BlinkMacSystemFont, sans-serif; line-height: 1.55;
               color: #202124; background: #fff; margin: 24px 30px; overflow-wrap: anywhere; }
        h1,h2,h3,h4,h5,h6 { line-height: 1.25; margin: 1.3em 0 .5em; }
        h1 { font-size: 2em; border-bottom: 1px solid #ddd; padding-bottom: .25em; }
        h2 { font-size: 1.55em; border-bottom: 1px solid #ddd; padding-bottom: .2em; }
        h3 { font-size: 1.3em; } h4 { font-size: 1.12em; } h5 { font-size: 1em; } h6 { font-size: .9em; color: #666; }
        p { margin: .65em 0; } li { margin: .25em 0; } ul,ol { padding-left: 1.8em; }
        pre { padding: 12px; overflow-x: auto; border-radius: 6px; background: #f2f3f5; }
        code { font-family: ui-monospace, Menlo, monospace; font-size: .9em; }
        :not(pre)>code { background: #f2f3f5; padding: 2px 4px; border-radius: 3px; }
        blockquote { margin-left: 0; padding-left: 15px; border-left: 3px solid #aaa; color: #666; }
        hr { border: 0; border-top: 1px solid #ccc; margin: 22px 0; }
        .table-wrap { overflow-x: auto; margin: 1em 0; }
        th { background: #80808024; }
        tbody tr:nth-child(even) { background: #8080800d; }
        th,td { min-width: 4em; vertical-align: top; overflow-wrap: normal; }
        table { border-collapse: collapse; width: 100%; } th,td { border: 1px solid #ccc; padding: 6px 10px; }
        a { color: #1769aa; } img { max-width: 100%; }
        @media(prefers-color-scheme: dark) {
          body { background: #1e1e1e; color: #e8e8e8; } h1,h2 { border-color: #555; }
          pre,:not(pre)>code { background: #303035; } blockquote,h6 { color: #aaa; }
          hr,th,td { border-color: #555; } a { color: #78baff; }
        }
        """
        return """
        <!doctype html><html><head>
        <meta charset="utf-8">
        <meta name="viewport" content="width=device-width,initial-scale=1">
        <style>\(css)</style>\(styles)</head><body>\(content)</body></html>
        """
    }

    func makeCoordinator() -> Coordinator { Coordinator() }

    @MainActor final class Coordinator: NSObject, WKNavigationDelegate {
        var lastSource: String?
        var ready = false

        func webView(_ webView: WKWebView, didFinish navigation: WKNavigation!) {
            ready = true
            refresh(webView)
        }

        func webViewWebContentProcessDidTerminate(_ webView: WKWebView) {
            ready = false
            webView.loadHTMLString(MarkdownPreviewView.page, baseURL: nil)
        }

        func refresh(_ webView: WKWebView) {
            guard let lastSource else { return }
            let html = HTMLRenderer.render(Document(parsing: lastSource))
            // Only this isolated script runs. Markdown is passed as data.
            webView.callAsyncJavaScript("""
                const x = window.scrollX, y = window.scrollY;
                const template = document.createElement('template');
                template.innerHTML = html;
                const body = document.body;
                const old = Array.from(body.childNodes);
                const next = Array.from(template.content.childNodes);
                let start = 0, end = old.length, limit = next.length;
                while (start < end && start < limit && old[start].isEqualNode(next[start])) start++;
                while (end > start && limit > start && old[end-1].isEqualNode(next[limit-1])) {
                    end--;
                    limit--;
                }
                for (let i = start; i < end; i++) old[i].remove();
                for (let i = start; i < limit; i++) body.insertBefore(next[i], old[end] || null);
                window.scrollTo(x, y);
                """, arguments: ["html": html], in: nil, in: .defaultClient, completionHandler: nil)
        }

        func webView(_ webView: WKWebView, decidePolicyFor navigationAction: WKNavigationAction,
                     decisionHandler: @escaping (WKNavigationActionPolicy) -> Void) {
            if navigationAction.navigationType == .linkActivated {
                if let url = navigationAction.request.url, ["http", "https", "mailto"].contains(url.scheme ?? "") {
                    NSWorkspace.shared.open(url)
                }
                decisionHandler(.cancel)
            } else { decisionHandler(.allow) }
        }
    }
}

private enum HTMLRenderer {
    static func escape(_ value: String) -> String {
        value.replacingOccurrences(of: "&", with: "&amp;")
            .replacingOccurrences(of: "<", with: "&lt;")
            .replacingOccurrences(of: ">", with: "&gt;")
            .replacingOccurrences(of: "\"", with: "&quot;")
    }

    static func render(_ node: Markup) -> String {
        if let table = node as? Markdown.Table {
            let alignments = table.columnAlignments
            func row(_ rowNode: Markup, tag: String) -> String {
                let cells = rowNode.children.enumerated().map { index, cell in
                    let alignment = alignments.indices.contains(index) ? alignments[index] : nil
                    let style: String
                    switch alignment {
                    case .center: style = "center"
                    case .right: style = "right"
                    default: style = "left"
                    }
                    return "<\(tag) style=\"text-align: \(style)\">\(render(cell))</\(tag)>"
                }.joined()
                return "<tr>\(cells)</tr>"
            }
            let header = row(table.head, tag: "th")
            let rows = table.body.children.map { row($0, tag: "td") }.joined()
            return """
            <div class="table-wrap"><table><thead>\(header)</thead><tbody>\(rows)</tbody></table></div>
            """
        }
        let inner = node.children.map { render($0) }.joined()
        switch node {
        case let heading as Heading: return "<h\(heading.level)>\(inner)</h\(heading.level)>"
        case is Paragraph: return "<p>\(inner)</p>"
        case let text as Markdown.Text: return escape(text.string)
        case is Strong: return "<strong>\(inner)</strong>"
        case is Emphasis: return "<em>\(inner)</em>"
        case let code as InlineCode: return "<code>\(escape(code.code))</code>"
        case let block as CodeBlock: return "<pre><code>\(escape(block.code))</code></pre>"
        case is UnorderedList: return "<ul>\(inner)</ul>"
        case is OrderedList: return "<ol>\(inner)</ol>"
        case is ListItem: return "<li>\(inner)</li>"
        case is BlockQuote: return "<blockquote>\(inner)</blockquote>"
        case is ThematicBreak: return "<hr>"
        case let link as Markdown.Link:
            let url = link.destination ?? ""
            let safe = ["http://", "https://", "mailto:"].contains(where: { url.lowercased().hasPrefix($0) }) ? url : "#"
            return """
            <a href="\(escape(safe))">\(inner)</a>
            """
        case let image as Markdown.Image:
            let url = image.source ?? ""
            let safe = ["https://", "http://"].contains(where: { url.lowercased().hasPrefix($0) }) ? url : ""
            return """
            <img src="\(escape(safe))" alt="\(escape(inner))">
            """
        case is SoftBreak: return "\n"
        case is LineBreak: return "<br>"
        default: return inner
        }
    }
}

/// Keep the print snapshot separate from the live preview and its scroll position.
@MainActor
final class DocumentPrinter: NSObject, ObservableObject, WKNavigationDelegate {
    @Published private(set) var busy = false
    private var snapshot: WKWebView?
    private var title = ""
    var onPrepared: ((Result<PDFDocument, Error>) -> Void)?
    private var timeout: Task<Void, Never>?
    private var pageSize = CGSize.zero

    private func armTimeout() {
        timeout?.cancel()
        timeout = Task { [weak self] in
            do { try await Task.sleep(nanoseconds: 30_000_000_000) }
            catch { return }
            guard let self, let view = self.snapshot else { return }
            self.failed(view, PrintError("Preparing the print preview timed out. Please try again."))
        }
    }

    func start(source: String, title: String, markdown: Bool) {
        guard !busy else { return }
        busy = true
        self.title = title
        let configuration = WKWebViewConfiguration()
        configuration.defaultWebpagePreferences.allowsContentJavaScript = false
        // Match CSS pixels (96/in) to paper points (72/in).
        let paper = NSPrintInfo.shared.paperSize
        pageSize = CGSize(width: round(paper.width * 4 / 3), height: round(paper.height * 4 / 3))
        let view = WKWebView(frame: NSRect(origin: .zero, size: pageSize),
                             configuration: configuration)
        snapshot = view
        armTimeout()
        view.navigationDelegate = self

        // A div preserves an initial newline that HTML strips from a pre element.
        let content = markdown
            ? HTMLRenderer.render(Document(parsing: source))
            : "<div class=\"source\">\(HTMLRenderer.escape(source))</div>"
        let styles = """
        <style>
        :root { color-scheme: light; }
        body { margin: 0; color: black; background: white; font-size: 11pt; }
        html, body { overflow: hidden; }
        #sheet { margin: 48px; overflow: hidden; height: calc(100vh - 96px); }
        #pages { height: 100%; column-count: 1; column-gap: 0; column-fill: auto; }
        img { max-height: calc(100vh - 96px); object-fit: contain; }
        .source { font: 10pt Menlo, monospace; }
        .source, pre { white-space: pre-wrap; overflow-wrap: anywhere; }
        pre, .table-wrap { overflow: visible; }
        pre, :not(pre)>code { background: #eee; color: black; }
        table { table-layout: fixed; }
        th, td { min-width: 0; overflow-wrap: anywhere; padding: 3pt; }
        thead { display: table-header-group; }
        tr, img { break-inside: avoid; }
        h1,h2,h3,h4,h5,h6 { break-after: avoid; }
        a, blockquote, h6 { color: #333; }
        </style>
        """
        let sheet = "<div id='sheet'><div id='pages'>\(content)</div></div>"
        let html = MarkdownPreviewView.makePage(styles: styles, content: sheet)
        view.loadHTMLString(html, baseURL: nil)
    }

    func webView(_ webView: WKWebView, didFinish navigation: WKNavigation!) {
        guard webView === snapshot else { return }
        Task { @MainActor [weak self] in
            guard let self, self.snapshot === webView else { return }
            do {
                let document = try await self.renderPages(webView)
                guard self.snapshot === webView else { return }
                self.timeout?.cancel()
                guard self.hasVisibleContent(document) else {
                    throw PrintError("The rendered pages are blank. Nothing was sent to the printer.")
                }
                if let onPrepared = self.onPrepared {
                    self.reset()
                    onPrepared(.success(document))
                    return
                }
                let info = NSPrintInfo.shared.copy() as! NSPrintInfo
                let job: NSPrintOperation? = document.printOperation(
                    for: info, scalingMode: .pageScaleDownToFit, autoRotate: true)
                guard let job else { throw PrintError("Could not prepare the PDF for printing.") }
                job.jobTitle = self.title
                webView.navigationDelegate = nil
                withExtendedLifetime(document) { _ = job.run() }
                self.reset()
            } catch {
                self.failed(webView, error)
            }
        }
    }

    private struct PrintError: LocalizedError {
        let errorDescription: String?
        init(_ message: String) { errorDescription = message }
    }

    // WebKit lays text into page-sized columns so lines and rows can break naturally.
    // Capture one column at a time without running a hidden NSPrintOperation.
    private func renderPages(_ view: WKWebView) async throws -> PDFDocument {
        // Read the actual layout dimensions through WebKit's explicit result callback.
        // Avoid depending on how a JavaScript number bridges to Swift Int.
        let dimensions: String = try await withCheckedThrowingContinuation { continuation in
            view.callAsyncJavaScript("""
                await document.fonts.ready;
                const pages = document.getElementById('pages');
                return [pages.scrollWidth, pages.clientWidth, pages.clientHeight].join(',');
                """, arguments: [:], in: nil, in: .defaultClient) { result in
                    switch result {
                    case .success(let value):
                        if let text = value as? String {
                            continuation.resume(returning: text)
                        } else {
                            continuation.resume(throwing: PrintError("WebKit returned no print dimensions."))
                        }
                    case .failure(let error): continuation.resume(throwing: error)
                    }
                }
        }
        let sizes = dimensions.split(separator: ",").compactMap { Int($0) }
        guard sizes.count == 3, sizes.allSatisfy({ $0 > 0 }) else {
            throw PrintError("Invalid print layout (content width, page width, height): \(dimensions)")
        }
        let count = 1 + (sizes[0] - 1) / sizes[1]
        let document = PDFDocument()
        let config = WKPDFConfiguration()
        config.rect = CGRect(origin: .zero, size: pageSize)
        for index in 0..<count {
            guard snapshot === view else { throw CancellationError() }
            armTimeout()
            let offset: Int = try await withCheckedThrowingContinuation { continuation in
                view.callAsyncJavaScript("""
                    const pages = document.getElementById('pages');
                    const x = index * pages.clientWidth;
                    pages.style.transform = 'translateX(' + (-x) + 'px)';
                    return String(Math.round(pages.getBoundingClientRect().left));
                    """, arguments: ["index": index], in: nil, in: .defaultClient) { result in
                        switch result {
                        case .success(let value):
                            guard let text = value as? String, let left = Int(text) else {
                                continuation.resume(throwing: PrintError("Missing page position."))
                                return
                            }
                            continuation.resume(returning: left)
                        case .failure(let error): continuation.resume(throwing: error)
                        }
                    }
            }
            guard offset == 48 - index * sizes[1] else {
                throw PrintError("WebKit could not position page \(index + 1).")
            }
            guard snapshot === view else { throw CancellationError() }
            let data = try await view.pdf(configuration: config)
            guard let page = PDFDocument(data: data)?.page(at: 0) else {
                throw PrintError("Could not prepare page \(index + 1) for printing.")
            }
            document.insert(page, at: index)
        }
        return document
    }

    private func hasVisibleContent(_ document: PDFDocument) -> Bool {
        // Check actual ink, including images and tables, without rasterizing the print job.
        for index in 0..<document.pageCount {
            guard let page = document.page(at: index), let ref = page.pageRef else { continue }
            let size = 256
            guard let context = CGContext(data: nil, width: size, height: size,
                bitsPerComponent: 8, bytesPerRow: size, space: CGColorSpaceCreateDeviceGray(),
                bitmapInfo: CGImageAlphaInfo.none.rawValue) else { continue }
            let bounds = CGRect(x: 0, y: 0, width: CGFloat(size), height: CGFloat(size))
            context.setFillColor(gray: 1, alpha: 1)
            context.fill(bounds)
            context.concatenate(ref.getDrawingTransform(.mediaBox, rect: bounds,
                                                        rotate: 0, preserveAspectRatio: true))
            context.drawPDFPage(ref)
            if let data = context.data,
               UnsafeRawBufferPointer(start: data, count: size * size).contains(where: { $0 < 245 }) {
                return true
            }
        }
        return false
    }

    private func reset() {
        timeout?.cancel()
        timeout = nil
        snapshot?.navigationDelegate = nil
        snapshot?.stopLoading()
        snapshot = nil
        busy = false
    }

    private func failed(_ view: WKWebView, _ error: Error) {
        guard view === snapshot else { return }
        reset()
        if let onPrepared { onPrepared(.failure(error)) }
        else { NSAlert(error: error).runModal() }
    }

    func webView(_ webView: WKWebView, didFail navigation: WKNavigation!, withError error: Error) {
        failed(webView, error)
    }

    func webView(_ webView: WKWebView, didFailProvisionalNavigation navigation: WKNavigation!, withError error: Error) {
        failed(webView, error)
    }

    func webViewWebContentProcessDidTerminate(_ webView: WKWebView) {
        failed(webView, NSError(domain: "Scribbler.Print", code: 1,
            userInfo: [NSLocalizedDescriptionKey: "The print preview stopped. Please try printing again."]))
    }
}
