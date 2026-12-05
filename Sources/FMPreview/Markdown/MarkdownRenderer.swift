import AppKit
import Foundation

/// Rendered rich text crossing from the preview task to the main actor. NSAttributedString is immutable here.
public struct RichText: @unchecked Sendable {
    public let attributed: NSAttributedString
    /// Kept so a preview font size change can re-render.
    public let source: String
    public let textSize: CGFloat
}

/// Markdown → styled NSAttributedString (GitHub-like look, native fonts). Parsing is Foundation's CommonMark/GFM
/// parser (`AttributedString(markdown:)` with full syntax); this maps its PresentationIntent blocks to paragraph
/// styles, NSTextBlocks (code blocks, quotes, rules) and NSTextTables. Thread-safe: no views, no main-actor state.
/// The result needs a TextKit 1 text view (NSTextBlock/NSTextTable).
public enum MarkdownRenderer {
    public static let extensions: Set<String> = ["md", "markdown", "mdown", "mkd", "mkdn", "mdx"]

    public static func render(_ source: String, textSize: CGFloat) -> RichText {
        RichText(attributed: attributed(source, textSize: textSize), source: source, textSize: textSize)
    }

    static func attributed(_ source: String, textSize size: CGFloat) -> NSAttributedString {
        let options = AttributedString.MarkdownParsingOptions(
            allowsExtendedAttributes: true, interpretedSyntax: .full, failurePolicy: .returnPartiallyParsedIfPossible)
        guard let doc = try? AttributedString(markdown: source, options: options) else {
            return NSAttributedString(string: source, attributes: [.font: NSFont.systemFont(ofSize: size),
                                                                    .foregroundColor: NSColor.labelColor])
        }
        var r = Renderer(size: size)
        for run in doc.runs {
            r.append(String(doc[run.range].characters), block: run.presentationIntent,
                     inline: run.inlinePresentationIntent, link: run.link, imageURL: run.imageURL)
        }
        return r.finish()
    }
}

private struct Renderer {
    let size: CGFloat
    let out = NSMutableAttributedString()
    /// Identity of the leaf block the current paragraph belongs to.
    private var leafID: Int?
    private var paragraphStart = 0
    private var currentBlock: PresentationIntent?
    /// NSTextTable per table identity.
    private var tables: [Int: NSTextTable] = [:]

    init(size: CGFloat) { self.size = size }

    private var body: NSFont { .systemFont(ofSize: size) }
    private var mono: NSFont {
        NSFont(name: "FiraCode-Regular", size: size * 0.9) ?? .monospacedSystemFont(ofSize: size * 0.9, weight: .regular)
    }

    mutating func append(_ text: String, block: PresentationIntent?, inline: InlinePresentationIntent?,
                         link: URL?, imageURL: URL?) {
        let leaf = block?.components.first?.identity
        if leaf != leafID || out.length == 0 {
            closeParagraph()
            leafID = leaf
            currentBlock = block
            paragraphStart = out.length
            if let block { out.append(NSAttributedString(string: prefix(for: block), attributes: baseAttributes(block))) }
        }
        var attrs = baseAttributes(block)
        var font = attrs[.font] as! NSFont
        var t = text
        if isCodeBlock(block) {
            if t.hasSuffix("\n") { t.removeLast() }
            // One paragraph per code block, so spacing and the background block wrap all lines together.
            t = t.replacingOccurrences(of: "\n", with: "\u{2028}")
        } else {
            if let inline {
                if inline.contains(.code) {
                    font = mono
                    attrs[.backgroundColor] = NSColor.labelColor.withAlphaComponent(0.08)
                    attrs[.foregroundColor] = NSColor.systemPink
                }
                var traits: NSFontDescriptor.SymbolicTraits = []
                if inline.contains(.stronglyEmphasized) { traits.insert(.bold) }
                if inline.contains(.emphasized) { traits.insert(.italic) }
                if !traits.isEmpty {
                    let d = font.fontDescriptor.withSymbolicTraits(font.fontDescriptor.symbolicTraits.union(traits))
                    font = NSFont(descriptor: d, size: font.pointSize) ?? font
                }
                if inline.contains(.strikethrough) { attrs[.strikethroughStyle] = NSUnderlineStyle.single.rawValue }
            }
            if let link {
                attrs[.link] = link
                attrs[.foregroundColor] = NSColor.linkColor
            }
            if imageURL != nil {
                t = "🖼 " + t
                attrs[.foregroundColor] = NSColor.secondaryLabelColor
            }
            // Soft line breaks arrive as "\n" inside a paragraph; keep them as line separators.
            t = t.replacingOccurrences(of: "\n", with: "\u{2028}")
        }
        attrs[.font] = font
        out.append(NSAttributedString(string: t, attributes: attrs))
    }

    mutating func finish() -> NSAttributedString {
        closeParagraph()
        // Drop the trailing paragraph break.
        if out.length > 0, out.string.hasSuffix("\n") { out.deleteCharacters(in: NSRange(location: out.length - 1, length: 1)) }
        return out
    }

    private mutating func closeParagraph() {
        guard out.length > paragraphStart || currentBlock != nil else { return }
        let block = currentBlock
        if out.length == paragraphStart, block.map(isRule) != true { // empty paragraph
            if block == nil { return }
        }
        out.append(NSAttributedString(string: "\n", attributes: baseAttributes(block)))
        let range = NSRange(location: paragraphStart, length: out.length - paragraphStart)
        out.addAttribute(.paragraphStyle, value: paragraphStyle(block), range: range)
        paragraphStart = out.length
        currentBlock = nil
    }

    // MARK: Block styling

    private func kinds(_ b: PresentationIntent?) -> [PresentationIntent.Kind] { b?.components.map(\.kind) ?? [] }

    private func isCodeBlock(_ b: PresentationIntent?) -> Bool {
        kinds(b).contains { if case .codeBlock = $0 { true } else { false } }
    }

    private func isRule(_ b: PresentationIntent) -> Bool {
        kinds(b).contains { if case .thematicBreak = $0 { true } else { false } }
    }

    private func headerLevel(_ b: PresentationIntent?) -> Int? {
        for k in kinds(b) { if case let .header(level) = k { return level } }
        return nil
    }

    private func quoteDepth(_ b: PresentationIntent?) -> Int {
        kinds(b).filter { if case .blockQuote = $0 { true } else { false } }.count
    }

    private func listDepth(_ b: PresentationIntent?) -> Int {
        kinds(b).filter { if case .listItem = $0 { true } else { false } }.count
    }

    private func isTableHeader(_ b: PresentationIntent?) -> Bool {
        kinds(b).contains { if case .tableHeaderRow = $0 { true } else { false } }
    }

    private func baseAttributes(_ b: PresentationIntent?) -> [NSAttributedString.Key: Any] {
        var font = body
        var color = NSColor.labelColor
        if let level = headerLevel(b) {
            let scale: [CGFloat] = [1.9, 1.5, 1.25, 1.1, 1.0, 0.95]
            font = .systemFont(ofSize: (size * scale[min(level, 6) - 1]).rounded(), weight: level <= 2 ? .bold : .semibold)
            if level == 6 { color = .secondaryLabelColor }
        } else if isCodeBlock(b) {
            font = mono
        } else if let b, isRule(b) {
            font = .systemFont(ofSize: 2)
        } else if isTableHeader(b) {
            font = .systemFont(ofSize: size, weight: .semibold)
        }
        if quoteDepth(b) > 0 { color = .secondaryLabelColor }
        return [.font: font, .foregroundColor: color]
    }

    /// List bullet / number at the start of a list item's first paragraph.
    private func prefix(for b: PresentationIntent) -> String {
        let comps = b.components
        guard let itemIndex = comps.firstIndex(where: { if case .listItem = $0.kind { true } else { false } }),
              case let .listItem(ordinal) = comps[itemIndex].kind else { return "" }
        // Only the item's first paragraph gets the marker: the leaf must be the item's direct child.
        guard itemIndex == 1 else { return "" }
        let ordered = comps[(itemIndex + 1)...].first.map { if case .orderedList = $0.kind { true } else { false } } ?? false
        let depth = listDepth(b)
        return ordered ? "\t\(ordinal).\t" : "\t\(["•", "◦", "▪︎"][(depth - 1) % 3])\t"
    }

    private mutating func paragraphStyle(_ b: PresentationIntent?) -> NSParagraphStyle {
        let p = NSMutableParagraphStyle()
        p.lineSpacing = size * 0.25
        p.paragraphSpacing = size * 0.75
        guard let b else { return p }

        if let level = headerLevel(b) {
            p.paragraphSpacingBefore = level <= 2 ? size * 1.1 : size * 0.8
            p.paragraphSpacing = size * 0.45
            if level <= 2 { // GitHub-style hairline under h1/h2
                let block = fullWidthBlock()
                block.setWidth(1, type: .absoluteValueType, for: .border, edge: .maxY)
                block.setBorderColor(.separatorColor, for: .maxY)
                block.setWidth(size * 0.3, type: .absoluteValueType, for: .padding, edge: .maxY)
                p.textBlocks = [block]
            }
        }

        let depth = listDepth(b)
        if depth > 0 {
            let indent = CGFloat(depth) * size * 1.6
            p.tabStops = [NSTextTab(textAlignment: .right, location: indent - size * 0.5),
                          NSTextTab(textAlignment: .left, location: indent)]
            p.headIndent = indent
            p.firstLineHeadIndent = prefix(for: b).isEmpty ? indent : 0
            p.paragraphSpacing = size * 0.3
        }

        let quotes = quoteDepth(b)
        var blocks = p.textBlocks
        for _ in 0..<quotes {
            let q = fullWidthBlock()
            q.setWidth(3, type: .absoluteValueType, for: .border, edge: .minX)
            q.setBorderColor(.tertiaryLabelColor, for: .minX)
            q.setWidth(size * 0.8, type: .absoluteValueType, for: .padding, edge: .minX)
            q.setWidth(2, type: .absoluteValueType, for: .margin, edge: .minX)
            blocks.append(q)
        }

        if isCodeBlock(b) {
            let c = fullWidthBlock()
            c.backgroundColor = NSColor.labelColor.withAlphaComponent(0.06)
            c.setWidth(size * 0.8, type: .absoluteValueType, for: .padding)
            c.setWidth(0.5, type: .absoluteValueType, for: .border)
            c.setBorderColor(NSColor.separatorColor)
            blocks.append(c)
            p.lineSpacing = 2
        }

        if isRule(b) {
            let r = fullWidthBlock()
            r.setWidth(1, type: .absoluteValueType, for: .border, edge: .maxY)
            r.setBorderColor(.separatorColor, for: .maxY)
            blocks.append(r)
            p.lineSpacing = 0
            p.paragraphSpacingBefore = size * 0.4
        }

        if let cell = tableCell(b) {
            blocks.append(cell)
            p.paragraphSpacing = 0
        }
        p.textBlocks = blocks
        return p
    }

    /// Plain NSTextBlocks shrink-wrap to nothing without an explicit width.
    private func fullWidthBlock() -> NSTextBlock {
        let b = NSTextBlock()
        b.setValue(100, type: .percentageValueType, for: .width)
        return b
    }

    private mutating func tableCell(_ b: PresentationIntent) -> NSTextTableBlock? {
        var column: Int?, row: Int?, columns = 0, tableID: Int?
        for c in b.components {
            switch c.kind {
            case let .tableCell(columnIndex): column = columnIndex
            case .tableHeaderRow: row = 0
            case let .tableRow(rowIndex): row = rowIndex
            case let .table(cols): columns = cols.count; tableID = c.identity
            default: break
            }
        }
        guard let column, let row, let tableID, columns > 0 else { return nil }
        let table = tables[tableID] ?? {
            let t = NSTextTable()
            t.numberOfColumns = columns
            t.collapsesBorders = true
            t.hidesEmptyCells = false
            t.layoutAlgorithm = .automaticLayoutAlgorithm
            return t
        }()
        tables[tableID] = table
        let cell = NSTextTableBlock(table: table, startingRow: row, rowSpan: 1, startingColumn: column, columnSpan: 1)
        cell.setWidth(0.5, type: .absoluteValueType, for: .border)
        cell.setBorderColor(.separatorColor)
        cell.setWidth(size * 0.5, type: .absoluteValueType, for: .padding)
        if row == 0 { cell.backgroundColor = NSColor.labelColor.withAlphaComponent(0.05) }
        return cell
    }
}

/// A finished TextKit 1 layout of rendered rich text at a fixed width. Built off the main thread (TextKit 1 objects
/// not attached to a view may be used from any one thread at a time), then handed to the main thread, which only
/// draws visible glyphs from it. Never mutated after `make`.
public final class RichLayout: @unchecked Sendable {
    public let storage: NSTextStorage
    public let layoutManager: NSLayoutManager
    public let container: NSTextContainer
    public let width: CGFloat
    public let height: CGFloat
    public let source: RichText

    private init(_ rich: RichText, width: CGFloat) {
        source = rich
        self.width = width
        storage = NSTextStorage(attributedString: rich.attributed)
        layoutManager = NSLayoutManager()
        layoutManager.backgroundLayoutEnabled = false
        layoutManager.allowsNonContiguousLayout = false
        container = NSTextContainer(size: NSSize(width: width, height: .greatestFiniteMagnitude))
        container.lineFragmentPadding = 0
        layoutManager.addTextContainer(container)
        storage.addLayoutManager(layoutManager)
        layoutManager.ensureLayout(for: container)
        height = ceil(layoutManager.usedRect(for: container).height)
    }

    public static func make(_ rich: RichText, width: CGFloat) -> RichLayout { RichLayout(rich, width: width) }
}
