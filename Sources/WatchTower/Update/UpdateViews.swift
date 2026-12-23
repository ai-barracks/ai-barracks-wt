import SwiftUI

/// Under the barracks: this version, and a newer one when there is one.
struct UpdateFooter: View {
    @Bindable var updater: AppUpdater

    var body: some View {
        VStack(alignment: .leading, spacing: 5) {
            switch updater.state {
            case let .available(release):
                Button { updater.confirming = release } label: { Label("\(release.version.label) 업데이트", systemImage: "arrow.down.circle") }
                    .buttonStyle(WordButton()).help("새 버전으로 바꾸고 다시 시작합니다. 진행 중인 일감은 계속됩니다.")
            case .installing:
                HStack(spacing: 6) { ProgressView().controlSize(.mini); Text("업데이트를 설치하는 중").foregroundStyle(Tokens.textSecondary) }
            case let .ready(release):
                Button { updater.restartIfSaved() } label: { Label("다시 시작해 \(release.version.label) 쓰기", systemImage: "arrow.clockwise") }
                    .buttonStyle(WordButton()).help("새 버전이 설치됐습니다. 쓰던 글을 저장하거나 보낸 뒤 누르세요.")
            case .idle, .checking: EmptyView()
            }
            Text(updater.label).font(Tokens.Font.meta).foregroundStyle(Tokens.textSecondary)
        }
        .font(.system(size: 12))
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(.horizontal, 20).padding(.vertical, 10)
        .alert(updater.confirming.map { "\($0.version.label) 업데이트를 설치할까요?" } ?? "", isPresented: isShown($updater.confirming), presenting: updater.confirming) { release in
            Button("업데이트하고 다시 시작") { Task { await updater.update(to: release) } }
            Button("바뀐 내용 보기") { NSWorkspace.shared.open(release.page) }
            Button("나중에", role: .cancel) {}
        } message: { _ in
            Text("지금은 \(updater.label)입니다. 내려받은 파일을 검증한 뒤 앱을 바꿉니다. 진행 중인 일감은 계속되고, 이전 버전은 하나 남겨 둡니다.")
        }
        .alert("쓰던 글이 있습니다", isPresented: $updater.isLosing) {
            Button("그래도 다시 시작", role: .destructive) { updater.restart() }
            Button("취소", role: .cancel) {}
        } message: { Text("다시 시작하면 저장하거나 보내지 않은 글이 사라집니다.") }
        .alert("업데이트", isPresented: isShown($updater.notice)) { Button("확인") {} } message: { Text(updater.notice ?? "") }
    }

    private func isShown(_ value: Binding<(some Any)?>) -> Binding<Bool> {
        Binding(get: { value.wrappedValue != nil }, set: { if !$0 { value.wrappedValue = nil } })
    }
}

/// App menu. The answer appears in the window, so that is opened first.
struct UpdateCommands: View {
    @Bindable var updater: AppUpdater
    @Environment(\.openWindow) private var openWindow

    var body: some View {
        Button("업데이트 확인…") {
            openWindow(id: "main")
            Task { await updater.check(userInitiated: true) }
        }
        Toggle("하루에 한 번 자동으로 확인", isOn: $updater.isAutomatic).disabled(updater.current == nil)
    }
}
