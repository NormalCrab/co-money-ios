import Foundation
import Testing
@testable import MMCore

@Suite("帳號合規、錯誤代碼與預約花費")
struct AccountAndComplianceTests {
    @Test("所有請求自動帶上 X-App-Version 並記錄 X-Request-ID")
    func headersAndDiagnostics() async throws {
        let diagnostics = RequestDiagnostics()
        let transport = FakeTransport { req in
            if req.fullPath.hasSuffix("ledgers/") {
                return HTTPResponse(status: 200, body: Data("[]".utf8), headers: ["X-Request-ID": "req-ok-1"])
            }
            return HTTPResponse(
                status: 429,
                body: Data(#"{"detail": "Request was throttled.", "code": "throttled"}"#.utf8),
                headers: ["X-Request-ID": "req-err-429"]
            )
        }
        let store = InMemoryTokenStore(AuthTokens(access: "tok", refresh: "ref"))
        let session = AuthSession(baseURL: baseURL, transport: transport, store: store, appVersion: "1.2.0", diagnostics: diagnostics)
        let client = APIClient(baseURL: baseURL, transport: transport, session: session, appVersion: "1.2.0", diagnostics: diagnostics)

        _ = try await client.ledgers()
        #expect(transport.requests.first?.headers["X-App-Version"] == "1.2.0")
        #expect(diagnostics.lastRequestId == "req-ok-1")
        #expect(diagnostics.lastErrorRequestId == nil)

        do {
            _ = try await client.submitFeedback(FeedbackInput(message: "test"))
            Issue.record("Expected throttled error")
        } catch let error as APIError {
            #expect(error.code == "throttled")
        }
        #expect(diagnostics.lastErrorRequestId == "req-err-429")
        let snapshot = diagnostics.formattedLogSnapshot()
        #expect(snapshot?.contains("req=req-err-429") == true)
        #expect(snapshot?.contains("code=throttled") == true)
    }

    @Test("錯誤代碼對應中英文文案，支援頂層與巢狀欄位物件")
    func errorCodeParsingAndLocalization() {
        let topLevel = APIError.from(status: 400, body: Data(#"{"detail": "Invalid password.", "code": "invalid_password"}"#.utf8))
        #expect(topLevel.code == "invalid_password")
        #expect(APIError.localizedMessage(forCode: "invalid_password", language: .traditionalChinese) == "密碼錯誤")
        #expect(APIError.localizedMessage(forCode: "invalid_password", language: .english) == "Incorrect password.")

        let nested = APIError.from(status: 400, body: Data(#"{"password": [{"message": "Wrong", "code": "family_owner_must_transfer"}]}"#.utf8))
        #expect(nested.code == "family_owner_must_transfer")
        #expect(APIError.localizedMessage(forCode: "family_owner_must_transfer", language: .traditionalChinese)?.contains("擁有者") == true)
        #expect(APIError.localizedMessage(forCode: "family_owner_must_transfer", language: .english)?.contains("owner") == true)

        #expect(APIError.localizedMessage(forCode: "empty_message", language: .english) == "Please enter a message.")
        #expect(APIError.localizedMessage(forCode: "id_already_in_use", language: .english)?.contains("already in use") == true)
        #expect(APIError.localizedMessage(forCode: "throttled", language: .english)?.contains("Too many requests") == true)
    }

    @Test("刪除帳號 API 與錯誤處理")
    func deleteAccount() async throws {
        let (client, transport, _) = makeClient { req in
            #expect(req.method == "POST")
            #expect(req.fullPath == "/api/v2/account/delete/")
            let password = req.bodyJSON["password"] as? String
            if password == "secret" {
                return json(200, #"{"detail": "Account and associated personal data permanently deleted."}"#)
            }
            return json(400, #"{"detail": "Invalid password.", "code": "invalid_password"}"#)
        }

        try await client.deleteAccount(password: "secret")
        #expect(transport.requests.count == 1)

        do {
            try await client.deleteAccount(password: "wrong")
            Issue.record("Expected invalid_password")
        } catch let error as APIError {
            #expect(error.code == "invalid_password")
        }
    }

    @Test("匯出個人資料解析 Content-Disposition 檔名")
    func exportAccountData() async throws {
        let payload = Data(#"{"account":{"username":"alex"}}"#.utf8)
        let (client, _, _) = makeClient { req in
            #expect(req.method == "GET")
            #expect(req.fullPath == "/api/v2/account/export/")
            return HTTPResponse(
                status: 200,
                body: payload,
                headers: ["Content-Disposition": #"attachment; filename="mm-data-export-alex.json""#]
            )
        }

        let exported = try await client.exportAccountData()
        #expect(exported.filename == "mm-data-export-alex.json")
        #expect(exported.data == payload)
    }

    @Test("問題回報送出與冪等重送")
    func submitFeedback() async throws {
        let id = UUID()
        final class Flag: @unchecked Sendable {
            private let lock = NSLock()
            private var value = true
            func takeFirst() -> Bool {
                lock.lock(); defer { lock.unlock() }
                let was = value; value = false; return was
            }
        }
        let flag = Flag()
        let (client, transport, _) = makeClient { req in
            #expect(req.method == "POST")
            #expect(req.fullPath == "/api/v2/feedback/")
            let status = flag.takeFirst() ? 201 : 200
            return json(status, """
            {"id": "\(id.apiString)", "message": "匯率頁閃退", "related_request_id": "req-1",
             "log_snapshot": "log", "created_at": "2026-12-28T10:00:00Z"}
            """)
        }

        let input = FeedbackInput(id: id, message: "匯率頁閃退", relatedRequestId: "req-1", logSnapshot: "log")
        let created = try await client.submitFeedback(input)
        guard case .created(let report) = created else { Issue.record("Expected .created"); return }
        #expect(report.id == id)
        #expect(transport.requests[0].bodyJSON["related_request_id"] as? String == "req-1")

        let existing = try await client.submitFeedback(input)
        guard case .existing = existing else { Issue.record("Expected .existing"); return }
    }

    @Test("同意狀態讀取、部分更新與註冊帶同意欄位")
    func consentAndRegister() async throws {
        let (client, transport, _) = makeClient { req in
            if req.fullPath == "/api/v2/account/consent/" && req.method == "GET" {
                return json(200, """
                {"terms_version": "2026-12", "terms_accepted_at": "2026-12-28T10:00:00+00:00",
                 "privacy_version": "2026-12", "privacy_accepted_at": "2026-12-28T10:00:00+00:00",
                 "ai_parsing_consent": false, "ai_parsing_consent_at": null}
                """)
            }
            if req.fullPath == "/api/v2/account/consent/" && req.method == "PATCH" {
                return json(200, """
                {"terms_version": "2026-12", "terms_accepted_at": "2026-12-28T10:00:00+00:00",
                 "privacy_version": "2026-12", "privacy_accepted_at": "2026-12-28T10:00:00+00:00",
                 "ai_parsing_consent": true, "ai_parsing_consent_at": "2026-12-28T10:05:00+00:00"}
                """)
            }
            return json(201, #"{"access": "a", "refresh": "r"}"#)
        }

        let initial = try await client.accountConsent()
        #expect(initial.termsVersion == "2026-12")
        #expect(initial.aiParsingConsent == false)

        let updated = try await client.updateAccountConsent(AccountConsentPatch(aiParsingConsent: true))
        #expect(updated.aiParsingConsent == true)
        // PATCH 只送出 ai_parsing_consent，不帶其他 nil 欄位
        let patchJSON = transport.requests[1].bodyJSON
        #expect(patchJSON.keys.sorted() == ["ai_parsing_consent"])

        try await client.session.register(
            username: "newuser", password: "pw",
            termsVersion: "2026-12", privacyVersion: "2026-12", aiParsingConsent: true
        )
        let regJSON = transport.requests[2].bodyJSON
        #expect(regJSON["terms_version"] as? String == "2026-12")
        #expect(regJSON["privacy_version"] as? String == "2026-12")
        #expect(regJSON["ai_parsing_consent"] as? Bool == true)
    }

    @Test("Tag 解析 scheduled 欄位並向下相容舊快取")
    func tagScheduledDecoding() throws {
        let withScheduled = Data("""
        {"id": "\(UUID().apiString)", "name": "伙食費", "budget_amount": "10000.00",
         "period_start": "2026-12-01", "period_end": "2026-12-31", "is_periodic": true,
         "spent": "5000.00", "scheduled": "3000.00", "remaining": "5000.00"}
        """.utf8)
        let tag1 = try APICoding.decoder().decode(MMCore.Tag.self, from: withScheduled)
        #expect(tag1.scheduled == Money(3000))

        let legacy = Data("""
        {"id": "\(UUID().apiString)", "name": "舊快取", "budget_amount": "10000.00",
         "is_periodic": false, "spent": "2000.00", "remaining": "8000.00"}
        """.utf8)
        let tag2 = try APICoding.decoder().decode(MMCore.Tag.self, from: legacy)
        #expect(tag2.scheduled == .zero)
    }

    @Test("預設帳本名稱依語言顯示中英文，自訂名稱維持原樣")
    func ledgerLocalizedDisplayName() {
        #expect(Ledger.localizedDisplayName("家庭開銷", language: .english) == "Family Expenses")
        #expect(Ledger.localizedDisplayName("私人帳本", language: .english) == "Personal")
        #expect(Ledger.localizedDisplayName("alex的私人帳本", language: .english) == "alex's Personal")
        #expect(Ledger.localizedDisplayName("alex 的私人帳本", language: .english) == "alex's Personal")
        #expect(Ledger.localizedDisplayName("Family Expenses", language: .traditionalChinese) == "家庭開銷")
        #expect(Ledger.localizedDisplayName("Personal", language: .traditionalChinese) == "私人帳本")
        #expect(Ledger.localizedDisplayName("alex's Personal", language: .traditionalChinese) == "alex的私人帳本")
        #expect(Ledger.localizedDisplayName("東京旅遊", language: .english) == "東京旅遊")
    }

    @Test("取得註冊設定（require_invite_code true / false）與申請邀請碼")
    func authConfigAndInviteRequest() async throws {
        let transport = FakeTransport { req in
            if req.fullPath == "/api/auth/config/" {
                #expect(req.method == "GET")
                #expect(req.headers["Authorization"] == nil)
                #expect(req.headers["X-App-Version"] == "1.0")
                return json(200, #"{"require_invite_code": true}"#)
            }
            if req.fullPath == "/api/auth/invite-requests/" {
                #expect(req.method == "POST")
                #expect(req.headers["Authorization"] == nil)
                let email = req.bodyJSON["email"] as? String
                if email == "rate@example.com" {
                    return json(429, #"{"detail": "Too many requests.", "code": "throttled"}"#)
                }
                return json(201, #"{"detail": "Your invite request has been received."}"#)
            }
            return json(404, "{}")
        }
        let session = AuthSession(baseURL: baseURL, transport: transport, store: InMemoryTokenStore(), appVersion: "1.0")

        let config = try await session.authConfig()
        #expect(config.requireInviteCode == true)

        try await session.requestInvite(InviteRequestInput(email: "user@example.com", name: "Alex", note: "Family budgeting"))
        let reqBody = transport.requests[1].bodyJSON
        #expect(reqBody["email"] as? String == "user@example.com")
        #expect(reqBody["name"] as? String == "Alex")
        #expect(reqBody["note"] as? String == "Family budgeting")

        do {
            try await session.requestInvite(InviteRequestInput(email: "rate@example.com"))
            Issue.record("Expected throttled error")
        } catch let error as APIError {
            #expect(error.code == "throttled")
        }
    }

    @Test("邀請碼註冊 payload（含 password2 / 省略 invite_code）與邀請碼錯誤代碼本地化")
    func inviteRegisterAndErrorCodes() async throws {
        let transport = FakeTransport { req in
            #expect(req.fullPath == "/api/auth/register/")
            return json(201, #"{"id": 1, "username": "alex"}"#)
        }
        let session = AuthSession(baseURL: baseURL, transport: transport, store: InMemoryTokenStore())

        // 帶邀請碼註冊（邀請制下省略 email，由後端自動從申請表帶入）
        try await session.register(
            username: "alex", password: "StrongPassword123!", password2: "StrongPassword123!",
            email: nil, inviteCode: "8K4P-9X2Q",
            termsVersion: "2026-12", privacyVersion: "2026-12"
        )
        let body1 = transport.requests[0].bodyJSON
        #expect(body1["email"] == nil)
        #expect(body1["password2"] as? String == "StrongPassword123!")
        #expect(body1["invite_code"] as? String == "8K4P-9X2Q")
        #expect(body1["terms_version"] as? String == "2026-12")
        #expect(body1["privacy_version"] as? String == "2026-12")

        // 不需邀請碼時省略 invite_code
        try await session.register(
            username: "open", password: "StrongPassword123!", password2: "StrongPassword123!",
            email: "open@example.com", inviteCode: nil,
            termsVersion: "2026-12", privacyVersion: "2026-12"
        )
        let body2 = transport.requests[1].bodyJSON
        #expect(body2["invite_code"] == nil)

        // 驗證 5 個錯誤代碼的中英文對應
        for code in ["invite_code_required", "invite_code_invalid", "invite_code_already_used", "invite_code_expired", "throttled"] {
            #expect(APIError.localizedMessage(forCode: code, language: .traditionalChinese) != nil)
            #expect(APIError.localizedMessage(forCode: code, language: .english) != nil)
        }
    }
}
