import MMCore
import SwiftUI

/// 建立新帳號（支援後端 `GET /api/auth/config/` 動態控制是否需要邀請碼）。
struct RegisterView: View {
    @Environment(AppModel.self) private var model
    @Environment(\.dismiss) private var dismiss

    @State private var username = ""
    @State private var email = ""
    @State private var password = ""
    @State private var password2 = ""
    @State private var inviteCode = ""
    @State private var agreedToTerms = false

    @State private var requireInviteCode: Bool
    @State private var isLoadingConfig = true
    @State private var configLoadFailed = false

    init(initialRequireInviteCode: Bool = false) {
        _requireInviteCode = State(initialValue: initialRequireInviteCode)
    }

    @State private var isSubmitting = false
    @State private var error: String?
    @State private var showRequestInvite = false

    private var trimmedUsername: String { username.trimmingCharacters(in: .whitespacesAndNewlines) }
    private var trimmedEmail: String { email.trimmingCharacters(in: .whitespacesAndNewlines) }
    private var trimmedInviteCode: String { inviteCode.trimmingCharacters(in: .whitespacesAndNewlines) }
    private var passwordsMatch: Bool { !password.isEmpty && password == password2 }

    private var canSubmit: Bool {
        !trimmedUsername.isEmpty
            && (requireInviteCode || !trimmedEmail.isEmpty)
            && passwordsMatch
            && agreedToTerms
            && (!requireInviteCode || !trimmedInviteCode.isEmpty)
            && !isSubmitting
    }

    var body: some View {
        NavigationStack {
            Form {
                if configLoadFailed {
                    Section {
                        HStack {
                            Text("無法取得最新註冊設定，已先顯示邀請碼欄位。")
                                .font(.footnote)
                                .foregroundStyle(.secondary)
                            Spacer()
                            Button("重試") { Task { await loadConfig() } }
                                .font(.footnote)
                        }
                    }
                }

                if requireInviteCode {
                    Section {
                        TextField("XXXX-XXXX", text: $inviteCode)
                            .textInputAutocapitalization(.characters)
                            .autocorrectionDisabled()
                            .font(.body.monospaced())
                            .onChange(of: inviteCode) { _, newValue in
                                let upper = newValue.uppercased()
                                if upper != newValue { inviteCode = upper }
                            }
                    } header: {
                        Text("邀請碼")
                    } footer: {
                        Text("系統會自動從邀請申請帶入您的電子郵件，無需重複填寫。")
                    }
                }

                Section("帳號資訊") {
                    TextField("帳號", text: $username)
                        .textContentType(.username)
                        .textInputAutocapitalization(.never)
                        .autocorrectionDisabled()
                    if !requireInviteCode {
                        TextField("電子郵件", text: $email)
                            .textContentType(.emailAddress)
                            .keyboardType(.emailAddress)
                            .textInputAutocapitalization(.never)
                            .autocorrectionDisabled()
                    }
                    SecureField("密碼", text: $password)
                        .textContentType(.newPassword)
                    SecureField("確認密碼", text: $password2)
                        .textContentType(.newPassword)
                    if !password2.isEmpty && !passwordsMatch {
                        Text("兩次輸入的密碼不一致")
                            .font(.footnote)
                            .foregroundStyle(Palette.warning)
                    }
                }

                Section {
                    Toggle(isOn: $agreedToTerms) {
                        Text("我已閱讀並同意服務條款與隱私權政策")
                            .font(.subheadline)
                    }
                    HStack(spacing: 16) {
                        Link("服務條款", destination: AppModel.termsURL)
                        Link("隱私權政策", destination: AppModel.privacyURL)
                    }
                    .font(.footnote)
                }

                if let error {
                    Section {
                        Text(error).foregroundStyle(Palette.warning)
                    }
                }

                Section {
                    Button(action: submit) {
                        HStack {
                            Spacer()
                            if isSubmitting { ProgressView() } else { Text("註冊").bold() }
                            Spacer()
                        }
                    }
                    .disabled(!canSubmit)
                }

                if requireInviteCode {
                    Section {
                        Button {
                            showRequestInvite = true
                        } label: {
                            HStack {
                                Spacer()
                                Text("沒有邀請碼？申請搶先體驗邀請碼")
                                    .font(.subheadline.weight(.medium))
                                Spacer()
                            }
                        }
                    }
                }
            }
            .navigationTitle("建立新帳號")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("取消") { dismiss() }
                }
            }
            .task { await loadConfig() }
            .sheet(isPresented: $showRequestInvite) {
                RequestInviteSheet()
            }
        }
    }

    private func loadConfig() async {
        isLoadingConfig = true
        configLoadFailed = false
        defer { isLoadingConfig = false }
        do {
            let config = try await model.authConfig()
            requireInviteCode = config.requireInviteCode
        } catch {
            // 網路暫時失敗時降級保留邀請碼欄位，不阻塞畫面，並提供重試。
            requireInviteCode = true
            configLoadFailed = true
        }
    }

    private func submit() {
        guard canSubmit else { return }
        isSubmitting = true
        error = nil
        Task {
            defer { isSubmitting = false }
            do {
                try await model.register(
                    username: trimmedUsername,
                    email: requireInviteCode ? nil : trimmedEmail,
                    password: password,
                    password2: password2,
                    inviteCode: requireInviteCode ? trimmedInviteCode : nil
                )
                dismiss()
            } catch let apiError as APIError {
                error = apiError.message
            } catch {
                self.error = error.localizedDescription
            }
        }
    }
}

/// 申請搶先體驗邀請碼（候補名單，公開端點不需 Token）。
struct RequestInviteSheet: View {
    @Environment(AppModel.self) private var model
    @Environment(\.dismiss) private var dismiss

    @State private var email = ""
    @State private var name = ""
    @State private var note = ""
    @State private var isSubmitting = false
    @State private var error: String?
    @State private var submitted = false

    private static let maxNameLength = 100
    private static let maxNoteLength = 1000

    private var trimmedEmail: String { email.trimmingCharacters(in: .whitespacesAndNewlines) }

    var body: some View {
        NavigationStack {
            Form {
                if submitted {
                    Section {
                        VStack(alignment: .leading, spacing: 8) {
                            Label("已收到您的申請！", systemImage: "checkmark.circle.fill")
                                .font(.headline)
                                .foregroundStyle(Palette.income)
                            Text("審核通過後，我們會將搶先體驗邀請碼寄到您的電子郵件。")
                                .font(.callout)
                                .foregroundStyle(.secondary)
                        }
                        .padding(.vertical, 4)
                    }
                    Section {
                        Button("返回註冊頁") { dismiss() }
                            .frame(maxWidth: .infinity)
                    }
                } else {
                    Section {
                        TextField("電子郵件（必填）", text: $email)
                            .textContentType(.emailAddress)
                            .keyboardType(.emailAddress)
                            .textInputAutocapitalization(.never)
                            .autocorrectionDisabled()
                        TextField("稱呼（選填）", text: $name)
                            .textContentType(.name)
                            .onChange(of: name) { _, value in
                                if value.count > Self.maxNameLength {
                                    name = String(value.prefix(Self.maxNameLength))
                                }
                            }
                        TextField("使用需求或備註（選填）", text: $note, axis: .vertical)
                            .lineLimit(3...6)
                            .onChange(of: note) { _, value in
                                if value.count > Self.maxNoteLength {
                                    note = String(value.prefix(Self.maxNoteLength))
                                }
                            }
                    } header: {
                        Text("申請搶先體驗")
                    } footer: {
                        Text("您的電子郵件僅用於寄送邀請碼，絕不會提供給第三方。")
                    }

                    if let error {
                        Section {
                            Text(error).foregroundStyle(Palette.warning)
                        }
                    }

                    Section {
                        Button(action: submit) {
                            HStack {
                                Spacer()
                                if isSubmitting { ProgressView() } else { Text("送出申請").bold() }
                                Spacer()
                            }
                        }
                        .disabled(trimmedEmail.isEmpty || isSubmitting)
                    }
                }
            }
            .navigationTitle("申請邀請碼")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("關閉") { dismiss() }
                }
            }
        }
    }

    private func submit() {
        guard !trimmedEmail.isEmpty else { return }
        isSubmitting = true
        error = nil
        Task {
            defer { isSubmitting = false }
            do {
                try await model.requestInvite(email: trimmedEmail, name: name, note: note)
                submitted = true
            } catch let apiError as APIError {
                error = apiError.message
            } catch {
                self.error = error.localizedDescription
            }
        }
    }
}
