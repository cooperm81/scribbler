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
            : source.components(separatedBy: "\n").map { line in
                "<div class=\"source\">\(line.isEmpty ? "<br>" : HTMLRenderer.escape(line))</div>"
            }.joined()
        let styles = """
        <style>
        :root { color-scheme: light; }
        body { margin: 0; color: black; background: white; font-size: 11pt; }
        html, body { overflow: hidden; }
        #sheet { margin: 48px; overflow: hidden; height: calc(100vh - 96px); }
        #pages { display: flow-root; }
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

    // Explicitly request a completion handler. Without one Swift may select
    // the fire-and-forget overload even if the call is marked with await.
    private func layout(_ script: String, in view: WKWebView, arguments: [String: Any] = [:]) async throws -> String {
        try await withCheckedThrowingContinuation { continuation in
            view.callAsyncJavaScript(script, arguments: arguments, in: nil, in: .defaultClient) { result in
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
    }

    private func renderPages(_ view: WKWebView) async throws -> PDFDocument {
        // Measure the continuous document. Move breaks above intersecting lines,
        // images and table rows before clipping each paper-sized viewport.
        let dimensions = try await layout("""
            await document.fonts.ready;
            const pages = document.getElementById('pages');
            const height = document.getElementById('sheet').clientHeight;
            const origin = pages.getBoundingClientRect().top;
            const total = pages.scrollHeight;
            if (!height || !total) throw new Error('No printable content');
            const spans = [];
            function add(rect) {
                const top = Math.floor(rect.top - origin), bottom = Math.ceil(rect.bottom - origin);
                if (bottom > top && bottom - top <= height) spans.push([top, bottom]);
            }
            const walker = document.createTreeWalker(pages, NodeFilter.SHOW_TEXT);
            const range = document.createRange();
            while (walker.nextNode()) {
                range.selectNodeContents(walker.currentNode);
                for (const rect of range.getClientRects()) add(rect);
            }
            for (const el of pages.querySelectorAll('tr,img,h1,h2,h3,h4,h5,h6'))
                add(el.getBoundingClientRect());
            spans.sort((a,b) => a[0]-b[0]);
            const breaks = [0];
            let cursor = 0;
            while (breaks[breaks.length-1] + height < total) {
                const start = breaks[breaks.length-1];
                let end = start + height;
                while (cursor < spans.length && spans[cursor][1] <= start) cursor++;
                for (let k = cursor; k < spans.length && spans[k][0] < end; k++) {
                    const [top, bottom] = spans[k];
                    if (top > start && bottom > end) end = top;
                }
                if (cursor === spans.length || spans[spans.length - 1][1] <= end) break;
                breaks.push(end);
            }
            breaks.push(total);
            return breaks.join(',');
            """, in: view)
        let breaks = dimensions.split(separator: ",").compactMap { Int($0) }
        guard breaks.count >= 2, breaks.first == 0 else {
            throw PrintError("WebKit did not return valid page breaks.")
        }
        let document = PDFDocument()
        let config = WKPDFConfiguration()
        config.rect = CGRect(origin: .zero, size: pageSize)
        for index in 0..<(breaks.count - 1) {
            guard snapshot === view else { throw CancellationError() }
            armTimeout()
            let top = breaks[index]
            let position = try await layout("""
                const sheet = document.getElementById('sheet');
                const pages = document.getElementById('pages');
                // Exclude adjacent blocks from PDF text extraction as well as
                // visually clipping them. PDFKit may index text beyond a clip.
                const origin = pages.getBoundingClientRect().top;
                const blocks = Array.from(pages.children);
                const visible = blocks.map(block => {
                    const r = block.getBoundingClientRect();
                    return r.bottom - origin > topOffset && r.top - origin < topOffset + height;
                });
                blocks.forEach((block, i) => block.style.visibility = visible[i] ? 'visible' : 'hidden');
                sheet.style.height = height + 'px';
                pages.style.transform = 'translateY(' + (-topOffset) + 'px)';
                return String(Math.round(sheet.getBoundingClientRect().top - pages.getBoundingClientRect().top));
                """, in: view, arguments: ["topOffset": top, "height": breaks[index + 1] - top])
            guard Int(position) == top else {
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
