import SwiftUI

/// A list beside what is picked in it.
private struct ListAndPane<ListContent: View, Pane: View>: View {
    @ViewBuilder let list: ListContent
    @ViewBuilder let pane: Pane
    var body: some View {
        HStack(spacing: 0) {
            ScrollView { LazyVStack(alignment: .leading, spacing: 2) { list }.padding(8) }.frame(width: 310)
            Divider()
            pane.frame(maxWidth: .infinity, maxHeight: .infinity)
        }
    }
}

/// Ended tasks first, then the sessions aib recorded in this barrack.
struct HistoryPage: View {
    let model: AppModel
    let barrack: Barrack
    @State private var notes: [SessionNote] = []
    @State private var picked: String?

    var body: some View {
        let ended = model.list(in: barrack).filter { $0.state.phase.isTerminal }
        ListAndPane {
            if !ended.isEmpty { caption("맡긴 일") }
            ForEach(ended) { task in RowButton(isOn: picked == task.id) { picked = task.id } content: { TaskRow(task: task) } }
            if !notes.isEmpty { caption("세션 기록") }
            ForEach(notes) { note in
                RowButton(isOn: picked == note.id) { picked = note.id } content: {
                    VStack(alignment: .leading, spacing: 2) {
                        Text(note.task).lineLimit(2)
                        Text("\(note.client) · \(note.started)").font(.system(size: 12)).foregroundStyle(Tokens.textSecondary).lineLimit(1)
                    }
                }
            }
        } pane: {
            if let task = ended.first(where: { $0.id == picked }) { ScrollView { TaskDetail(model: model, task: task) }.id(task.id) }
            else if let note = notes.first(where: { $0.id == picked }) { DocumentPane(barrack: barrack, file: note.file) }
            else { EmptyNote(text: ended.isEmpty && notes.isEmpty ? "아직 기록이 없습니다." : "왼쪽에서 기록을 고르세요.") }
        }
        .task {
            let folder = barrack.url
            notes = await Task.detached { SessionNote.all(in: folder) }.value
        }
    }

    private func caption(_ text: String) -> some View {
        Text(text).font(Tokens.Font.meta).foregroundStyle(Tokens.textSecondary).padding(.horizontal, 10).padding(.top, 8)
    }
}

struct FilesPage: View {
    let barrack: Barrack
    @State private var open: Set<String> = []
    @State private var rows: [FileNode] = []
    @State private var picked: URL?

    var body: some View {
        ListAndPane {
            ForEach(rows) { node in
                RowButton(isOn: picked == node.url) { press(node) } content: {
                    HStack(spacing: 6) {
                        Image(systemName: node.isDirectory ? (open.contains(node.id) ? "chevron.down" : "chevron.right") : "doc")
                            .font(.system(size: 10)).foregroundStyle(Tokens.textSecondary).frame(width: 12)
                        Text(node.name).lineLimit(1).truncationMode(.middle)
                    }
                    .padding(.leading, CGFloat(node.depth) * 14)
                }
                .accessibilityLabel(node.isDirectory ? "폴더 \(node.name)" : node.name)
            }
        } pane: {
            if let picked { DocumentPane(barrack: barrack, file: picked) } else { EmptyNote(text: "왼쪽에서 파일을 고르세요.") }
        }
        .task(id: open) {
            let root = barrack.url, open = open
            while !Task.isCancelled {
                let read = await Task.detached { FileTree.rows(root, open: open) }.value
                if read != rows { rows = read }
                try? await Task.sleep(for: .seconds(3))
            }
        }
    }

    private func press(_ node: FileNode) {
        guard node.isDirectory else { picked = node.url; return }
        if open.contains(node.id) { open.remove(node.id) } else { open.insert(node.id) }
    }
}

struct WikiPage: View {
    let barrack: Barrack
    @State private var topics: [WikiTopic] = []
    @State private var picked: String?

    var body: some View {
        ListAndPane {
            ForEach(topics) { topic in
                RowButton(isOn: picked == topic.id) { picked = topic.id } content: {
                    VStack(alignment: .leading, spacing: 2) {
                        Text(topic.name).lineLimit(1)
                        if !topic.summary.isEmpty { Text(topic.summary).font(.system(size: 12)).foregroundStyle(Tokens.textSecondary).lineLimit(2) }
                        if !topic.updated.isEmpty { Text(topic.updated).font(Tokens.Font.meta).foregroundStyle(Tokens.textSecondary) }
                    }
                }
            }
        } pane: {
            if let topic = topics.first(where: { $0.id == picked }) { DocumentPane(barrack: barrack, file: topic.file) }
            else { EmptyNote(text: topics.isEmpty ? "아직 위키가 비어 있습니다." : "왼쪽에서 주제를 고르세요.") }
        }
        .task {
            let folder = barrack.url
            topics = await Task.detached { WikiTopic.all(in: folder) }.value
        }
    }
}

/// How tasks start here, and the barrack's own settings files.
struct SettingsPage: View {
    let model: AppModel
    let barrack: Barrack
    @State private var picked: String?
    private static let documents = [("SOUL.md", "목적과 제약"), ("agent.yaml", "확인 명령과 승인 방식"), ("GROWTH.md", "배운 것을 남기는 방식")]

    var body: some View {
        ListAndPane {
            RowButton(isOn: picked == nil) { picked = nil } content: { Text("맡길 때의 기본값") }
            ForEach(Self.documents.filter { FileManager.default.fileExists(atPath: barrack.url.appendingPathComponent($0.0).path) }, id: \.0) { name, meaning in
                RowButton(isOn: picked == name) { picked = name } content: {
                    VStack(alignment: .leading, spacing: 2) { Text(meaning); Text(name).font(.system(size: 12)).foregroundStyle(Tokens.textSecondary) }
                }
            }
        } pane: {
            if let picked { DocumentPane(barrack: barrack, file: barrack.url.appendingPathComponent(picked)) } else { ScrollView { defaults } }
        }
    }

    private var defaults: some View {
        let value = Binding(get: { model.defaults(for: barrack) }, set: { model.setDefaults($0, for: barrack) })
        return Form {
            Section {
                Picker("누가", selection: value.client) { ForEach(Client.allCases, id: \.self) { Text($0.label).tag($0) } }
                Picker("권한", selection: value.permission) { ForEach(Permission.allCases.filter { $0 != .full || !barrack.asksForAll }, id: \.self) { Text($0.label).tag($0) } }
                Toggle("병렬 에이전트", isOn: value.parallel)
            } footer: { Text("New Task를 열 때 미리 골라 둘 값입니다. 마지막에 맡긴 값으로 바뀝니다.") }
            Section {
                Toggle("일한 쪽과 같은 클라이언트가 채점", isOn: value.sameGrader)
            } footer: { Text("끄면 Claude가 한 일은 Codex가, Codex가 한 일은 Claude가 채점합니다. 배럭의 내용을 한쪽에만 보여야 하면 켜세요. 켜도 채점은 일한 대화와 다른 새 실행이 하고, 채점하지 못하면 다른 쪽에 넘기지 않고 멈춥니다.") }
            Section {
                LabeledContent("확인 명령", value: barrack.check.map { CheckCommand.isUnread($0) ? "읽지 못했습니다: \($0)" : $0 } ?? "없음")
                LabeledContent("폴더", value: barrack.path)
            } footer: { Text("확인 명령은 채점할 때 함께 돌립니다. agent.yaml의 check에서 바꿉니다.") }
        }
        .formStyle(.grouped)
    }
}

/// Registers a folder with aib, or makes a new barrack in it — aib does both.
struct AddBarrackSheet: View {
    let model: AppModel
    @State private var folder: URL?
    @State private var purpose = ""
    @State private var isRunning = false
    @State private var problem: String?
    @Environment(\.dismiss) private var dismiss

    private var isBarrack: Bool { folder.map { FileManager.default.fileExists(atPath: $0.appendingPathComponent("agent.yaml").path) } ?? false }

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            Text("배럭 추가").font(.system(size: 16, weight: .semibold))
            HStack {
                Text(folder?.path ?? "폴더를 고르세요").foregroundStyle(folder == nil ? Tokens.textSecondary : Tokens.textPrimary).lineLimit(1).truncationMode(.middle)
                Spacer()
                Button("폴더 고르기", action: choose)
            }
            if folder != nil {
                Text(isBarrack ? "이미 배럭인 폴더입니다. 목록에 등록하고 파일은 바꾸지 않습니다."
                    : "aib가 이 폴더에 규칙, 위키, 세션 기록 같은 배럭 파일을 만듭니다. 있는 파일은 그대로 둡니다.")
                    .font(.system(size: 12)).foregroundStyle(Tokens.textSecondary).fixedSize(horizontal: false, vertical: true)
                if !isBarrack { TextField("이 배럭의 목적 한 줄", text: $purpose).textFieldStyle(.roundedBorder) }
            }
            if let problem { Text(problem).font(.system(size: 12)).foregroundStyle(Tokens.red).fixedSize(horizontal: false, vertical: true) }
            HStack {
                Spacer()
                Button("취소") { dismiss() }.keyboardShortcut(.cancelAction)
                Button(isRunning ? "추가하는 중" : "추가", action: add).buttonStyle(PrimaryButton()).keyboardShortcut(.defaultAction).disabled(folder == nil || isRunning)
            }
        }
        .padding(22).frame(width: 520)
    }

    private func choose() {
        let panel = NSOpenPanel()
        (panel.canChooseDirectories, panel.canChooseFiles, panel.canCreateDirectories) = (true, false, true)
        if panel.runModal() == .OK { folder = panel.url; problem = nil }
    }

    private func add() {
        guard let folder else { return }
        let path = ShellQuote.quote(folder.path), words = purpose.trimmingCharacters(in: .whitespacesAndNewlines)
        let command = isBarrack ? "aib barracks add \(path)" : "aib init \(path)" + (words.isEmpty ? "" : " --purpose \(ShellQuote.quote(words))")
        isRunning = true
        Task {
            let result = await ProcessOutput.runWithStatus(URL(fileURLWithPath: "/bin/zsh"), UserShell.loginArguments(command), in: NSHomeDirectory())
            isRunning = false
            model.refresh()
            let real = realPath(folder.path)
            guard result.status == 0, let added = model.barracks.first(where: { realPath($0.path) == real }) else {
                problem = result.status == 127 ? "aib를 찾지 못했습니다. brew install ai-barracks/ai-barracks/aib로 설치해 주세요." : "추가하지 못했습니다. \(AibJSON.lastLine(result.output))"
                return
            }
            model.go(to: .barrack(added.path))
            dismiss()
        }
    }
}
