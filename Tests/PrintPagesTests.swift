import AppKit
import PDFKit

@main
struct PrintPagesTests {
    @MainActor static func main() {
        let app = NSApplication.shared
        app.setActivationPolicy(.accessory)
        let printer = DocumentPrinter()
        let markers = (1...180).map { "Marker\($0)End" }
        let source = markers.map { "# \($0)\n\nA paragraph of text for pagination." }.joined(separator: "\n\n")
        var markdown = true
        printer.onPrepared = { result in
            switch result {
            case .failure(let error): fatalError(error.localizedDescription)
            case .success(let pdf):
                let pages = (0..<pdf.pageCount).map { pdf.page(at: $0)?.string ?? "" }
                precondition(pages.count > 1 && pages.allSatisfy { !$0.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty }, "Empty PDF page")
                let text = pages.joined(separator: "\n")
                for marker in markers {
                    precondition(text.components(separatedBy: marker).count == 2, "Missing or duplicate \(marker)")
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
