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
    @State private var showRegister = false
    @State private var showRequestInvite = false
    @State private var requireInviteCode = false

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
                if !isRelogin {
                    Section {
                        Button {
                            showRegister = true
                        } label: {
                            HStack {
                                Spacer()
                                Text("建立新帳號")
                                Spacer()
                            }
                        }
                        if requireInviteCode {
                            Button {
                                showRequestInvite = true
                            } label: {
                                HStack {
                                    Spacer()
                                    Text("申請搶先體驗邀請碼")
                                        .font(.subheadline)
                                    Spacer()
                                }
                            }
                        }
                    } footer: {
                        HStack(spacing: 16) {
                            Link("服務條款", destination: AppModel.termsURL)
                            Link("隱私權政策", destination: AppModel.privacyURL)
                        }
                        .font(.footnote)
                        .padding(.top, 4)
                    }
                }
            }
            .navigationTitle(isRelogin ? "重新登入" : "家庭記帳")
        }
        .sheet(isPresented: $showRegister) {
            RegisterView(initialRequireInviteCode: requireInviteCode)
        }
        .sheet(isPresented: $showRequestInvite) {
            RequestInviteSheet()
        }
        .onAppear {
            if isRelogin { username = model.username }
        }
        .task {
            guard !isRelogin else { return }
            if let config = try? await model.authConfig() {
                requireInviteCode = config.requireInviteCode
            }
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
