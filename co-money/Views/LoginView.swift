import MMCore
import SwiftUI

struct LoginView: View {
    @Environment(AppModel.self) private var model
    /// refresh token 失效、但還有待上傳資料時的重新登入（§3.3）。
    var isRelogin = false

    @State private var username = ""
    @State private var password = ""
    @State private var error: String?
    @State private var isSubmitting = false

    var body: some View {
        NavigationStack {
            Form {
                if isRelogin {
                    Section {
                        Text("登入已過期。還沒上傳的資料都還在，重新登入後會繼續送出。")
                            .font(.callout)
                    }
                }
                Section {
                    TextField("帳號", text: $username)
                        .textContentType(.username)
                        .textInputAutocapitalization(.never)
                        .autocorrectionDisabled()
                    SecureField("密碼", text: $password)
                        .textContentType(.password)
                        .onSubmit(submit)
                }
                if let error {
                    Section { Text(error).foregroundStyle(Palette.warning) }
                }
                Section {
                    Button(action: submit) {
                        HStack {
                            Spacer()
                            if isSubmitting { ProgressView() } else { Text("登入").bold() }
                            Spacer()
                        }
                    }
                    .disabled(username.isEmpty || password.isEmpty || isSubmitting)
                }
                Section {
                    Text("目前採邀請制開放。有邀請碼的話，請先到網頁版註冊帳號。")
                        .font(.footnote)
                        .foregroundStyle(.secondary)
                    HStack(spacing: 16) {
                        Link("服務條款", destination: AppModel.termsURL)
                        Link("隱私權政策", destination: AppModel.privacyURL)
                    }
                    .font(.footnote)
                }
            }
            .navigationTitle(isRelogin ? "重新登入" : "家庭記帳")
        }
        .onAppear {
            if isRelogin { username = model.username }
        }
    }

    private func submit() {
        guard !username.isEmpty, !password.isEmpty else { return }
        isSubmitting = true
        error = nil
        Task {
            defer { isSubmitting = false }
            do {
                try await model.login(username: username, password: password)
            } catch let apiError as APIError {
                error = apiError.message
            } catch {
                self.error = error.localizedDescription
            }
        }
    }
}
