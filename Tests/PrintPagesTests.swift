import AppKit
import PDFKit

@main
struct PrintPagesTests {
    @MainActor static func main() {
        func fail(_ message: String) -> Never {
            FileHandle.standardError.write(Data(("Test failure: " + message + "\n").utf8))
            exit(1)
        }
        let app = NSApplication.shared
        app.setActivationPolicy(.accessory)
        let printer = DocumentPrinter()
        let markers = (1...180).map { "Marker\($0)End" }
        let source = markers.map { "# \($0)\n\nA paragraph of text for pagination." }.joined(separator: "\n\n")
        var markdown = true
        printer.onPrepared = { result in
            switch result {
            case .failure(let error): fail(error.localizedDescription)
            case .success(let pdf):
                let pages = (0..<pdf.pageCount).map { pdf.page(at: $0)?.string ?? "" }
                for (i, page) in pages.enumerated() {
                    NSLog("Page %d: %@ ... %@", i, String(page.prefix(32)), String(page.suffix(32)))
                }
                guard pages.count > 1, pages.allSatisfy({ !$0.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty }) else { fail("Empty or single page") }
                let text = pages.joined(separator: "\n")
                for marker in markers {
                    guard text.components(separatedBy: marker).count == 2 else { fail("Expected one \(marker), found \(text.components(separatedBy: marker).count - 1) on pages \(pages.indices.filter { pages[$0].contains(marker) })") }
                }
                print("Verified \(pages.count) pages, markdown=\(markdown)")
                if markdown {
                    markdown = false
                    DispatchQueue.main.async { printer.start(source: source, title: "Text", markdown: false) }
                } else { exit(0) }
            }
        }
        DispatchQueue.main.async { printer.start(source: source, title: "Markdown", markdown: true) }
        app.run()
    }
}
