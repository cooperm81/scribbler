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

    func start(source: String, title: String, markdown: Bool) {
        guard !busy else { return }
        busy = true
        self.title = title
        let configuration = WKWebViewConfiguration()
        configuration.defaultWebpagePreferences.allowsContentJavaScript = false
        let view = WKWebView(frame: NSRect(x: 0, y: 0, width: 720, height: 960),
                             configuration: configuration)
        snapshot = view
        view.navigationDelegate = self

        // A div preserves an initial newline that HTML strips from a pre element.
        let content = markdown
            ? HTMLRenderer.render(Document(parsing: source))
            : "<div class=\"source\">\(HTMLRenderer.escape(source))</div>"
        let styles = """
        <style>
        :root { color-scheme: light; }
        body { margin: 0; color: black; background: white; font-size: 11pt; }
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
        let html = MarkdownPreviewView.makePage(styles: styles, content: content)
        view.loadHTMLString(html, baseURL: nil)
    }

    func webView(_ webView: WKWebView, didFinish navigation: WKNavigation!) {
        guard webView === snapshot else { return }
        // Finish the WebKit navigation callback before entering a modal print loop.
        DispatchQueue.main.async { [weak self] in
            guard let self, self.snapshot === webView else { return }
            self.printSnapshot(webView)
        }
    }

    private func printSnapshot(_ webView: WKWebView) {
        defer { reset() }
        let info = NSPrintInfo.shared.copy() as! NSPrintInfo
        info.horizontalPagination = .fit
        info.verticalPagination = .automatic
        info.isVerticallyCentered = false

        do {
            let document = try renderPages(webView, info: info)
            guard snapshot === webView else { return }
            guard document.pageCount > 0, hasVisibleContent(document) else {
                throw PrintError("The rendered pages are blank. Nothing was sent to the printer.")
            }
            // The panel and the printer now consume the same immutable pages.
            let job: NSPrintOperation? = document.printOperation(
                for: info, scalingMode: .pageScaleDownToFit, autoRotate: true)
            guard let job else { throw PrintError("Could not prepare the PDF for printing.") }
            job.jobTitle = title
            withExtendedLifetime(document) { _ = job.run() }
        } catch {
            guard snapshot === webView else { return }
            NSAlert(error: error).runModal()
        }
    }

    private struct PrintError: LocalizedError {
        let errorDescription: String?
        init(_ message: String) { errorDescription = message }
    }

    private func renderPages(_ webView: WKWebView, info: NSPrintInfo) throws -> PDFDocument {
        // Use WebKit's paginated layout. A web view screenshot would be a single tall page.
        let files = FileManager.default
        let directory = files.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try files.createDirectory(at: directory, withIntermediateDirectories: false,
                                  attributes: [.posixPermissions: 0o700])
        defer { try? files.removeItem(at: directory) }
        let url = directory.appendingPathComponent("pages.pdf")
        let layout = info.copy() as! NSPrintInfo
        layout.jobDisposition = .save
        layout.dictionary()[NSPrintInfo.AttributeKey.jobSavingURL] = url as NSURL
        layout.dictionary()[NSPrintInfo.AttributeKey.allPages] = true
        let render = webView.printOperation(with: layout)
        render.showsPrintPanel = false
        render.showsProgressPanel = false
        render.canSpawnSeparateThread = false
        guard render.run(), let pdf = PDFDocument(data: try Data(contentsOf: url)) else {
            throw PrintError("Scribbler could not render the print pages.")
        }
        return pdf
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
        snapshot?.navigationDelegate = nil
        snapshot = nil
        busy = false
    }

    private func failed(_ view: WKWebView, _ error: Error) {
        guard view === snapshot else { return }
        reset()
        NSAlert(error: error).runModal()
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
