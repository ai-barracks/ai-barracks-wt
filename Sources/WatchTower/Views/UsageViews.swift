import SwiftUI

extension View {
    /// Keeps the task's usage current while this is on the screen.
    func readsUsage(of task: TaskRecord, _ model: AppModel) -> some View {
        self.task(id: model.usageStamp(task)) { await model.readUsage(task) }
    }
}
