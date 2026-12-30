import Foundation
#if canImport(FoundationNetworking)
import FoundationNetworking
#endif

public struct HTTPRequest: Sendable, Hashable {
    public var method: String
    public var url: URL
    public var headers: [String: String]
    public var body: Data?

    public init(method: String, url: URL, headers: [String: String] = [:], body: Data? = nil) {
        self.method = method
        self.url = url
        self.headers = headers
        self.body = body
    }
}

public struct HTTPResponse: Sendable, Hashable {
    public var status: Int
    public var body: Data
    public var headers: [String: String]

    public init(status: Int, body: Data = Data(), headers: [String: String] = [:]) {
        self.status = status
        self.body = body
        self.headers = headers
    }

    /// 不分大小寫讀取回應 header。
    public func header(_ name: String) -> String? {
        let lower = name.lowercased()
        return headers.first { $0.key.lowercased() == lower }?.value
    }
}

/// 實際把請求送出去的那一層。測試換成假的，app 用 `URLSessionTransport`。
public protocol HTTPTransport: Sendable {
    /// 網路層的失敗（沒網路、逾時）丟出錯誤；有收到回應就回傳，不管狀態碼。
    func send(_ request: HTTPRequest) async throws -> HTTPResponse
}

public struct URLSessionTransport: HTTPTransport {
    private let session: URLSession

    public init(session: URLSession = .shared) {
        self.session = session
    }

    public func send(_ request: HTTPRequest) async throws -> HTTPResponse {
        var urlRequest = URLRequest(url: request.url)
        urlRequest.httpMethod = request.method
        urlRequest.httpBody = request.body
        urlRequest.timeoutInterval = 30
        for (name, value) in request.headers {
            urlRequest.setValue(value, forHTTPHeaderField: name)
        }
        let (data, response) = try await session.data(for: urlRequest)
        let http = response as? HTTPURLResponse
        let status = http?.statusCode ?? 0
        var headers: [String: String] = [:]
        if let rawHeaders = http?.allHeaderFields {
            for (key, value) in rawHeaders {
                headers[String(describing: key)] = String(describing: value)
            }
        }
        return HTTPResponse(status: status, body: data, headers: headers)
    }
}

/// API 呼叫失敗的分類。分類決定了待上傳的項目要怎麼處理（ios-design §4.3）。
public enum APIError: Error, Hashable, Sendable {
    /// 沒有網路、逾時、DNS 失敗：之後再試。
    case offline(String)
    /// 登入失效（refresh token 也被拒絕）：要重新登入，待上傳的資料保留。
    case unauthorized
    /// 4xx：資料本身有問題，重送也沒用，要使用者處理。
    case client(status: Int, message: String, fieldErrors: [String: [String]], code: String? = nil)
    /// 5xx：伺服器的問題，之後再試。
    case server(status: Int)
    /// 回應的格式和預期的不一樣。
    case decoding(String)

    /// 這個錯誤之後重試有沒有機會成功。
    public var isRetryable: Bool {
        switch self {
        case .offline, .server: true
        case .unauthorized, .client, .decoding: false
        }
    }

    /// 後端回傳的固定錯誤代碼（例如 `invalid_password`、`throttled`）。
    public var code: String? {
        if case .client(_, _, _, let code) = self { return code }
        return nil
    }

    /// 給使用者看的訊息。優先依固定錯誤代碼對應本地化文案，沒有對應才退回後端訊息。
    public var message: String {
        switch self {
        case .offline:
            return localized("沒有網路，連線後會自動送出", "You're offline. It'll be sent when you're back online.")
        case .unauthorized:
            return localized("登入已過期，請重新登入", "Your session expired. Sign in again.")
        case .client(_, let message, _, let code):
            if let code, let mapped = Self.localizedMessage(forCode: code) { return mapped }
            return message
        case .server:
            return localized("伺服器暫時有問題，稍後會自動重試", "The server is having trouble. It'll retry automatically.")
        case .decoding:
            return localized("伺服器的回應格式不對，請更新 app", "Unexpected server response. Update the app.")
        }
    }

    /// 固定錯誤代碼 → 本地化文案（不依賴解析後端英文句子）。
    public static func localizedMessage(forCode code: String, language: AppLanguage = .current) -> String? {
        switch code {
        case "invalid_password":
            localized("密碼錯誤", "Incorrect password.", language)
        case "family_owner_must_transfer":
            localized("你仍是家庭帳本的擁有者，請先轉移擁有權或移除其他成員，再刪除帳號。",
                      "You are still the owner of a family ledger with other active members. Transfer ownership or remove other members before deleting your account.",
                      language)
        case "empty_message":
            localized("請填寫問題內容", "Please enter a message.", language)
        case "id_already_in_use":
            localized("這筆回報編號已被使用，請重試。", "This report ID is already in use. Please try again.", language)
        case "throttled":
            localized("送出太頻繁，請稍後再試。", "Too many requests. Please try again later.", language)
        case "invite_code_required":
            localized("請填寫邀請碼。", "Please enter an invite code.", language)
        case "invite_code_invalid":
            localized("邀請碼無效或已停用。", "This invite code is invalid or inactive.", language)
        case "invite_code_already_used":
            localized("此邀請碼已被使用過。", "This invite code has already been used.", language)
        case "invite_code_expired":
            localized("此邀請碼已過期。", "This invite code has expired.", language)
        case "ai_consent_required", "ai_parsing_consent_required":
            localized("請先同意第三方 AI 解析服務再使用此功能。",
                      "Please agree to third-party AI parsing before using this feature.",
                      language)
        default:
            nil
        }
    }

    /// 依狀態碼和回應內容分類。
    static func from(status: Int, body: Data) -> APIError {
        switch status {
        case 401: return .unauthorized
        case 400..<500:
            let (message, fields, code) = ErrorBody.parse(body)
            let resolvedCode = code ?? (status == 429 ? "throttled" : nil)
            return .client(status: status, message: message ?? defaultMessage(status), fieldErrors: fields, code: resolvedCode)
        default: return .server(status: status)
        }
    }

    private static func defaultMessage(_ status: Int) -> String {
        switch status {
        case 403: localized("沒有權限（可能已經被移出這個帳本）", "No permission. You may have been removed from this ledger.")
        case 404: localized("找不到這筆資料，可能已經被刪除", "Not found. It may have been deleted.")
        case 409: localized("資料衝突，請重新整理", "Conflict. Pull to refresh.")
        case 429: localized("送出太頻繁，請稍後再試。", "Too many requests. Please try again later.")
        default: localized("資料有誤（\(status)）", "Invalid data (\(status))")
        }
    }
}

/// DRF 的錯誤回應有好幾種形狀：
/// `{"detail": "..."}`、`{"欄位": ["訊息"]}`、`{"non_field_errors": [...]}`、巢狀的清單。
/// 全部攤平成一句話給使用者看，並保留欄位對應給表單用。
enum ErrorBody {
    static func parse(_ body: Data) -> (message: String?, fields: [String: [String]], code: String?) {
        guard let json = try? JSONSerialization.jsonObject(with: body) else {
            return (nil, [:], nil)
        }
        var fields: [String: [String]] = [:]
        var code: String?
        if let object = json as? [String: Any] {
            code = object["code"] as? String
            if let detail = object["detail"] as? String {
                return (detail, [:], code)
            }
            for (key, value) in object where key != "code" {
                let messages = strings(in: value)
                if !messages.isEmpty { fields[key] = messages }
                if code == nil { code = firstCode(in: value) }
            }
        }
        let all = fields.keys.sorted { a, b in
            // 不屬於特定欄位的錯誤放前面，其餘照欄位名排，讓訊息順序固定。
            (a == "non_field_errors" ? 0 : 1, a) < (b == "non_field_errors" ? 0 : 1, b)
        }.flatMap { fields[$0]! }
        let message = all.isEmpty ? strings(in: json).first : all.joined(separator: "；")
        return (message, fields, code)
    }

    private static func strings(in value: Any) -> [String] {
        switch value {
        case let text as String:
            return [text]
        case let list as [Any]:
            return list.flatMap(strings(in:))
        case let object as [String: Any]:
            if let message = object["message"] as? String { return [message] }
            if let detail = object["detail"] as? String { return [detail] }
            return object.keys.sorted().filter { $0 != "code" }.flatMap { strings(in: object[$0]!) }
        default:
            return []
        }
    }

    private static func firstCode(in value: Any) -> String? {
        switch value {
        case let list as [Any]:
            for item in list {
                if let found = firstCode(in: item) { return found }
            }
            return nil
        case let object as [String: Any]:
            if let c = object["code"] as? String { return c }
            for key in object.keys.sorted() {
                if let found = firstCode(in: object[key]!) { return found }
            }
            return nil
        default:
            return nil
        }
    }
}

/// 記錄最近幾次 API 回應的 `X-Request-ID` 與錯誤摘要，供問題回報自動附上。
public final class RequestDiagnostics: @unchecked Sendable {
    public struct Entry: Sendable, Hashable {
        public var timestamp: Date
        public var method: String
        public var path: String
        public var status: Int
        public var requestId: String?
        public var code: String?
        public var summary: String
    }

    private let lock = NSLock()
    private let maxEntries: Int
    private var _lastRequestId: String?
    private var _errors: [Entry] = []

    public init(maxEntries: Int = 10) {
        self.maxEntries = maxEntries
    }

    public var lastRequestId: String? {
        lock.lock(); defer { lock.unlock() }
        return _lastRequestId
    }

    public var lastErrorRequestId: String? {
        lock.lock(); defer { lock.unlock() }
        return _errors.last(where: { $0.requestId != nil })?.requestId
    }

    public var recentErrors: [Entry] {
        lock.lock(); defer { lock.unlock() }
        return _errors
    }

    public func recordResponse(method: String, path: String, response: HTTPResponse, error: APIError? = nil) {
        let requestId = response.header("X-Request-ID")
        lock.lock(); defer { lock.unlock() }
        if let requestId, !requestId.isEmpty {
            _lastRequestId = requestId
        }
        guard response.status >= 400 || error != nil else { return }
        let entry = Entry(
            timestamp: Date(),
            method: method,
            path: path,
            status: response.status,
            requestId: requestId,
            code: error?.code,
            summary: error?.message ?? "HTTP \(response.status)"
        )
        _errors.append(entry)
        if _errors.count > maxEntries {
            _errors.removeFirst(_errors.count - maxEntries)
        }
    }

    /// 組成簡要錯誤 log 字串（不超過 `maxLength` 字），沒有錯誤時回傳 nil。
    public func formattedLogSnapshot(maxLength: Int = 20_000) -> String? {
        let entries = recentErrors
        guard !entries.isEmpty else { return nil }
        let lines = entries.map { entry -> String in
            let ts = APICoding.formatDate(entry.timestamp)
            let reqId = entry.requestId.map { " req=\($0)" } ?? ""
            let code = entry.code.map { " code=\($0)" } ?? ""
            return "[\(ts)] \(entry.method) \(entry.path) -> \(entry.status)\(reqId)\(code): \(entry.summary)"
        }
        let text = lines.joined(separator: "\n")
        return text.count > maxLength ? String(text.suffix(maxLength)) : text
    }
}

/// multipart/form-data 的內容（建立解析工作時附音檔 / 圖片）。
public struct MultipartForm: Sendable {
    public let boundary: String
    private var parts: [Data] = []

    public init(boundary: String = "mm-\(UUID().uuidString)") {
        self.boundary = boundary
    }

    public mutating func add(_ name: String, _ value: String) {
        var part = Data()
        part.append("--\(boundary)\r\n")
        part.append("Content-Disposition: form-data; name=\"\(name)\"\r\n\r\n")
        part.append(value)
        part.append("\r\n")
        parts.append(part)
    }

    public mutating func addFile(_ name: String, filename: String, mimeType: String, data: Data) {
        var part = Data()
        part.append("--\(boundary)\r\n")
        part.append("Content-Disposition: form-data; name=\"\(name)\"; filename=\"\(filename)\"\r\n")
        part.append("Content-Type: \(mimeType)\r\n\r\n")
        part.append(data)
        part.append("\r\n")
        parts.append(part)
    }

    public var contentType: String { "multipart/form-data; boundary=\(boundary)" }

    public var body: Data {
        var data = parts.reduce(into: Data()) { $0.append($1) }
        data.append("--\(boundary)--\r\n")
        return data
    }
}

extension Data {
    mutating func append(_ text: String) {
        append(Data(text.utf8))
    }
}
