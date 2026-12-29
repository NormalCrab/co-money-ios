import Foundation

/// 個人資料匯出結果（`GET /api/v2/account/export/`）。
public struct AccountExport: Sendable, Hashable {
    public var filename: String
    public var data: Data

    public init(filename: String, data: Data) {
        self.filename = filename
        self.data = data
    }
}

/// 問題回報輸入（`POST /api/v2/feedback/`）。
public struct FeedbackInput: Encodable, Sendable, Hashable {
    public var id: UUID
    public var message: String
    public var relatedRequestId: String?
    public var logSnapshot: String?

    public init(id: UUID = UUID(), message: String, relatedRequestId: String? = nil, logSnapshot: String? = nil) {
        self.id = id
        self.message = message
        self.relatedRequestId = relatedRequestId
        self.logSnapshot = logSnapshot
    }
}

/// 後端回傳的問題回報紀錄。
public struct FeedbackReport: Codable, Sendable, Hashable, Identifiable {
    public var id: UUID
    public var message: String
    public var relatedRequestId: String?
    public var logSnapshot: String?
    public var createdAt: Date

    public init(id: UUID, message: String, relatedRequestId: String? = nil, logSnapshot: String? = nil, createdAt: Date) {
        self.id = id
        self.message = message
        self.relatedRequestId = relatedRequestId
        self.logSnapshot = logSnapshot
        self.createdAt = createdAt
    }
}

/// 服務條款、隱私權政策與第三方 AI 解析同意狀態（`GET` / `PATCH /api/v2/account/consent/`）。
public struct AccountConsent: Codable, Sendable, Hashable {
    public var termsVersion: String?
    public var termsAcceptedAt: Date?
    public var privacyVersion: String?
    public var privacyAcceptedAt: Date?
    public var aiParsingConsent: Bool
    public var aiParsingConsentAt: Date?

    public init(termsVersion: String? = nil, termsAcceptedAt: Date? = nil,
                privacyVersion: String? = nil, privacyAcceptedAt: Date? = nil,
                aiParsingConsent: Bool = false, aiParsingConsentAt: Date? = nil) {
        self.termsVersion = termsVersion
        self.termsAcceptedAt = termsAcceptedAt
        self.privacyVersion = privacyVersion
        self.privacyAcceptedAt = privacyAcceptedAt
        self.aiParsingConsent = aiParsingConsent
        self.aiParsingConsentAt = aiParsingConsentAt
    }
}

/// 更新同意狀態（只送非 nil 的欄位）。
public struct AccountConsentPatch: Encodable, Sendable, Hashable {
    public var termsVersion: String?
    public var privacyVersion: String?
    public var aiParsingConsent: Bool?

    public init(termsVersion: String? = nil, privacyVersion: String? = nil, aiParsingConsent: Bool? = nil) {
        self.termsVersion = termsVersion
        self.privacyVersion = privacyVersion
        self.aiParsingConsent = aiParsingConsent
    }

    private enum CodingKeys: String, CodingKey {
        case termsVersion, privacyVersion, aiParsingConsent
    }

    public func encode(to encoder: Encoder) throws {
        var container = encoder.container(keyedBy: CodingKeys.self)
        try container.encodeIfPresent(termsVersion, forKey: .termsVersion)
        try container.encodeIfPresent(privacyVersion, forKey: .privacyVersion)
        try container.encodeIfPresent(aiParsingConsent, forKey: .aiParsingConsent)
    }
}

extension APIClient {
    // MARK: 帳號管理、匯出、回饋與同意（合規）

    /// 永久刪除帳號（需輸入目前密碼驗證）。
    public func deleteAccount(password: String) async throws {
        struct Body: Encodable { var password: String }
        _ = try await send("POST", "api/v2/account/delete/", json: Body(password: password))
    }

    /// 匯出個人資料 JSON。
    public func exportAccountData() async throws -> AccountExport {
        let response = try await send("GET", "api/v2/account/export/")
        let filename = Self.extractFilename(from: response.header("Content-Disposition")) ?? "mm-data-export.json"
        return AccountExport(filename: filename, data: response.body)
    }

    /// 送出問題回報（同 `id` 重送回 200）。
    public func submitFeedback(_ input: FeedbackInput) async throws -> Created<FeedbackReport> {
        let response = try await send("POST", "api/v2/feedback/", json: input)
        let report: FeedbackReport = try decode(response)
        return response.status == 201 ? .created(report) : .existing(report)
    }

    /// 列出使用者過去送出的問題回報。
    public func feedbackReports() async throws -> [FeedbackReport] {
        try await getAllPages("api/v2/feedback/", query: [:])
    }

    /// 取得目前的條款與 AI 解析同意狀態。
    public func accountConsent() async throws -> AccountConsent {
        try await get("api/v2/account/consent/")
    }

    /// 更新條款或 AI 解析同意狀態。
    public func updateAccountConsent(_ patch: AccountConsentPatch) async throws -> AccountConsent {
        try decode(try await send("PATCH", "api/v2/account/consent/", json: patch))
    }

    /// 從 `Content-Disposition: attachment; filename="mm-data-export-alex.json"` 解析檔名。
    static func extractFilename(from header: String?) -> String? {
        guard let header else { return nil }
        for part in header.split(separator: ";") {
            let trimmed = part.trimmingCharacters(in: .whitespaces)
            if trimmed.lowercased().hasPrefix("filename=") {
                let raw = String(trimmed.dropFirst("filename=".count))
                    .trimmingCharacters(in: CharacterSet(charactersIn: "\"' "))
                let safe = URL(fileURLWithPath: raw).lastPathComponent
                if !safe.isEmpty { return safe }
            }
        }
        return nil
    }
}
