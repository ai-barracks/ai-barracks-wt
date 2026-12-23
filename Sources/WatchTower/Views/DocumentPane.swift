import AppKit
import PDFKit
import SwiftUI

/// One file of a barrack, read and — when it is the user's to change —
/// edited as plain text.
struct DocumentPane: View {
    let barrack: Barrack
    let file: URL
    @State private var content: FileContent?
    @State private var draft: String?
    @State private var original = ""
    @State private var isPlain = false
    @State private var hasConflict = false
    @State private var problem: String?

    var body: some View {
        VStack(spacing: 0) {
            header
            Divider()
            if draft != nil { editor } else { reader }
        }
        .task(id: file) {
            draft = nil
            problem = nil
            while !Task.isCancelled {
                reload()
                try? await Task.sleep(for: .seconds(2))
            }
        }
        .alert("파일이 바뀌었습니다", isPresented: $hasConflict) {
            Button("바뀐 내용 불러오기 (내 편집 버림)", role: .destructive) { draft = nil; reload() }
            Button("계속 편집", role: .cancel) {}
        } message: { Text("편집하는 동안 에이전트나 다른 앱이 이 파일을 고쳤습니다. 내 편집을 복사해 둔 뒤 불러오세요.") }
    }

    private var header: some View {
        HStack(spacing: Tokens.Spacing.s) {
            Text(file.lastPathComponent).font(Tokens.Font.bodyMedium).lineLimit(1).truncationMode(.middle)
            Spacer()
            if let problem { Text(problem).font(.system(size: 12)).foregroundStyle(Tokens.red) }
            if draft != nil {
                Button("취소") { draft = nil; problem = nil }
                Button("저장", action: save).keyboardShortcut("s").disabled(draft == original)
            } else {
                if content?.text != nil, BarrackDocument.isEditable(file, in: barrack.url) { Button("편집") { original = content?.text ?? ""; draft = original } }
                Button("Finder에서 보기") { NSWorkspace.shared.activateFileViewerSelecting([file]) }
            }
        }
        .padding(.horizontal, 16).padding(.vertical, 9)
    }

    private var editor: some View {
        TextEditor(text: Binding(get: { draft ?? "" }, set: { draft = $0 })).font(.system(size: 13, design: .monospaced)).scrollContentBackground(.hidden).padding(10)
    }

    @ViewBuilder
    private var reader: some View {
        switch content {
        case let .markdown(text)? where !isPlain: MarkdownWebView(source: BarrackDocument.display(text)) { isPlain = true }
        case let .markdown(text)?, let .text(text)?:
            ScrollView { Text(text).font(.system(size: 12, design: .monospaced)).textSelection(.enabled).frame(maxWidth: .infinity, alignment: .leading).padding(16) }
        case let .image(time)?: ImageReader(file: file).id(time)
        case let .pdf(time)?: PDFReader(file: file).id(time)
        case let .unavailable(reason)?: EmptyNote(text: reason)
        case nil: Color.clear
        }
    }

    private func reload() {
        guard draft == nil else { return }
        let read = FileContent.of(file)
        if read != content { content = read }
    }

    private func save() {
        guard let draft else { return }
        switch BarrackDocument.save(draft, original: original, to: file) {
        case .saved: self.draft = nil; problem = nil; reload()
        case .conflict: hasConflict = true
        case .failed: problem = "저장하지 못했습니다."
        }
    }
}

private struct ImageReader: View {
    let file: URL
    var body: some View {
        if let image = NSImage(contentsOf: file) { ScrollView { Image(nsImage: image).resizable().scaledToFit().frame(maxWidth: image.size.width).padding(16) } }
        else { EmptyNote(text: "이미지를 열 수 없습니다.") }
    }
}

private struct PDFReader: NSViewRepresentable {
    let file: URL
    func makeNSView(context _: Context) -> PDFView { let view = PDFView(); view.autoScales = true; return view }
    func updateNSView(_ view: PDFView, context _: Context) { if view.document?.documentURL != file { view.document = PDFDocument(url: file) } }
}
