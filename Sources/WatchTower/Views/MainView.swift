import SwiftUI

struct MainView: View {
    @Bindable var model: AppModel

    var body: some View {
        HStack(spacing: 0) {
            Sidebar(model: model).frame(width: 214)
            Divider()
            content.frame(maxWidth: .infinity, maxHeight: .infinity)
        }
        .background(Tokens.work)
        .font(Tokens.Font.body)
        .sheet(item: $model.newTask) { NewTaskSheet(model: model, barrack: $0) }
        .sheet(isPresented: $model.isAdding) { AddBarrackSheet(model: model) }
        .alert("WatchTower", isPresented: Binding(get: { model.problem != nil }, set: { if !$0 { model.problem = nil } })) {
            Button("확인") {}
        } message: { Text(model.problem ?? "") }
    }

    @ViewBuilder
    private var content: some View {
        switch model.place {
        case .decisions: DecisionsView(model: model)
        case let .barrack(path):
            if let barrack = model.barracks.first(where: { $0.path == path }) { BarrackView(model: model, barrack: barrack).id(path) }
            else { EmptyNote(text: "이 배럭은 목록에 없습니다.") }
        }
    }
}

struct Sidebar: View {
    let model: AppModel

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 2) {
                RowButton(isOn: model.place == .decisions) { model.go(to: .decisions) } content: {
                    HStack { Text("내 결정"); Spacer(); if model.count > 0 { CountBadge(count: model.count) } }
                }
                Text("배럭").font(Tokens.Font.meta).foregroundStyle(Tokens.textSecondary).padding(.horizontal, 10).padding(.top, 12).padding(.bottom, 2)
                ForEach(model.barracks) { row($0) }
                if model.registryMissing { Text("등록된 배럭이 없습니다.").font(.system(size: 12)).foregroundStyle(Tokens.textSecondary).padding(10) }
                RowButton(isOn: false) { model.isAdding = true } content: { Text("+ 배럭 추가").foregroundStyle(Tokens.textSecondary) }
            }
            .padding(10)
        }
        .safeAreaInset(edge: .bottom, spacing: 0) { UpdateFooter(updater: model.updater).background(Tokens.panel) }
        .background(Tokens.panel)
    }

    private func row(_ barrack: Barrack) -> some View {
        let waiting = model.waiting(in: barrack), running = model.isRunning(in: barrack)
        return RowButton(isOn: model.place == .barrack(barrack.path)) { model.go(to: .barrack(barrack.path)) } content: {
            HStack(spacing: 8) {
                Dot(color: waiting > 0 ? Tokens.orange : running ? Tokens.teal : Tokens.idle.opacity(0.6))
                Text(barrack.name).lineLimit(1).truncationMode(.middle)
                Spacer(minLength: 4)
                if waiting > 0 { CountBadge(count: waiting) } else if running { Text("진행 중").font(Tokens.Font.meta).foregroundStyle(Tokens.textSecondary) }
            }
        }
        .help(barrack.path)
    }
}

/// Every barrack's open decisions, answered in place.
struct DecisionsView: View {
    let model: AppModel

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            Text("내 결정").font(.system(size: 15, weight: .semibold)).padding(.horizontal, 20).padding(.vertical, 14)
            Divider()
            if model.waiting.isEmpty {
                EmptyNote(text: "지금 정할 것이 없습니다." + (model.tasks.contains { [.running, .grading, .queued].contains($0.state.phase) } ? " 맡긴 일은 계속 진행되고 있습니다." : ""))
            } else {
                ScrollView { VStack(alignment: .leading, spacing: 14) { ForEach(model.waiting) { card($0) } }.padding(20) }
            }
        }
    }

    private func card(_ task: TaskRecord) -> some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack(spacing: 10) {
                Text(task.spec.barrackName).fontWeight(.semibold)
                Button(task.spec.title) { model.show(task.id) }.buttonStyle(WordButton()).lineLimit(1)
                Spacer()
            }
            ForEach(model.unsent(task)) { decision in DecisionCard(decision: decision, note: model.note(on: decision, of: task)) { text, always in model.answer(task, decision, text, always: always) } }
            if task.state.phase == .paused {
                Text(task.state.now).foregroundStyle(Tokens.textSecondary).fixedSize(horizontal: false, vertical: true)
                HStack { if task.state.isUnreadable != true { Button("이어 하기") { model.resume(task) } }; Button("중지") { model.stop(task) } }
            }
        }
        .padding(14)
        .overlay(RoundedRectangle(cornerRadius: Tokens.Radius.card).strokeBorder(Tokens.line))
        .readsUsage(of: task, model)
    }
}

struct BarrackView: View {
    @Bindable var model: AppModel
    let barrack: Barrack

    var body: some View {
        VStack(spacing: 0) {
            HStack {
                Text(barrack.name).font(.system(size: 15, weight: .semibold)).lineLimit(1)
                Spacer()
                Button("New Task") { model.newTask = barrack }.buttonStyle(PrimaryButton()).disabled(!barrack.exists).help("⌘N")
            }
            .padding(.horizontal, 20).padding(.top, 12)
            HStack(spacing: 4) { ForEach(BarrackTab.allCases) { tab($0) }; Spacer() }.padding(.horizontal, 14).padding(.top, 4)
            Divider()
            page.frame(maxWidth: .infinity, maxHeight: .infinity)
        }
    }

    private func tab(_ tab: BarrackTab) -> some View {
        let isOn = model.tab == tab
        return Button { model.tab = tab } label: {
            Text(tab.rawValue).fontWeight(isOn ? .semibold : .regular).foregroundStyle(isOn ? Tokens.textPrimary : Tokens.textSecondary)
                .padding(.horizontal, 8).padding(.vertical, 8)
                .overlay(alignment: .bottom) { if isOn { Rectangle().fill(Tokens.teal).frame(height: 2) } }
                .contentShape(Rectangle())
        }
        .buttonStyle(.plain).accessibilityAddTraits(isOn ? .isSelected : [])
    }

    @ViewBuilder
    private var page: some View {
        if !barrack.exists { EmptyNote(text: "이 배럭의 폴더를 찾을 수 없습니다.\n\(barrack.path)") } else {
            switch model.tab {
            case .task: TaskPage(model: model, barrack: barrack)
            case .history: HistoryPage(model: model, barrack: barrack)
            case .files: FilesPage(barrack: barrack)
            case .rules: DocumentPane(barrack: barrack, file: barrack.url.appendingPathComponent("RULES.md"))
            case .wiki: WikiPage(barrack: barrack)
            case .settings: SettingsPage(model: model, barrack: barrack)
            }
        }
    }
}

struct TaskPage: View {
    let model: AppModel
    let barrack: Barrack

    var body: some View {
        let list = model.list(in: barrack)
        if list.isEmpty {
            EmptyNote(text: "아직 맡긴 일이 없습니다.\nNew Task를 눌러 목표와 채점 기준을 적어 맡겨 보세요.")
        } else {
            HStack(spacing: 0) {
                ScrollView { VStack(spacing: 2) { ForEach(list) { row($0) } }.padding(8) }.frame(width: 310)
                Divider()
                if let task = list.first(where: { $0.id == model.selected }) ?? list.first {
                    TimelineView(.periodic(from: .now, by: 30)) { time in ScrollView { TaskDetail(model: model, task: task, now: time.date) } }.id(task.id)
                }
            }
        }
    }

    private func row(_ task: TaskRecord) -> some View {
        RowButton(isOn: task.id == model.selected) { model.selected = task.id } content: { TaskRow(task: task) }
    }
}

struct TaskRow: View {
    let task: TaskRecord
    var body: some View {
        HStack(alignment: .firstTextBaseline, spacing: 8) {
            Dot(color: task.state.phase.color)
            VStack(alignment: .leading, spacing: 2) {
                Text(task.spec.title).fontWeight(.medium).lineLimit(2)
                Text("\(task.state.label) · \(task.spec.client.label) · \(task.state.time(.now))").font(.system(size: 12)).foregroundStyle(Tokens.textSecondary).lineLimit(1)
            }
        }
        .accessibilityElement(children: .combine)
    }
}
