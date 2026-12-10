import AppKit
import CodexSessionsCore

struct TranscriptMarkdownBlock: Identifiable, Equatable {
    let id: Int
    let text: String
    let language: String?

    static func parse(_ text: String) -> [TranscriptMarkdownBlock] {
        var blocks: [TranscriptMarkdownBlock] = []
        var lines: [String] = []
        var fence: Fence?

        func appendBlock(language: String?) {
            let content = lines.joined(separator: "\n")
            if language != nil || !content.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                blocks.append(TranscriptMarkdownBlock(id: blocks.count, text: content, language: language))
            }
            lines.removeAll(keepingCapacity: true)
        }

        for line in text.components(separatedBy: "\n") {
            if let currentFence = fence {
                if currentFence.closes(with: line) {
                    appendBlock(language: currentFence.language)
                    fence = nil
                } else {
                    lines.append(line)
                }
            } else if let opening = Fence(line: line) {
                appendBlock(language: nil)
                fence = opening
            } else {
                lines.append(line)
            }
        }
        if !lines.isEmpty || fence != nil { appendBlock(language: fence?.language) }
        return blocks
    }

    private struct Fence {
        let marker: Character
        let length: Int
        let language: String

        init?(line: String) {
            let logicalLine = line.hasSuffix("\r") ? String(line.dropLast()) : line
            let indentation = logicalLine.prefix(while: { $0 == " " })
            guard indentation.count <= 3 else { return nil }
            let content = logicalLine.dropFirst(indentation.count)
            guard let marker = content.first, marker == "`" || marker == "~" else { return nil }
            let length = content.prefix(while: { $0 == marker }).count
            guard length >= 3 else { return nil }
            let info = content.dropFirst(length).trimmingCharacters(in: .whitespaces)
            guard marker != "`" || !info.contains("`") else { return nil }
            self.marker = marker
            self.length = length
            language = info
        }

        func closes(with line: String) -> Bool {
            let logicalLine = line.hasSuffix("\r") ? String(line.dropLast()) : line
            let indentation = logicalLine.prefix(while: { $0 == " " })
            guard indentation.count <= 3 else { return false }
            let content = logicalLine.dropFirst(indentation.count)
            let markerCount = content.prefix(while: { $0 == marker }).count
            return markerCount >= length && content.dropFirst(markerCount).allSatisfy { $0 == " " || $0 == "\t" }
        }
    }
}

@MainActor
enum TranscriptMarkdownText {
    static func render(_ text: String, font: NSFont, lineSpacing: CGFloat) -> NSAttributedString {
        let content = NSMutableAttributedString(string: "")
        let lines = text.components(separatedBy: "\n")
        var index = 0
        while index < lines.count {
            let paragraphStart = index
            let line = lines[index]
            let presentation = Paragraph(line: line)
            var inlineText = presentation.text
            var codeDelimiter = unclosedCodeDelimiter(in: inlineText)
            while codeDelimiter != nil, index + 1 < lines.count {
                index += 1
                inlineText += "\n" + lines[index]
                codeDelimiter = unclosedCodeDelimiter(in: lines[index], startingWith: codeDelimiter)
            }
            let paragraph = NSMutableParagraphStyle()
            paragraph.lineSpacing = lineSpacing
            var paragraphFont = font
            var textColor = NSColor.labelColor

            if presentation.quoteDepth > 0 {
                paragraph.headIndent = CGFloat(min(presentation.quoteDepth, 4)) * 14
                paragraph.firstLineHeadIndent = paragraph.headIndent
                paragraph.paragraphSpacing = 3
                textColor = .secondaryLabelColor
            }
            if let marker = presentation.listMarker {
                let markerIndent = paragraph.headIndent + CGFloat(min(presentation.indentation, 12)) * 6
                let contentIndent = markerIndent + max(20, CGFloat(marker.count) * 8 + 8)
                paragraph.firstLineHeadIndent = markerIndent
                paragraph.headIndent = contentIndent
                paragraph.tabStops = [NSTextTab(textAlignment: .left, location: contentIndent, options: [:])]
                paragraph.defaultTabInterval = 24
                paragraph.paragraphSpacing = 4
            }
            if let headingLevel = presentation.headingLevel {
                paragraphFont = .systemFont(ofSize: max(font.pointSize, 17 - CGFloat(headingLevel)), weight: .semibold)
                paragraph.paragraphSpacingBefore = paragraphStart == 0 ? 0 : 8
                paragraph.paragraphSpacing = 4
            } else if line.trimmingCharacters(in: .whitespaces).isEmpty {
                paragraphFont = .systemFont(ofSize: 6)
                paragraph.lineSpacing = 0
            }

            let attributes: [NSAttributedString.Key: Any] = [
                .font: paragraphFont, .foregroundColor: textColor, .paragraphStyle: paragraph,
            ]
            if let marker = presentation.listMarker {
                content.append(NSAttributedString(string: marker + "\t", attributes: attributes))
            }
            appendInline(inlineText, attributes: attributes, font: paragraphFont, to: content)
            if index < lines.count - 1 {
                content.append(NSAttributedString(string: "\n", attributes: attributes))
            }
            index += 1
        }
        if !hasDisplayableText(content.string), hasDisplayableText(text) {
            let paragraph = NSMutableParagraphStyle()
            paragraph.lineSpacing = lineSpacing
            return NSAttributedString(
                string: text,
                attributes: [
                    .font: font, .foregroundColor: NSColor.labelColor, .paragraphStyle: paragraph,
                ])
        }
        return content
    }

    private static func hasDisplayableText(_ text: String) -> Bool {
        text.unicodeScalars.contains {
            !$0.properties.isWhitespace && !$0.properties.isDefaultIgnorableCodePoint
                && $0.properties.generalCategory != .control
        }
    }

    private static func unclosedCodeDelimiter(in text: String, startingWith delimiter: Int? = nil) -> Int? {
        var openDelimiter = delimiter
        var position = text.startIndex
        while position < text.endIndex {
            if text[position] == "\\", openDelimiter == nil {
                position = text.index(after: position)
                if position < text.endIndex { position = text.index(after: position) }
                continue
            }
            guard text[position] == "`" else {
                position = text.index(after: position)
                continue
            }
            var markerCount = 0
            while position < text.endIndex, text[position] == "`" {
                markerCount += 1
                position = text.index(after: position)
            }
            if openDelimiter == nil {
                openDelimiter = markerCount
            } else if openDelimiter == markerCount {
                openDelimiter = nil
            }
        }
        return openDelimiter
    }

    private static func appendInline(
        _ text: String, attributes: [NSAttributedString.Key: Any], font: NSFont, to content: NSMutableAttributedString
    ) {
        guard
            let parsed = try? AttributedString(
                markdown: text, options: .init(interpretedSyntax: .inlineOnlyPreservingWhitespace)
            )
        else {
            content.append(NSAttributedString(string: text, attributes: attributes))
            return
        }
        for run in parsed.runs {
            var runAttributes = attributes
            if let intent = run.inlinePresentationIntent {
                var runFont = font
                if intent.contains(.code) {
                    runFont = .monospacedSystemFont(ofSize: max(12, font.pointSize - 1), weight: .regular)
                    runAttributes[.backgroundColor] = NSColor.controlBackgroundColor
                }
                if intent.contains(.stronglyEmphasized) {
                    runFont = NSFontManager.shared.convert(runFont, toHaveTrait: .boldFontMask)
                }
                if intent.contains(.emphasized) {
                    runFont = NSFontManager.shared.convert(runFont, toHaveTrait: .italicFontMask)
                }
                runAttributes[.font] = runFont
                if intent.contains(.strikethrough) {
                    runAttributes[.strikethroughStyle] = NSUnderlineStyle.single.rawValue
                }
            }
            if let link = run.link { runAttributes[.link] = link }
            var renderedText = String(parsed[run.range].characters)
            if let imageURL = run.imageURL, renderedText == "\u{FFFC}" || !hasDisplayableText(renderedText) {
                renderedText = "[\(L10n.string("图片：%@", imageURL.absoluteString))]"
            }
            content.append(NSAttributedString(string: renderedText, attributes: runAttributes))
        }
    }

    private struct Paragraph {
        var text: String
        var headingLevel: Int?
        var listMarker: String?
        var quoteDepth = 0
        var indentation = 0

        init(line: String) {
            text = line
            let leading = line.prefix(while: { $0 == " " || $0 == "\t" })
            indentation = leading.reduce(0) { $0 + ($1 == "\t" ? 4 : 1) }
            var remaining = line.dropFirst(leading.count)
            while indentation < 4, remaining.first == ">" {
                quoteDepth += 1
                remaining = remaining.dropFirst()
                if remaining.first == " " { remaining = remaining.dropFirst() }
            }
            if quoteDepth > 0 { text = String(remaining) }

            let headingCount = remaining.prefix(while: { $0 == "#" }).count
            if indentation < 4, (1...6).contains(headingCount),
                remaining.dropFirst(headingCount).first.map({ $0 == " " || $0 == "\t" }) ?? true
            {
                headingLevel = headingCount
                text = remaining.dropFirst(headingCount).trimmingCharacters(in: .whitespaces)
                let closingCount = text.reversed().prefix(while: { $0 == "#" }).count
                let beforeClosing = text.dropLast(closingCount)
                if closingCount > 0, beforeClosing.last == " " || beforeClosing.last == "\t" {
                    text = beforeClosing.trimmingCharacters(in: .whitespaces)
                }
                return
            }

            if let marker = remaining.first, ["-", "+", "*"].contains(marker),
                remaining.dropFirst().first.map({ $0 == " " || $0 == "\t" }) == true
            {
                remaining = remaining.dropFirst().drop(while: { $0 == " " || $0 == "\t" })
                listMarker = "•"
                if remaining.hasPrefix("[ ]") || remaining.hasPrefix("[x]") || remaining.hasPrefix("[X]") {
                    let afterTask = remaining.dropFirst(3)
                    if afterTask.isEmpty || afterTask.first == " " || afterTask.first == "\t" {
                        listMarker = remaining.hasPrefix("[ ]") ? "☐" : "☑"
                        remaining = afterTask.drop(while: { $0 == " " || $0 == "\t" })
                    }
                }
                text = String(remaining)
                return
            }

            let number = remaining.prefix(while: { $0.isASCII && $0.isNumber })
            let afterNumber = remaining.dropFirst(number.count)
            if (1...9).contains(number.count), let delimiter = afterNumber.first, delimiter == "." || delimiter == ")",
                afterNumber.dropFirst().first.map({ $0 == " " || $0 == "\t" }) == true
            {
                listMarker = String(number) + String(delimiter)
                text = String(afterNumber.dropFirst().drop(while: { $0 == " " || $0 == "\t" }))
            }
        }
    }
}
