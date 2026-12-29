import AppKit
import SwiftUI

struct CorrectionEditor: View {
    let text: String
    @ObservedObject var store: Store
    @State var wrong = ""
    @State var right = ""
    @State private var includeVariant = false
    @State private var includeTerm = false
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        let draft = CorrectionDraft(wrong: wrong, right: right, includeTerm: includeTerm, includeVariant: includeVariant)
        let problem = draft.problem(in: text, config: store.config)
        VStack(spacing: 0) {
            Form {
                Section("在识别原文中选出错词") {
                    TranscriptSelection(text: text, selection: $wrong)
                        .frame(height: 72)
                }
                Section {
                    TextField("错误写法", text: $wrong, prompt: Text("选中或输入错词"))
                    TextField("正确写法", text: $right, prompt: Text("输入正确写法"))
                    if let variant = draft.variant {
                        Toggle("也替换「\(variant)」", isOn: $includeVariant)
                            .toggleStyle(.checkbox)
                    }
                    Toggle("同时把正确写法加入“专有名词”", isOn: $includeTerm)
                        .toggleStyle(.checkbox)
                } footer: {
                    Text("勾选后，词表会随识别和 AI 请求发送。即使不勾选，使用云端 AI 整理时也会发送替换后的正文。")
                        .foregroundStyle(.secondary)
                }
                Section {
                    ScrollView {
                        Text(verbatim: draft.preview(in: text))
                            .textSelection(.enabled)
                            .frame(maxWidth: .infinity, alignment: .leading)
                    }
                    .frame(height: 72)
                } header: { Text("替换预览") } footer: {
                    Text("固定替换保存在本机，从下次听写起生效。历史记录保持不变。")
                        .foregroundStyle(.secondary)
                }
            }
            .formStyle(.grouped)
            .autocorrectionDisabled()
            .onChange(of: draft.variant) { includeVariant = false }
            HStack {
                if let problem, !wrong.isEmpty, !right.isEmpty {
                    Label(problem, systemImage: "exclamationmark.triangle").foregroundStyle(.orange)
                }
                Spacer()
                Button("取消") { dismiss() }.keyboardShortcut(.cancelAction)
                Button("记住") {
                    draft.save(in: text, to: &store.config)
                    dismiss()
                }
                .keyboardShortcut(.defaultAction).disabled(problem != nil)
            }
            .padding(16)
        }
        .frame(width: 540, height: 550)
    }
}

/// Keep the last selected word when the user clicks into a correction field.
private struct TranscriptSelection: NSViewRepresentable {
    let text: String
    @Binding var selection: String

    func makeCoordinator() -> Coordinator { Coordinator(selection: $selection) }

    func makeNSView(context: Context) -> NSScrollView {
        let scroll = NSTextView.scrollableTextView()
        guard let view = scroll.documentView as? NSTextView else { return scroll }
        scroll.drawsBackground = false
        view.drawsBackground = false
        view.isEditable = false
        view.isSelectable = true
        view.isRichText = false
        view.font = .systemFont(ofSize: NSFont.systemFontSize)
        view.textColor = .labelColor
        view.textContainer?.lineFragmentPadding = 0
        view.setAccessibilityLabel("识别原文")
        view.delegate = context.coordinator
        return scroll
    }

    func updateNSView(_ scroll: NSScrollView, context: Context) {
        guard let view = scroll.documentView as? NSTextView, view.string != text else { return }
        view.string = text
    }

    @MainActor
    final class Coordinator: NSObject, NSTextViewDelegate {
        let selection: Binding<String>

        init(selection: Binding<String>) { self.selection = selection }

        func textViewDidChangeSelection(_ notification: Notification) {
            guard let view = notification.object as? NSTextView else { return }
            let range = view.selectedRange()
            guard range.length > 0, let selected = Range(range, in: view.string) else { return }
            selection.wrappedValue = String(view.string[selected])
        }
    }
}
