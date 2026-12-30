import Foundation
import MMCore
import SwiftUI
import UserNotifications

/// 整個 app 的狀態。畫面只讀這裡的資料、呼叫這裡的方法。
///
/// 資料的來源：先顯示快取（離線也看得到），連得上就更新（ios-design §4）。
@MainActor
@Observable
final class AppModel {
    private static let baseURL = URL(string: "https://codai8.com/")!
    /// 沿用既有的 Keychain / 資料夾 / UserDefaults 命名，更新後不影響已登入的使用者。
    private static let storageNamespace = "production"

    enum Phase: Equatable {
        case starting
        case loggedOut
        case ready
    }

    // MARK: 狀態

    private(set) var phase: Phase = .starting
    private(set) var userId: Int?
    private(set) var username = ""

    private(set) var ledgers: [Ledger] = []
    private(set) var selectedLedgerId: UUID?
    /// 使用者選的月份；nil 是「本月」。首頁、交易、預算三個分頁共用，切換分頁不會變。
    private var selectedMonth: YearMonth?

    /// 本月：依帳本的時區，不是手機的（§4.5）。每次讀都重算，跨月時自動換。
    var currentMonth: YearMonth { YearMonth(Date(), in: timeZone) }
    /// 三個分頁共用的月份。
    var month: YearMonth { selectedMonth ?? currentMonth }
    var isCurrentMonth: Bool { month == currentMonth }

    /// 可以選的月份：最近 12 個月，新的在前。
    var monthOptions: [YearMonth] {
        (0..<12).map { offset in (0..<offset).reduce(currentMonth) { month, _ in month.previous } }
    }

    private(set) var summary: [CategorySummaryItem] = []
    private(set) var previousSummary: [CategorySummaryItem] = []
    private(set) var tags: [Tag] = []
    /// 目前帳本的匯率。存進快取，出國沒有網路時記外幣也看得到（N5）。
    private(set) var exchangeRates: [ExchangeRate] = []
    /// 目前帳本的固定收支（重複交易規則，N8），首頁卡片用。存進快取；nil 是還沒讀過（不顯示卡片）。
    private(set) var recurringRules: [RecurringRule]?
    /// 條款與第三方 AI 解析同意狀態（存在快取，離線時也知道是否已同意）。
    private(set) var consent: AccountConsent?
    /// 選定月份的交易。
    private(set) var transactions: [MMCore.Transaction] = []
    private(set) var parseJobs: [ParseJob] = []
    private(set) var outboxItems: [OutboxItem] = []

    /// 最後一次成功從後端拿到資料的時間（離線時顯示「資料更新於 10:42」）。
    private(set) var updatedAt: Date?
    private(set) var isLoading = false
    /// 最後一次讀資料失敗的原因（顯示在畫面上方，不擋住操作）。
    private(set) var loadError: String?
    /// refresh token 失效了，但還有待上傳的資料：提示重新登入（§3.3）。
    private(set) var needsRelogin = false

    let connectivity = Connectivity()
    let reminders = ReminderCenter()
    let diagnostics = RequestDiagnostics()

    /// 提醒記帳打開了沒（存在這台手機上，預設打開，不想要的人自己到「我」關掉；Alex 2026-11-10）。
    /// 改用 `setRemindersEnabled`。
    private(set) var remindersEnabled = UserDefaults.standard.object(forKey: AppModel.remindersKey) as? Bool ?? true
    /// 目前系統的通知權限狀態（用來決定是否顯示首頁引導卡或記完第一筆後的軟詢問）。
    private(set) var notificationStatus: UNAuthorizationStatus = .notDetermined
    /// 使用者已關閉首頁／第一筆的通知引導（不再重複打擾）。
    private(set) var reminderPromptDismissed = UserDefaults.standard.bool(forKey: AppModel.reminderPromptDismissedKey)
    /// 剛記完一筆帳且尚未問過通知權限：關掉記帳 sheet 後在首頁跳出軟詢問視窗。
    var pendingReminderPrompt = false
    /// 使用者點了提醒通知（本身或上面的按鈕）：首頁看到就打開對應的記帳畫面，然後清掉。
    var pendingEntry: EntryKind?

    // MARK: 依賴

    @ObservationIgnored private(set) var api: APIClient
    @ObservationIgnored private var outbox: Outbox
    @ObservationIgnored private var cache: JSONCache
    @ObservationIgnored let attachments: URL

    init() {
        let support = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
        attachments = support.appendingPathComponent("attachments", isDirectory: true)
        try? FileManager.default.createDirectory(at: attachments, withIntermediateDirectories: true)
        let appVersion = Bundle.main.infoDictionary?["CFBundleShortVersionString"] as? String
        let transport = URLSessionTransport()
        let session = AuthSession(baseURL: Self.baseURL, transport: transport,
                                  store: KeychainTokenStore(service: "mm.\(Self.storageNamespace)"),
                                  appVersion: appVersion, diagnostics: diagnostics)
        let api = APIClient(baseURL: Self.baseURL, transport: transport, session: session,
                            appVersion: appVersion, diagnostics: diagnostics)
        let folder = support.appendingPathComponent(Self.storageNamespace, isDirectory: true)
        self.api = api
        outbox = Outbox(store: FileOutboxStore(url: folder.appendingPathComponent("outbox.json")),
                        sender: APIOutboxSender(client: api, attachments: attachments),
                        attachments: attachments)
        cache = JSONCache(directory: folder.appendingPathComponent("cache", isDirectory: true))
        selectedLedgerId = UserDefaults.standard.string(forKey: "selectedLedger").flatMap(UUID.init(uuidString:))
        reminders.onEntry = { [weak self] kind in self?.pendingEntry = kind }
    }

    // MARK: 衍生資料

    var selectedLedger: Ledger? {
        ledgers.first { $0.id == selectedLedgerId } ?? ledgers.first
    }

    /// 帳本切換與標題顯示：直接由前端依類型顯示「個人／家庭」；若有多個家庭帳本才附上帳本名區分。
    func ledgerTitle(_ ledger: Ledger) -> String {
        if ledger.kind == .family, ledgers.filter({ $0.kind == .family }).count > 1 {
            return "\(ledger.displayName) · \(ledger.name)"
        }
        return ledger.displayName
    }

    var timeZone: TimeZone { selectedLedger?.timeZone ?? .current }

    var today: LocalDate { LocalDate(Date(), in: timeZone) }

    /// 本月花費：各分類淨額的加總（只算已經上傳的，§4.5）。
    var monthSpent: Money { summary.reduce(.zero) { $0 + $1.netAmount } }

    /// 和上個月比的變化（-0.08 是少 8%）。上個月沒有花費時是 nil。
    var monthChange: Double? {
        let previous = previousSummary.reduce(Money.zero) { $0 + $1.netAmount }
        guard previous.value > 0 else { return nil }
        return NSDecimalNumber(decimal: (monthSpent.value - previous.value) / previous.value).doubleValue
    }

    var budgets: [Tag] { tags.filter { $0.budgetAmount != nil } }

    /// 期間和選定月份有重疊的 tag（沒有期間的「一次性」tag 每個月都算）。
    var monthTags: [Tag] { tags.filter { overlapsMonth($0) } }

    /// 首頁的預算卡：選定月份內、有預算金額的 tag。
    var monthBudgets: [Tag] { monthTags.filter { $0.budgetAmount != nil } }

    /// 這個預算在期限內還有多少「預約花費」（由後端 Tag API 計算回傳）。
    func scheduledAmount(for tag: Tag) -> Money {
        tag.scheduled
    }

    func overlapsMonth(_ tag: Tag) -> Bool {
        let first = LocalDate(year: month.year, month: month.month, day: 1)
        let next = month.next
        let nextFirst = LocalDate(year: next.year, month: next.month, day: 1)
        if let start = tag.periodStart, start >= nextFirst { return false }
        if let end = tag.periodEnd, end < first { return false }
        return true
    }

    /// 這個帳本、選定月份還沒上傳的交易（列表上標「等待上傳」）。
    var pendingTransactions: [TransactionInput] {
        outboxItems.compactMap {
            guard case .createTransaction(let input) = $0.operation, input.ledgerId == selectedLedger?.id,
                  month.contains(input.transactionDate, in: timeZone) else { return nil }
            return input
        }
    }

    /// 解析好、等使用者確認的。
    var readyJobs: [ParseJob] { parseJobs.filter { $0.status == .done && !resolvedJobIds.contains($0.id) } }
    var failedJobs: [ParseJob] { parseJobs.filter { $0.status == .failed && !resolvedJobIds.contains($0.id) } }

    /// 已經按了「加入」或「捨棄」、但還在待上傳佇列的解析工作。
    /// 後端還沒收到時工作仍是 DONE，不排除的話重新整理後會又出現在待確認。
    private var resolvedJobIds: Set<UUID> {
        Set(outboxItems.compactMap { item in
            switch item.operation {
            case .confirmParseJob(let id, _), .discardParseJob(let id): id
            default: nil
            }
        })
    }
    var attentionItems: [OutboxItem] { outboxItems.filter(\.needsAttention) }
    var waitingItems: [OutboxItem] { outboxItems.filter { !$0.needsAttention } }

    /// 首頁「待處理」的數字。
    var inboxCount: Int { readyJobs.count + failedJobs.count + attentionItems.count }

    var isOffline: Bool { !connectivity.isOnline }

    // MARK: 啟動與登入

    func start() async {
        connectivity.onReconnect = { [weak self] in
            Task { await self?.syncNow() }
        }
        connectivity.start()
        await loadSession()
    }

    private func loadSession() async {
        userId = await api.session.userId
        guard let userId else {
            await prepareLoggedOut()
            return
        }
        UserDefaults.standard.set(userId, forKey: lastUserKey)
        username = UserDefaults.standard.string(forKey: usernameKey) ?? ""
        loadFromCache()
        phase = .ready
        await syncNow()
    }

    /// 沒有 token 時的畫面。如果上次登入的人還有待上傳的資料，代表是登入過期（不是主動登出），
    /// 要顯示「重新登入」並預先填好帳號（§3.3）。token 在 refresh 被拒絕時就清掉了，
    /// 所以只能靠記下來的使用者 id 去找待上傳的資料。
    private func prepareLoggedOut() async {
        outboxItems = []
        needsRelogin = false
        if let last = UserDefaults.standard.object(forKey: lastUserKey) as? Int {
            let items = await outbox.items(for: last)
            if !items.isEmpty {
                outboxItems = items
                username = UserDefaults.standard.string(forKey: usernameKey) ?? ""
                needsRelogin = true
            }
        }
        phase = .loggedOut
    }

    private var usernameKey: String { "username.\(Self.storageNamespace)" }
    private var lastUserKey: String { "lastUser.\(Self.storageNamespace)" }

    func login(username: String, password: String) async throws {
        try await api.session.login(username: username, password: password)
        let newUser = await api.session.userId
        if newUser != userId {
            // 換了一個人：不能看到上一個人的快取。
            cache.clear()
            clearData()
        }
        userId = newUser
        self.username = username
        UserDefaults.standard.set(username, forKey: usernameKey)
        UserDefaults.standard.set(newUser, forKey: lastUserKey)
        needsRelogin = false
        phase = .ready
        await syncNow()
    }

    /// 有待上傳的資料時，畫面要先警告（§3.3）。
    var hasUnsentData: Bool { !outboxItems.isEmpty }

    func logout() async {
        reminders.cancelAll()  // 登出後提醒記帳也沒辦法記
        await api.session.logout()
        cache.clear()
        clearData()
        userId = nil
        needsRelogin = false
        // 主動登出不是「登入過期」，下次開啟不要顯示重新登入的提示。
        UserDefaults.standard.removeObject(forKey: lastUserKey)
        phase = .loggedOut
    }

    /// 清掉畫面上所有從後端讀來的資料（換帳號、登出時）。
    private func clearData() {
        ledgers = []
        transactions = []
        selectedMonth = nil
        summary = []
        previousSummary = []
        tags = []
        exchangeRates = []
        recurringRules = nil
        consent = nil
        parseJobs = []
        outboxItems = []
        updatedAt = nil
        loadError = nil
    }

    // MARK: 同步

    @ObservationIgnored private var syncTask: Task<Void, Never>?

    /// 換 token、送出待上傳、再重新讀資料。app 啟動、回到前景、網路恢復時呼叫。
    /// 已經有一個在跑的話就等它，不會同時跑兩個。
    func syncNow() async {
        // 還沒讀完登入資料時不做事：冷啟動時「回到前景」可能比讀登入資料早，
        // 那時候同步沒有東西可送，還會因為「沒登入」把提醒取消掉。讀完後 loadSession 會自己同步一次。
        guard phase == .ready else { return }
        if let syncTask {
            await syncTask.value
            return
        }
        let task = Task { await performSync() }
        syncTask = task
        await task.value
        syncTask = nil
        // 啟動、登入都會經過這裡：照設定和通知權限排好（或取消）每天的提醒。
        await refreshReminders()
    }

    private func performSync() async {
        guard let userId else { return }
        // 先載入待上傳的項目：token 失效時要靠它決定是登出還是提示重新登入。
        outboxItems = await outbox.items(for: userId)
        // 啟動、回前景時先換一次 token（§3.3）。沒網路不算失敗，token 留著下次再換。
        do {
            _ = try await api.session.refresh(rejected: nil)
        } catch {
            handle(error)
            if phase != .ready || needsRelogin { return }
        }
        await outbox.retryNow()
        await drainOutbox()
        await refreshAll()
    }

    func refreshAll() async {
        guard phase == .ready else { return }
        isLoading = true
        defer { isLoading = false }
        do {
            ledgers = try await api.ledgers()
            cache.save(ledgers, key: "ledgers")
            if selectedLedgerId == nil || !ledgers.contains(where: { $0.id == selectedLedgerId }) {
                // 預設選家庭帳本：記帳通常是記家裡的。
                setSelectedLedger(ledgers.first { $0.kind == .family }?.id ?? ledgers.first?.id)
            }
            parseJobs = try await api.parseJobs(status: [.done, .failed])
            await refreshConsent()
            await refreshLedgerData()
        } catch {
            handle(error)
        }
    }

    /// 讀目前帳本、選定月份的資料。
    func refreshLedgerData() async {
        guard phase == .ready, let ledger = selectedLedger else { return }
        let requested = month
        let key = "\(ledger.id.apiString)-\(requested)"
        do {
            async let summary = api.categorySummary(ledger: ledger.id, month: requested)
            async let previous = api.categorySummary(ledger: ledger.id, month: requested.previous)
            async let tags = api.tags(ledger: ledger.id, month: requested)
            async let transactions = api.transactions(ledger: ledger.id, month: requested)
            let snapshot = LedgerSnapshot(summary: try await summary, previousSummary: try await previous,
                                          tags: try await tags, transactions: try await transactions)
            cache.save(snapshot, key: key)
            guard month == requested, selectedLedgerId == ledger.id else { return }  // 等的時候使用者又換了
            apply(snapshot)
            updatedAt = Date()
            loadError = nil
        } catch {
            handle(error)
            if month == requested, let cached = cache.load(LedgerSnapshot.self, key: key) {
                apply(cached.value)
                updatedAt = cached.updatedAt
            }
        }
        await refreshExchangeRates(ledger)
        await refreshRecurringRules()
    }

    /// 重新讀目前帳本的固定收支（改了規則之後也呼叫）。讀不到（離線）就留著快取裡的。
    func refreshRecurringRules() async {
        guard phase == .ready, let ledger = selectedLedger,
              let rules = try? await api.recurringRules(ledger: ledger.id) else { return }
        cache.save(rules, key: recurringKey(ledger.id))
        if selectedLedgerId == ledger.id { recurringRules = rules }
    }

    private func recurringKey(_ ledgerId: UUID) -> String { "\(ledgerId.apiString)-recurring" }

    /// 匯率跟月份無關，一個帳本一份快取。讀不到（離線）就留著快取裡的。
    private func refreshExchangeRates(_ ledger: Ledger) async {
        guard let rates = try? await api.exchangeRates(ledger: ledger.id) else { return }
        cache.save(rates, key: ratesKey(ledger.id))
        if selectedLedgerId == ledger.id { exchangeRates = rates }
    }

    private func ratesKey(_ ledgerId: UUID) -> String { "\(ledgerId.apiString)-rates" }

    /// 目前帳本的匯率：1 單位 `currency` = 多少帳本幣別；沒有設定回傳 nil。
    func exchangeRate(for currency: String) -> Money? {
        exchangeRates.first { $0.currency == currency }?.rate
    }

    /// 儲存帳本的匯率（整批取代，需要連線）。目前帳本的話也更新畫面用的匯率和快取。
    func saveExchangeRates(_ rates: [(currency: String, rate: Money)], ledger: UUID) async throws -> [ExchangeRate] {
        let result = try await api.setExchangeRates(ledger: ledger, rates)
        cache.save(result, key: ratesKey(ledger))
        if selectedLedgerId == ledger { exchangeRates = result }
        return result
    }

    func selectLedger(_ id: UUID) async {
        guard id != selectedLedgerId else { return }
        setSelectedLedger(id)
        clearLedgerData()
        exchangeRates = []
        recurringRules = nil
        loadFromCache()
        await refreshLedgerData()
    }

    private func setSelectedLedger(_ id: UUID?) {
        selectedLedgerId = id
        UserDefaults.standard.set(id?.uuidString, forKey: "selectedLedger")
    }

    /// 換月份：首頁、交易、預算三個分頁一起換。
    func changeMonth(to month: YearMonth) async {
        guard month != self.month else { return }
        selectedMonth = month == currentMonth ? nil : month
        // 先清掉上一個月的數字，再顯示快取；不然載入期間會看到別的月份的資料。
        clearLedgerData()
        loadFromCache()
        await refreshLedgerData()
    }

    private func clearLedgerData() {
        transactions = []
        summary = []
        previousSummary = []
        tags = []
    }

    private func apply(_ snapshot: LedgerSnapshot) {
        summary = snapshot.summary
        previousSummary = snapshot.previousSummary
        tags = snapshot.tags
        transactions = snapshot.transactions.sorted { $0.transactionDate > $1.transactionDate }
    }

    private func loadFromCache() {
        if let cached = cache.load([Ledger].self, key: "ledgers") {
            ledgers = cached.value
            updatedAt = cached.updatedAt
        }
        if let ledger = selectedLedger,
           let cached = cache.load(LedgerSnapshot.self, key: "\(ledger.id.apiString)-\(month)") {
            apply(cached.value)
            updatedAt = cached.updatedAt
        }
        if let ledger = selectedLedger, let cached = cache.load([ExchangeRate].self, key: ratesKey(ledger.id)) {
            exchangeRates = cached.value
        }
        if let ledger = selectedLedger, let cached = cache.load([RecurringRule].self, key: recurringKey(ledger.id)) {
            recurringRules = cached.value
        }
        if let cached = cache.load(AccountConsent.self, key: "consent") {
            consent = cached.value
        }
    }

    private func handle(_ error: Error) {
        if error is CancellationError { return }  // 下拉重新整理被取消，不是錯誤
        guard let error = error as? APIError else {
            loadError = error.localizedDescription
            return
        }
        switch error {
        case .unauthorized:
            if hasUnsentData {
                needsRelogin = true
            } else {
                phase = .loggedOut
            }
        case .offline:
            loadError = nil  // 離線有橫幅了
        case .server:
            // 讀取失敗不會讓資料不見：已上傳的在伺服器上，還沒上傳的留在手機的待上傳佇列。
            loadError = String(localized: "伺服器暫時有問題・顯示的是上次更新的資料")
        default:
            loadError = error.message
        }
    }

    private func drainOutbox() async {
        guard let userId else { return }
        let report = await outbox.drain(userId: userId)
        if report.stoppedForLogin { needsRelogin = true }
        outboxItems = await outbox.items(for: userId)
        if !report.sent.isEmpty { await refreshLedgerData() }
        await scheduleRetry()
    }

    @ObservationIgnored private var retryTask: Task<Void, Never>?

    /// 排下一次重試（5 秒、30 秒、2 分、10 分，之後每 30 分，§4.3）。
    /// 沒有這個的話，app 開著時失敗的項目要等到下次回前景或網路恢復才會再送。
    private func scheduleRetry() async {
        retryTask?.cancel()
        retryTask = nil
        guard !needsRelogin, let userId, let next = await outbox.nextAttemptDate(userId: userId) else { return }
        let delay = max(1, next.timeIntervalSinceNow)
        retryTask = Task { [weak self] in
            try? await Task.sleep(for: .seconds(delay))
            guard !Task.isCancelled else { return }
            await self?.drainOutbox()
        }
    }

    // MARK: 提醒記帳

    fileprivate static let remindersKey = "reminder.enabled"
    fileprivate static let reminderPromptDismissedKey = "reminder.promptDismissed"

    /// 首頁是否顯示通知引導卡（尚未允許或先前拒絕，且使用者沒按過關閉）。
    var shouldShowReminderBanner: Bool {
        guard phase == .ready, remindersEnabled, !reminderPromptDismissed else { return false }
        return notificationStatus == .notDetermined || notificationStatus == .denied
    }

    func setRemindersEnabled(_ on: Bool) async {
        remindersEnabled = on
        UserDefaults.standard.set(on, forKey: Self.remindersKey)
        await refreshReminders()
    }

    /// 使用者在引導卡或軟詢問中點「開啟提醒」時，才真正呼叫系統權限視窗。
    func requestReminderPermission() async {
        _ = await reminders.requestAuthorization()
        await refreshReminders()
    }

    /// 使用者點「先不要 / 不用了」：記住選擇，不再主動打擾（不消耗 iOS 系統彈窗）。
    func dismissReminderPrompt() {
        reminderPromptDismissed = true
        pendingReminderPrompt = false
        UserDefaults.standard.set(true, forKey: Self.reminderPromptDismissedKey)
    }

    /// 排好每天 12、15、18、21 點的提醒。不在登入時自動彈系統權限視窗，改由引導卡或記完第一筆後再問。
    func refreshReminders() async {
        let status = await reminders.authorizationStatus
        notificationStatus = status
        if phase == .ready, remindersEnabled, status == .authorized {
            reminders.schedule()
        } else {
            reminders.cancelAll()
        }
    }

    /// 記完一筆帳後檢查：還沒問過通知權限、也沒關過引導時，回到首頁跳軟詢問。
    private func noteEntryRecorded() {
        if remindersEnabled, !reminderPromptDismissed, notificationStatus == .notDetermined {
            pendingReminderPrompt = true
        }
    }

    // MARK: 寫入（全部經過待上傳，§4）

    /// 記一筆。先存進待上傳，再試著送出；沒網路也不會失敗（§0 原則 2）。
    func add(_ input: TransactionInput) async {
        await enqueue(.createTransaction(input))
        noteEntryRecorded()
    }

    /// 送出解析工作，然後在畫面上等最多 30 秒（§2.2）。
    ///
    /// - Returns: 解析好（或失敗）的工作；沒網路或等不到時是 nil，結果之後會出現在「待處理」。
    func submitParse(_ upload: ParseJobUpload) async -> ParseJob? {
        await enqueue(.createParseJob(upload))
        noteEntryRecorded()
        guard !outboxItems.contains(where: { $0.operation == .createParseJob(upload) }) else {
            return nil  // 還沒送出去
        }
        return await waitForParse(upload.id)
    }

    /// 在畫面上等解析結果，最多 30 秒。
    func waitForParse(_ id: UUID) async -> ParseJob? {
        let api = self.api
        let job = try? await ParseJobWaiter.wait(for: id, fetch: { try await api.parseJob($0) })
        await refreshParseJobs()
        return job
    }

    func confirm(_ job: ParseJob, transactions: [TransactionInput]) async {
        parseJobs.removeAll { $0.id == job.id }
        await enqueue(.confirmParseJob(jobId: job.id, transactions: transactions))
    }

    func discard(_ job: ParseJob) async {
        parseJobs.removeAll { $0.id == job.id }
        await enqueue(.discardParseJob(jobId: job.id))
    }

    /// 請後端重跑解析（不重新上傳）。需要連線。
    /// - Returns: 失敗的原因；成功是 nil。
    func retry(_ job: ParseJob) async -> String? {
        do {
            let updated = try await api.retryParseJob(job.id)
            parseJobs = parseJobs.map { $0.id == job.id ? updated : $0 }
            return nil
        } catch {
            handle(error)
            return (error as? APIError)?.message ?? error.localizedDescription
        }
    }

    /// 修改「需要處理」的待上傳項目後重新送出。
    func resubmit(_ item: OutboxItem, with operation: OutboxOperation) async {
        await outbox.replace(item.id, with: operation)
        await drainOutbox()
    }

    func removeFromOutbox(_ item: OutboxItem) async {
        await outbox.remove(item.id)
        if let userId { outboxItems = await outbox.items(for: userId) }
    }

    /// 修改已上傳的交易（需要連線，不進待上傳佇列；N9）。
    func update(_ transaction: MMCore.Transaction, with input: TransactionInput) async throws {
        _ = try await api.updateTransaction(transaction.id, with: input)
        await refreshLedgerData()
    }

    func delete(_ transaction: MMCore.Transaction) async throws {
        try await api.deleteTransaction(transaction.id)
        transactions.removeAll { $0.id == transaction.id }
        await refreshLedgerData()
    }

    func refreshParseJobs() async {
        if let jobs = try? await api.parseJobs(status: [.done, .failed]) { parseJobs = jobs }
    }

    /// 把錄音 / 照片存進附件資料夾，回傳檔名（放進 ParseJobUpload）。
    func saveAttachment(_ data: Data, extension ext: String) throws -> String {
        let name = "\(UUID().uuidString).\(ext)"
        try data.write(to: attachments.appendingPathComponent(name), options: .atomic)
        return name
    }

    func newAttachmentURL(extension ext: String) -> (name: String, url: URL) {
        let name = "\(UUID().uuidString).\(ext)"
        return (name, attachments.appendingPathComponent(name))
    }

    // MARK: 帳號管理、匯出、回饋與同意

    static let termsURL = URL(string: "https://codai8.com/terms/")!
    static let privacyURL = URL(string: "https://codai8.com/privacy/")!
    static let currentTermsVersion = "2026-12"
    static let currentPrivacyVersion = "2026-12"

    func authConfig() async throws -> AuthConfig {
        try await api.session.authConfig()
    }

    func register(username: String, email: String?, password: String, password2: String,
                  inviteCode: String?) async throws {
        try await api.session.register(
            username: username,
            password: password,
            password2: password2,
            email: email,
            inviteCode: inviteCode,
            termsVersion: Self.currentTermsVersion,
            privacyVersion: Self.currentPrivacyVersion
        )
        // 若註冊回應本身帶 token，直接完成登入狀態；否則用剛註冊的帳密登入。
        if await api.session.isLoggedIn {
            let newUser = await api.session.userId
            if newUser != userId {
                cache.clear()
                clearData()
            }
            userId = newUser
            self.username = username
            UserDefaults.standard.set(username, forKey: usernameKey)
            UserDefaults.standard.set(newUser, forKey: lastUserKey)
            needsRelogin = false
            phase = .ready
            await syncNow()
        } else {
            try await login(username: username, password: password)
        }
    }

    func requestInvite(email: String, name: String, note: String) async throws {
        let trimmedName = name.trimmingCharacters(in: .whitespacesAndNewlines)
        let trimmedNote = note.trimmingCharacters(in: .whitespacesAndNewlines)
        try await api.session.requestInvite(InviteRequestInput(
            email: email.trimmingCharacters(in: .whitespacesAndNewlines),
            name: trimmedName.isEmpty ? nil : trimmedName,
            note: trimmedNote.isEmpty ? nil : trimmedNote
        ))
    }

    func refreshConsent() async {
        guard let fetched = try? await api.accountConsent() else { return }
        consent = fetched
        cache.save(fetched, key: "consent")
    }

    func updateAIConsent(_ agreed: Bool) async throws {
        let updated = try await api.updateAccountConsent(AccountConsentPatch(aiParsingConsent: agreed))
        consent = updated
        cache.save(updated, key: "consent")
    }

    /// 匯出個人資料 JSON 並存成暫存檔，供系統 Share Sheet 分享。
    func exportAccountData() async throws -> URL {
        let exported = try await api.exportAccountData()
        let url = FileManager.default.temporaryDirectory.appendingPathComponent(exported.filename)
        try exported.data.write(to: url, options: .atomic)
        return url
    }

    /// 永久刪除帳號：成功後清除本機 token、快取、待上傳與提醒，並導回登入頁。
    func deleteAccount(password: String) async throws {
        try await api.deleteAccount(password: password)
        reminders.cancelAll()
        await api.session.clearLocalTokens()
        for item in outboxItems {
            await outbox.remove(item.id)
        }
        cache.clear()
        clearData()
        userId = nil
        username = ""
        needsRelogin = false
        UserDefaults.standard.removeObject(forKey: lastUserKey)
        UserDefaults.standard.removeObject(forKey: usernameKey)
        phase = .loggedOut
    }

    /// 送出問題回報（自動附上 App / iOS 版本、最近一次錯誤的 X-Request-ID 與簡要錯誤 log）。
    func submitFeedback(id: UUID, message: String) async throws -> FeedbackReport {
        let info = Bundle.main.infoDictionary
        let version = info?["CFBundleShortVersionString"] as? String ?? "?"
        let build = info?["CFBundleVersion"] as? String ?? "?"
        let header = "Client: iOS \(UIDevice.current.systemVersion) / co-money \(version) (\(build))"
        let errorLog = diagnostics.formattedLogSnapshot(maxLength: 19_500)
        let snapshot = errorLog.map { "\(header)\n\($0)" } ?? header
        let input = FeedbackInput(
            id: id,
            message: message,
            relatedRequestId: diagnostics.lastErrorRequestId,
            logSnapshot: snapshot
        )
        return try await api.submitFeedback(input).value
    }

    private func enqueue(_ operation: OutboxOperation) async {
        guard let userId else { return }
        await outbox.enqueue(operation, userId: userId)
        await drainOutbox()
    }
}

/// 一個帳本、一個月的資料，整份存進快取。
struct LedgerSnapshot: Codable, Sendable {
    var summary: [CategorySummaryItem]
    var previousSummary: [CategorySummaryItem]
    var tags: [Tag]
    var transactions: [MMCore.Transaction]
}
