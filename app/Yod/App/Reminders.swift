import UserNotifications

/// One friendly notification a day, planned a week ahead, and none on a day that is already done. And a word in time when
/// this copy of the app is about to expire.
enum Reminders {
    static func requestPermission() async -> Bool {
        (try? await UNUserNotificationCenter.current().requestAuthorization(options: [.alert, .sound, .badge])) ?? false
    }

    static func schedule(from snapshot: Snapshot, settings: Settings) async {
        let center = UNUserNotificationCenter.current()
        center.removePendingNotificationRequests(withIdentifiers: (0..<7).map { "daily-\($0)" })
        if let end = Signature.expires, end.timeIntervalSinceNow > 86_400 {
            let content = UNMutableNotificationContent()
            content.title = "Yod needs a fresh copy by tomorrow"
            content.body = "Connect this iPhone to your Mac and run deploy/install.sh again. Your cards stay."
            let trigger = UNTimeIntervalNotificationTrigger(timeInterval: end.timeIntervalSinceNow - 86_400, repeats: false)
            // Nobody has to be asked for the quiet kind, which only goes to the list of notifications.
            if await center.notificationSettings().authorizationStatus == .notDetermined {
                _ = try? await center.requestAuthorization(options: [.provisional, .alert, .sound, .badge])
            }
            try? await center.add(UNNotificationRequest(identifier: "renew", content: content, trigger: trigger))
        }
        guard settings.remind else { return }
        let calendar = Calendar.current
        for offset in 0..<7 {
            guard let day = calendar.date(byAdding: .day, value: offset, to: calendar.startOfDay(for: .now)),
                  let time = calendar.date(byAdding: .minute, value: settings.reminderMinutes, to: day), time > .now else { continue }
            if offset == 0, snapshot.answered >= snapshot.goal || snapshot.due == 0 { continue }
            let content = UNMutableNotificationContent()
            content.sound = .default
            content.title = offset == 0 ? "\(snapshot.due.named("card")) \(snapshot.due == 1 ? "is" : "are") waiting" : "Time to study"
            content.body = switch snapshot.streak {
            case 2...: "Keep your \(snapshot.streak + (offset == 0 || snapshot.answered > 0 ? 0 : -1))-day streak going."
            default: "A few minutes now saves relearning later."
            }
            content.userInfo = ["open": "study"]
            let parts = calendar.dateComponents([.year, .month, .day, .hour, .minute], from: time)
            let trigger = UNCalendarNotificationTrigger(dateMatching: parts, repeats: false)
            try? await center.add(UNNotificationRequest(identifier: "daily-\(offset)", content: content, trigger: trigger))
        }
    }
}
