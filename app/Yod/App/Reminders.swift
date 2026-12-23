import UserNotifications

/// One friendly notification a day, planned a week ahead, and none on a day that is already done.
enum Reminders {
    static func requestPermission() async -> Bool {
        (try? await UNUserNotificationCenter.current().requestAuthorization(options: [.alert, .sound, .badge])) ?? false
    }

    static func schedule(from snapshot: Snapshot, settings: Settings) async {
        let center = UNUserNotificationCenter.current()
        center.removePendingNotificationRequests(withIdentifiers: (0..<7).map { "daily-\($0)" })
        guard settings.remind else { return }
        let calendar = Calendar.current
        for offset in 0..<7 {
            guard let day = calendar.date(byAdding: .day, value: offset, to: calendar.startOfDay(for: .now)),
                  let time = calendar.date(byAdding: .minute, value: settings.reminderMinutes, to: day), time > .now else { continue }
            if offset == 0, snapshot.answered >= snapshot.goal || snapshot.due == 0 { continue }
            let content = UNMutableNotificationContent()
            content.sound = .default
            content.title = offset == 0 ? "\(snapshot.due) cards are waiting" : "Time to study"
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
