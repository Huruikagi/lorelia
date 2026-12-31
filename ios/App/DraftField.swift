import SwiftUI
import UIKit

enum PerformanceCue: String, CaseIterable {
    case speech = "台詞", thought = "心の声"

    var pair: (String, String) { self == .speech ? ("「", "」") : ("（", "）") }

    // UIKit reports selection in UTF-16, including for emoji and composed kana.
    func inserting(in text: String, at selection: NSRange) -> (String, NSRange) {
        let range = Range(selection, in: text) ?? (text.endIndex..<text.endIndex)
        let selected = String(text[range])
        let (left, right) = pair
        let result = text.replacingCharacters(in: range, with: left + selected + right)
        let caret = NSRange(range, in: text).location + left.utf16.count
        return (result, NSRange(location: caret, length: selected.utf16.count))
    }

    static func valid(_ text: String) -> Bool {
        guard !text.isEmpty, text.count <= 2000 else { return false }
        let content = ["【台詞】", "【行動】", "【心の声】", "【自由】"].reduce(text) {
            $0.replacingOccurrences(of: $1, with: "")
        }
        return content.contains { !$0.isWhitespace && !"「」（）".contains($0) }
    }
}

// Both fields share the last selection, without publishing every cursor movement.
@MainActor final class DraftCursor {
    weak var composer: UITextView?
    weak var editor: UITextView?
    private var anchor: (text: String, selection: NSRange)?

    func remember(_ field: UITextView) {
        anchor = field.text.isEmpty ? nil : (field.text, field.selectedRange)
    }

    func selection(in text: String) -> NSRange {
        if let anchor, anchor.text == text, Range(anchor.selection, in: text) != nil {
            return anchor.selection
        }
        return NSRange(location: text.utf16.count, length: 0)
    }

    func finishTyping() {
        guard let composer, composer.isFirstResponder else { return }
        composer.unmarkText()
        remember(composer)
        composer.resignFirstResponder()
    }

    func insert(_ cue: PerformanceCue, draft: Binding<String>) {
        guard let editor else { return }
        editor.unmarkText()
        let text = editor.text ?? ""
        let range = editor.isFirstResponder ? editor.selectedRange : selection(in: text)
        let (result, caret) = cue.inserting(in: text, at: range)
        editor.becomeFirstResponder()
        editor.text = result
        editor.invalidateIntrinsicContentSize()
        editor.selectedRange = caret
        remember(editor)
        draft.wrappedValue = result
        editor.scrollRangeToVisible(caret)
    }
}

// UITextView also supports precise insertion on iOS 17.
struct DraftField: UIViewRepresentable {
    @Binding var text: String
    let cursor: DraftCursor
    var expanded = false
    @Environment(\.isEnabled) private var enabled

    func makeCoordinator() -> Coordinator { Coordinator(text: $text, cursor: cursor) }

    func makeUIView(context: Context) -> UITextView {
        let view = UITextView()
        view.backgroundColor = .clear
        view.font = .preferredFont(forTextStyle: .body)
        view.adjustsFontForContentSizeCategory = true
        view.textContainerInset = UIEdgeInsets(top: 8, left: 4, bottom: 8, right: 4)
        view.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
        view.accessibilityLabel = "あなたの台詞や行動"
        view.delegate = context.coordinator
        if expanded { cursor.editor = view } else { cursor.composer = view }
        return view
    }

    func updateUIView(_ view: UITextView, context: Context) {
        if view.isEditable != enabled { view.isEditable = enabled }
        if view.isSelectable != enabled { view.isSelectable = enabled }
        guard view.markedTextRange == nil else { return }
        if view.text != text { view.text = text }
        if !view.isFirstResponder {
            let range = cursor.selection(in: text)
            if view.selectedRange != range { view.selectedRange = range }
        }
    }

    func sizeThatFits(_ proposal: ProposedViewSize, uiView: UITextView, context: Context) -> CGSize? {
        guard let width = proposal.width, width > 0, width.isFinite else { return nil }
        let line = ceil(uiView.font?.lineHeight ?? 21)
        let height = uiView.sizeThatFits(CGSize(width: width, height: .greatestFiniteMagnitude)).height
        let minimum = line * (expanded ? 4 : 1) + 16
        let maximum = line * (expanded ? 10 : 5) + 16
        return CGSize(width: width, height: min(maximum, max(minimum, height)))
    }

    @MainActor final class Coordinator: NSObject, UITextViewDelegate {
        let text: Binding<String>
        let cursor: DraftCursor

        init(text: Binding<String>, cursor: DraftCursor) {
            self.text = text
            self.cursor = cursor
        }

        func textViewDidChange(_ textView: UITextView) {
            cursor.remember(textView)
            text.wrappedValue = textView.text
            textView.invalidateIntrinsicContentSize()
        }

        func textViewDidChangeSelection(_ textView: UITextView) {
            if textView.isFirstResponder { cursor.remember(textView) }
        }
    }
}
