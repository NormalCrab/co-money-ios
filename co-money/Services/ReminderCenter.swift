import UserNotifications

/// 記帳入口：首頁的三個按鈕，也是提醒通知上的三個按鈕。
enum EntryKind: String, Identifiable, Sendable, CaseIterable {
    case form, voice, receipt
    var id: String { rawValue }

    var title: String {
        switch self {
        case .form: String(localized: "記一筆")
        case .voice: String(localized: "語音")
        case .receipt: String(localized: "拍收據")
        }
    }

    /// SF Symbols 的圖示（首頁按鈕和通知按鈕共用）。
    var symbol: String {
        switch self {
        case .form: "plus"
        case .voice: "mic"
        case .receipt: "doc.viewfinder"
        }
    }

    /// 通知按鈕的 id。
    var actionId: String { "entry-\(rawValue)" }
}

/// 提醒記帳的本機通知（不需要後端，也不需要 APNs）：每天中午 12 點、下午 3 點、傍晚 6 點、晚上 9 點各一則，問有沒有花費。
/// 不管今天記過沒有都會提醒，app 開著時也照樣跳出（Alex 2026-11-10）。
///
/// 點通知打開「記一筆」；長按（或往下拉）通知會出現「記一筆」「語音」「拍收據」三個按鈕，點了直接打開那個畫面。
///
/// 用重複的通知，排一次就一直有效，app 很久沒打開也照樣提醒。
/// delegate 的方法由系統在背景執行緒呼叫，所以標成 nonisolated，再切回主執行緒（CLAUDE.md 的 Swift 6 執行緒檢查）。
@MainActor
final class ReminderCenter: NSObject, UNUserNotificationCenterDelegate {
    nonisolated static let categoryId = "reminder"
    private nonisolated static let idPrefix = "reminder-"

    /// 每天的提醒：每三個小時問一次這段時間有沒有花費。
    private nonisolated static var daily: [(hour: Int, body: String)] { [
        (12, String(localized: "早上到中午有花費嗎？有的話花 10 秒記一下。")),
        (15, String(localized: "中午到下午有花費嗎？有的話花 10 秒記一下。")),
        (18, String(localized: "下午到傍晚有花費嗎？有的話花 10 秒記一下。")),
        (21, String(localized: "晚上有花費嗎？有的話花 10 秒記一下。")),
    ] }

    private nonisolated static var dailyIds: [String] { daily.map { "\(idPrefix)\($0.hour)" } }
    /// 舊版測試模式留下的排程 id，確保升級後會清乾淨。
    private nonisolated static let legacyTestIds = stride(from: 0, to: 60, by: 10).map { "\(idPrefix)test-\($0)" }

    /// 使用者點了提醒：本身是「記一筆」，或通知上的其中一個按鈕。
    var onEntry: ((EntryKind) -> Void)?

    private var center: UNUserNotificationCenter { .current() }

    override init() {
        super.init()
        let actions = EntryKind.allCases.map { kind in
            UNNotificationAction(identifier: kind.actionId, title: kind.title, options: [.foreground],
                                 icon: UNNotificationActionIcon(systemImageName: kind.symbol))
        }
        center.setNotificationCategories([
            UNNotificationCategory(identifier: Self.categoryId, actions: actions, intentIdentifiers: []),
        ])
        // 要在 app 啟動時就設好，點通知冷啟動 app 時才收得到。
        center.delegate = self
    }

    /// 第一次會跳出系統的詢問；之前拒絕過就直接回傳 false（要到「設定」打開）。
    func requestAuthorization() async -> Bool {
        (try? await center.requestAuthorization(options: [.alert, .sound])) ?? false
    }

    var authorizationStatus: UNAuthorizationStatus {
        get async { await center.notificationSettings().authorizationStatus }
    }

    var isDenied: Bool {
        get async { await authorizationStatus == .denied }
    }

    /// 還沒問過通知權限。
    var isNotDetermined: Bool {
        get async { await authorizationStatus == .notDetermined }
    }

    /// 排好每天四個時間的提醒。同一個 id 會蓋掉舊的。
    /// 時間不帶時區：出國時在當地的同一個時間提醒。
    ///
    /// 排和取消都不等系統回應（沒有 await）：呼叫端判斷完就馬上送出，中間不會被另一次呼叫插隊。
    /// 以前先 await 查目前排了哪些再刪，兩次呼叫交錯時，晚到的刪除會把剛排好的提醒刪掉。
    func schedule() {
        center.removePendingNotificationRequests(withIdentifiers: Self.legacyTestIds)
        for (reminder, id) in zip(Self.daily, Self.dailyIds) {
            add(id: id, body: reminder.body, at: DateComponents(hour: reminder.hour, minute: 0))
        }
    }

    private func add(id: String, body: String, at time: DateComponents) {
        let content = UNMutableNotificationContent()
        content.title = String(localized: "有花費嗎？")
        content.body = body
        content.sound = .default
        content.categoryIdentifier = Self.categoryId
        let trigger = UNCalendarNotificationTrigger(dateMatching: time, repeats: true)
        center.add(UNNotificationRequest(identifier: id, content: content, trigger: trigger), withCompletionHandler: nil)
    }

    func cancelAll() {
        center.removePendingNotificationRequests(withIdentifiers: Self.dailyIds + Self.legacyTestIds)
    }

    /// 下一次提醒的時間；沒有排好提醒時是 nil。「我」頁面顯示，讓人確認提醒真的排好了。
    func nextReminderDate() async -> Date? {
        await center.pendingNotificationRequests()
            .filter { $0.identifier.hasPrefix(Self.idPrefix) }
            .compactMap { ($0.trigger as? UNCalendarNotificationTrigger)?.nextTriggerDate() }
            .min()
    }

    // MARK: UNUserNotificationCenterDelegate

    /// app 開著時也跳出提醒（不管如何都提醒），按鈕一樣可以用。
    nonisolated func userNotificationCenter(_ center: UNUserNotificationCenter,
                                            willPresent notification: UNNotification) async
        -> UNNotificationPresentationOptions {
        [.banner, .list, .sound]
    }

    nonisolated func userNotificationCenter(_ center: UNUserNotificationCenter,
                                            didReceive response: UNNotificationResponse) async {
        guard response.notification.request.content.categoryIdentifier == Self.categoryId else { return }
        // 點通知本身（不是按鈕）打開「記一筆」。
        let kind = EntryKind.allCases.first { $0.actionId == response.actionIdentifier } ?? .form
        await MainActor.run { self.onEntry?(kind) }
    }
}
