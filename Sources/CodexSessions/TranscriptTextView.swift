import AppKit
import SwiftUI

enum TranscriptTextStyle: Equatable {
    case body, code, tool

    var font: NSFont {
        switch self {
        case .body: return .systemFont(ofSize: 13)
        case .code: return .monospacedSystemFont(ofSize: 12, weight: .regular)
        case .tool: return .monospacedSystemFont(ofSize: 11, weight: .regular)
        }
    }

    var lineSpacing: CGFloat { self == .body ? 6 : 5 }
}

struct SelectableTranscriptText: NSViewRepresentable {
    let text: String
    var style: TranscriptTextStyle = .body

    func makeNSView(context: Context) -> TranscriptTextView {
        let view = TranscriptTextView()
        view.setContent(text, style: style)
        return view
    }

    func updateNSView(_ view: TranscriptTextView, context: Context) {
        view.setContent(text, style: style)
    }

    func sizeThatFits(_ proposal: ProposedViewSize, nsView: TranscriptTextView, context: Context) -> CGSize? {
        nsView.measuredSize(proposedWidth: proposal.width)
    }
}

final class TranscriptTextView: NSTextView {
    private var source: String?
    private var contentStyle = TranscriptTextStyle.body
    private var measuredSizes: [CGFloat: CGSize] = [:]
    private var unwrappedWidth: CGFloat?
    private let measurementStorage = NSTextStorage()
    private let measurementManager = NSLayoutManager()
    private let measurementContainer = NSTextContainer(
        size: NSSize(width: 500, height: CGFloat.greatestFiniteMagnitude))

    init() {
        let storage = NSTextStorage()
        let manager = NSLayoutManager()
        let container = NSTextContainer(size: NSSize(width: 500, height: CGFloat.greatestFiniteMagnitude))
        storage.addLayoutManager(manager)
        manager.addTextContainer(container)
        super.init(frame: .zero, textContainer: container)
        measurementStorage.addLayoutManager(measurementManager)
        measurementManager.addTextContainer(measurementContainer)
        measurementContainer.lineFragmentPadding = 0
        measurementManager.allowsNonContiguousLayout = false
        isEditable = false
        isSelectable = true
        isRichText = true
        drawsBackground = false
        isVerticallyResizable = false
        isHorizontallyResizable = false
        textContainerInset = .zero
        container.lineFragmentPadding = 0
        container.widthTracksTextView = false
        container.heightTracksTextView = false
        manager.allowsNonContiguousLayout = false
        setContentHuggingPriority(.defaultLow, for: .horizontal)
        setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
    }

    required init?(coder: NSCoder) { nil }

    override var intrinsicContentSize: NSSize {
        NSSize(width: NSView.noIntrinsicMetric, height: NSView.noIntrinsicMetric)
    }

    func setContent(_ text: String, style: TranscriptTextStyle) {
        guard source != text || contentStyle != style else { return }
        source = text
        contentStyle = style
        measuredSizes.removeAll(keepingCapacity: true)
        unwrappedWidth = nil
        let paragraph = NSMutableParagraphStyle()
        paragraph.lineSpacing = style.lineSpacing
        let attributes: [NSAttributedString.Key: Any] = [
            .font: style.font, .foregroundColor: NSColor.labelColor, .paragraphStyle: paragraph,
        ]
        let content =
            style == .body
            ? TranscriptMarkdownText.render(text, font: style.font, lineSpacing: style.lineSpacing)
            : NSAttributedString(string: text, attributes: attributes)
        textStorage?.setAttributedString(content)
        measurementStorage.setAttributedString(content)
    }

    func measuredSize(proposedWidth: CGFloat?) -> CGSize {
        let width: CGFloat
        if contentStyle == .code {
            if unwrappedWidth == nil {
                unwrappedWidth = ceil(attributedString().size().width) + 1
            }
            width = max(1, unwrappedWidth ?? 1)
        } else {
            width = max(1, (proposedWidth?.isFinite == true ? proposedWidth : nil) ?? 500)
        }
        if let cached = measuredSizes[width] { return cached }
        measurementContainer.size = NSSize(width: width, height: CGFloat.greatestFiniteMagnitude)
        measurementManager.ensureLayout(for: measurementContainer)
        let height = max(
            ceil(measurementManager.usedRect(for: measurementContainer).height),
            ceil(contentStyle.font.pointSize + contentStyle.lineSpacing))
        let size = CGSize(width: width, height: height)
        if measuredSizes.count >= 16 { measuredSizes.removeAll(keepingCapacity: true) }
        measuredSizes[width] = size
        return size
    }

    override func setFrameSize(_ newSize: NSSize) {
        super.setFrameSize(newSize)
        let width = contentStyle == .code ? (unwrappedWidth ?? newSize.width) : newSize.width
        if let container = textContainer, container.size.width != width, width > 0 {
            container.size = NSSize(width: width, height: CGFloat.greatestFiniteMagnitude)
        }
    }
}
