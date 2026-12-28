import SwiftUI

/// Lightweight renderer for the AI's Markdown. Handles `#`/`##`/`###` headings, `-`/`*` bullets and
/// `**bold**`/`*italic*` inline styling across paragraphs — `Text(markdown:)` alone only does inline
/// styling, so ATX headings would otherwise show up as literal "## ..." text.
struct MarkdownText: View {
    let markdown: String

    private enum Block {
        case heading(String)
        case bullet(String)
        case paragraph(String)
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            ForEach(Array(blocks.enumerated()), id: \.offset) { _, block in
                switch block {
                case .heading(let text):
                    Text(inline(text))
                        .font(.headline).foregroundStyle(Theme.text)
                        .padding(.top, 6)
                        .frame(maxWidth: .infinity, alignment: .leading)
                case .bullet(let text):
                    HStack(alignment: .firstTextBaseline, spacing: 8) {
                        Text("•").foregroundStyle(Theme.accent)
                        Text(inline(text)).foregroundStyle(Theme.text)
                            .frame(maxWidth: .infinity, alignment: .leading)
                    }
                    .font(.callout)
                case .paragraph(let text):
                    Text(inline(text))
                        .font(.callout).foregroundStyle(Theme.text)
                        .frame(maxWidth: .infinity, alignment: .leading)
                }
            }
        }
    }

    /// Group raw lines into heading / bullet / paragraph blocks (consecutive prose lines merge into
    /// one paragraph; blank lines break paragraphs).
    private var blocks: [Block] {
        var out: [Block] = []
        var para: [String] = []
        func flush() {
            if !para.isEmpty { out.append(.paragraph(para.joined(separator: " "))); para = [] }
        }
        for raw in CoachCopy.display(markdown).components(separatedBy: "\n") {
            let line = raw.trimmingCharacters(in: .whitespaces)
            if line.isEmpty {
                flush()
            } else if let h = heading(line) {
                flush(); out.append(.heading(h))
            } else if let b = bullet(line) {
                flush(); out.append(.bullet(b))
            } else {
                para.append(line)
            }
        }
        flush()
        return out
    }

    private func heading(_ line: String) -> String? {
        guard line.first == "#" else { return nil }
        return String(line.drop { $0 == "#" }).trimmingCharacters(in: .whitespaces)
    }

    private func bullet(_ line: String) -> String? {
        for marker in ["- ", "* "] where line.hasPrefix(marker) {
            return String(line.dropFirst(marker.count)).trimmingCharacters(in: .whitespaces)
        }
        return nil
    }

    private func inline(_ s: String) -> AttributedString {
        (try? AttributedString(
            markdown: s,
            options: .init(interpretedSyntax: .inlineOnlyPreservingWhitespace)
        )) ?? AttributedString(s)
    }
}
