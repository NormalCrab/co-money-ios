import MMCore
import SwiftUI
import UIKit

/// 永久刪除帳號（Apple App Store 5.1.1(v) 合規）。
struct DeleteAccountView: View {
    @Environment(AppModel.self) private var model

    @State private var password = ""
    @State private var isSubmitting = false
    @State private var error: String?
    @State private var confirmDelete = false

    var body: some View {
        Form {
            Section {
                VStack(alignment: .leading, spacing: 8) {
                    Label("這個動作無法復原", systemImage: "exclamationmark.triangle.fill")
                        .font(.headline)
                        .foregroundStyle(Palette.warning)
                    Text("刪除帳號後，你的個人帳號、登入資料與個人帳本資料將會被永久刪除。如果你仍是含有其他成員的家庭帳本擁有者，請先轉移擁有權或移除其他成員。")
                        .font(.callout)
                        .foregroundStyle(.secondary)
                    if model.hasUnsentData {
                        Text("目前還有 \(model.outboxItems.count) 筆未上傳的資料，刪除帳號時也會一併清除。")
                            .font(.footnote)
                            .foregroundStyle(Palette.warning)
                    }
                }
                .padding(.vertical, 4)
            }

            Section {
                SecureField("請輸入目前密碼以確認", text: $password)
                    .textContentType(.password)
            } header: {
                Text("身分驗證")
            }

            if let error {
                Section {
                    Text(error).foregroundStyle(Palette.warning)
                }
            }

            Section {
                Button(role: .destructive) {
                    confirmDelete = true
                } label: {
                    HStack {
                        Spacer()
                        if isSubmitting {
                            ProgressView()
                        } else {
                            Text("永久刪除帳號").bold()
                        }
                        Spacer()
                    }
                }
                .disabled(password.isEmpty || isSubmitting || model.isOffline)
            } footer: {
                if model.isOffline {
                    Text("刪除帳號需要連線。").foregroundStyle(Palette.warning)
                }
            }
        }
        .navigationTitle("刪除帳號")
        .navigationBarTitleDisplayMode(.inline)
        .confirmationDialog("確定要永久刪除帳號嗎？此動作無法復原。", isPresented: $confirmDelete, titleVisibility: .visible) {
            Button("永久刪除帳號", role: .destructive) { submit() }
        }
    }

    private func submit() {
        guard !password.isEmpty else { return }
        isSubmitting = true
        error = nil
        Task {
            defer { isSubmitting = false }
            do {
                try await model.deleteAccount(password: password)
            } catch let apiError as APIError {
                error = apiError.message
            } catch {
                self.error = error.localizedDescription
            }
        }
    }
}

/// 匯出個人資料 JSON，並呼叫系統 Share Sheet 儲存或分享。
struct ExportDataView: View {
    @Environment(AppModel.self) private var model

    @State private var isExporting = false
    @State private var exportedFile: ExportedFile?
    @State private var error: String?

    var body: some View {
        Form {
            Section {
                Text("會以 JSON 格式匯出你的完整個人資料，包含帳號資訊、帳本、交易明細、預算標籤、固定收支規則、邀請與回報紀錄。")
                    .font(.callout)
                    .foregroundStyle(.secondary)
            }

            if let error {
                Section {
                    Text(error).foregroundStyle(Palette.warning)
                }
            }

            Section {
                Button {
                    export()
                } label: {
                    HStack {
                        Spacer()
                        if isExporting {
                            ProgressView()
                        } else {
                            Label("匯出我的資料", systemImage: "square.and.arrow.up").bold()
                        }
                        Spacer()
                    }
                }
                .disabled(isExporting || model.isOffline)
            } footer: {
                if model.isOffline {
                    Text("匯出資料需要連線。").foregroundStyle(Palette.warning)
                }
            }
        }
        .navigationTitle("匯出我的資料")
        .navigationBarTitleDisplayMode(.inline)
        .sheet(item: $exportedFile, onDismiss: {
            if let url = exportedFile?.url {
                try? FileManager.default.removeItem(at: url)
            }
        }) { file in
            ActivityShareSheet(items: [file.url])
        }
    }

    private func export() {
        isExporting = true
        error = nil
        Task {
            defer { isExporting = false }
            do {
                let url = try await model.exportAccountData()
                exportedFile = ExportedFile(url: url)
            } catch let apiError as APIError {
                error = apiError.message
            } catch {
                self.error = error.localizedDescription
            }
        }
    }
}

private struct ExportedFile: Identifiable {
    let id = UUID()
    let url: URL
}

/// 包裝 UIKit 原生 Share Sheet。
private struct ActivityShareSheet: UIViewControllerRepresentable {
    let items: [Any]

    func makeUIViewController(context: Context) -> UIActivityViewController {
        UIActivityViewController(activityItems: items, applicationActivities: nil)
    }

    func updateUIViewController(_ controller: UIActivityViewController, context: Context) {}
}

/// 問題回報（Feedback）：送出時自動附上 client UUID、最近一次錯誤的 X-Request-ID 與簡要錯誤 log。
struct FeedbackView: View {
    @Environment(AppModel.self) private var model
    @Environment(\.dismiss) private var dismiss

    @State private var message = ""
    @State private var reportId = UUID()
    @State private var isSubmitting = false
    @State private var error: String?
    @State private var submitted = false

    private static let maxLength = 5000

    private var trimmed: String { message.trimmingCharacters(in: .whitespacesAndNewlines) }

    var body: some View {
        Form {
            if submitted {
                Section {
                    VStack(alignment: .leading, spacing: 8) {
                        Label("已收到你的回報，謝謝！", systemImage: "checkmark.circle.fill")
                            .font(.headline)
                            .foregroundStyle(Palette.income)
                        Text("我們會盡快查看並持續改進。")
                            .font(.callout)
                            .foregroundStyle(.secondary)
                    }
                    .padding(.vertical, 4)
                }
                Section {
                    Button("再回報一則") {
                        message = ""
                        reportId = UUID()
                        error = nil
                        submitted = false
                    }
                    Button("返回") { dismiss() }
                }
            } else {
                Section {
                    TextField("請描述你遇到的問題或建議…", text: $message, axis: .vertical)
                        .lineLimit(5...12)
                        .onChange(of: message) { _, value in
                            if value.count > Self.maxLength {
                                message = String(value.prefix(Self.maxLength))
                            }
                        }
                } header: {
                    Text("問題或建議")
                } footer: {
                    VStack(alignment: .leading, spacing: 4) {
                        if let reqId = model.diagnostics.lastErrorRequestId {
                            Text("送出時會自動附上最近一次錯誤的追蹤編號（\(reqId)）與簡要錯誤紀錄，協助我們排查問題。")
                        } else {
                            Text("送出時會一併附上 App 版本資訊，不含你的記帳內容。")
                        }
                    }
                }

                if let error {
                    Section {
                        Text(error).foregroundStyle(Palette.warning)
                    }
                }

                Section {
                    Button {
                        submit()
                    } label: {
                        HStack {
                            Spacer()
                            if isSubmitting { ProgressView() } else { Text("送出回報").bold() }
                            Spacer()
                        }
                    }
                    .disabled(trimmed.isEmpty || isSubmitting || model.isOffline)
                } footer: {
                    if model.isOffline {
                        Text("送出回報需要連線。").foregroundStyle(Palette.warning)
                    }
                }
            }
        }
        .navigationTitle("回報問題")
        .navigationBarTitleDisplayMode(.inline)
    }

    private func submit() {
        guard !trimmed.isEmpty else { return }
        isSubmitting = true
        error = nil
        Task {
            defer { isSubmitting = false }
            do {
                _ = try await model.submitFeedback(id: reportId, message: trimmed)
                submitted = true
            } catch let apiError as APIError {
                error = apiError.message
                if apiError.code == "id_already_in_use" {
                    reportId = UUID()
                }
            } catch {
                self.error = error.localizedDescription
            }
        }
    }
}

/// 第三方 AI 解析同意視窗（Apple 5.1.2(i) / 個資法合規）。
struct AIConsentSheet: View {
    @Environment(AppModel.self) private var model
    @Environment(\.dismiss) private var dismiss

    let onAgreed: () -> Void

    @State private var isSaving = false
    @State private var error: String?

    var body: some View {
        NavigationStack {
            VStack(alignment: .leading, spacing: 16) {
                Image(systemName: "sparkles")
                    .font(.largeTitle)
                    .foregroundStyle(Palette.accent)
                    .padding(.top, 8)

                Text("使用第三方 AI 協助解析記帳")
                    .font(.title3.bold())

                Text("當你使用語音、文字或拍收據記帳時，辨識出的記帳文字會傳送至第三方 AI 服務（Anthropic Claude）進行解析，以自動整理品項、金額與分類。")
                    .font(.body)
                    .foregroundStyle(.secondary)

                Text("你隨時可以在「我 → AI 解析記帳」關閉此功能；不同意仍可正常使用手動「記一筆」。")
                    .font(.callout)
                    .foregroundStyle(.secondary)

                Link(destination: AppModel.privacyURL) {
                    Label("查看隱私權政策", systemImage: "arrow.up.forward")
                        .font(.footnote)
                }

                if let error {
                    Text(error)
                        .font(.footnote)
                        .foregroundStyle(Palette.warning)
                }

                Spacer()

                Button {
                    agree()
                } label: {
                    HStack {
                        Spacer()
                        if isSaving { ProgressView().tint(.white) } else { Text("同意並繼續").bold() }
                        Spacer()
                    }
                    .frame(minHeight: 44)
                }
                .buttonStyle(.borderedProminent)
                .disabled(isSaving || model.isOffline)

                if model.isOffline {
                    Text("啟用 AI 解析同意需要連線。").font(.caption).foregroundStyle(Palette.warning)
                        .frame(maxWidth: .infinity)
                }

                Button("先不要") { dismiss() }
                    .frame(maxWidth: .infinity, minHeight: 36)
            }
            .padding(24)
            .navigationTitle("AI 解析同意")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("取消") { dismiss() }
                }
            }
        }
    }

    private func agree() {
        isSaving = true
        error = nil
        Task {
            defer { isSaving = false }
            do {
                try await model.updateAIConsent(true)
                dismiss()
                onAgreed()
            } catch let apiError as APIError {
                error = apiError.message
            } catch {
                self.error = error.localizedDescription
            }
        }
    }
}

/// 記完第一筆帳後的通知權限軟詢問（Pre-permission），避免冷啟動直彈被拒絕。
struct ReminderPromptSheet: View {
    @Environment(AppModel.self) private var model
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        NavigationStack {
            VStack(alignment: .leading, spacing: 16) {
                Image(systemName: "bell.badge.fill")
                    .font(.largeTitle)
                    .foregroundStyle(Palette.accent)
                    .padding(.top, 8)

                Text("怕忘記記帳嗎？")
                    .font(.title3.bold())

                Text("開啟每日記帳提醒，長按通知就能直接語音記帳或拍收據，10 秒搞定——絕不發送任何廣告。")
                    .font(.body)
                    .foregroundStyle(.secondary)

                Text("之後隨時可以在「我 → 提醒」調整或關閉。")
                    .font(.callout)
                    .foregroundStyle(.secondary)

                Spacer()

                Button {
                    Task {
                        await model.requestReminderPermission()
                        dismiss()
                    }
                } label: {
                    Text("開啟記帳提醒")
                        .bold()
                        .frame(maxWidth: .infinity, minHeight: 44)
                }
                .buttonStyle(.borderedProminent)

                Button("先不要") {
                    model.dismissReminderPrompt()
                    dismiss()
                }
                .frame(maxWidth: .infinity, minHeight: 36)
            }
            .padding(24)
            .navigationTitle("記帳提醒")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("關閉") {
                        model.dismissReminderPrompt()
                        dismiss()
                    }
                }
            }
        }
    }
}
