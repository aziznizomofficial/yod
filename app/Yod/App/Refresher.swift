import BackgroundTasks
import UIKit

/// Keeps the collection, the widgets and the reminders fresh while the app is closed.
enum Refresher {
    /// From the Info.plist, because a tool that signs the app anew may change its bundle identifier but not this list.
    nonisolated static let id = (Bundle.main.object(forInfoDictionaryKey: "BGTaskSchedulerPermittedIdentifiers") as? [String])?.first ?? "yod.refresh"

    static func schedule() {
        let request = BGAppRefreshTaskRequest(identifier: id)
        request.earliestBeginDate = .now.addingTimeInterval(4 * 3600)
        try? BGTaskScheduler.shared.submit(request)
    }

    static func run() async {
        schedule()
        let model = AppModel.shared
        await model.open()
        if model.settings.autoSync { await model.sync.sync(quiet: true, media: false, duringSession: true) }
        await model.refresh()
        await model.publish()
        await Reminders.schedule(from: model.snapshot, settings: model.settings)
    }

    /// iOS gives a closing app a few seconds. Ask for them, so a sync is not cut in half.
    static func finishInBackground(_ work: @escaping () async -> Void) {
        let app = UIApplication.shared
        var token = UIBackgroundTaskIdentifier.invalid
        let end = {
            if token != .invalid { app.endBackgroundTask(token) }
            token = .invalid
        }
        token = app.beginBackgroundTask {
            Task { await AppModel.shared.sync.cancel() }
            end()
        }
        Task {
            await work()
            end()
        }
    }
}
