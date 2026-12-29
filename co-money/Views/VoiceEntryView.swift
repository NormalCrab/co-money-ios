import MMCore
import SwiftUI

/// 語音記帳（設計畫布「Voice」，ios-design §1.1）。
///
/// 按住說話，放開就送出解析（不用再按「送出」；Alex 2026-11-20）；往上滑取消。
/// 辨識錯的字在確認頁修改，確認頁也可以掛 tag。
/// 不方便說話、或要貼上一段文字（銀行簡訊、分帳訊息）時可以改用打字，一句話可以寫好幾筆。
struct VoiceEntryView: View {
    @Environment(AppModel.self) private var model
    @Environment(\.dismiss) private var dismiss
    @Environment(\.scenePhase) private var scenePhase

    @State private var recorder = VoiceRecorder()
    @State private var text = ""
    @State private var audioName: String?
    @State private var upload: ParseJobUpload?
    @State private var permissionDenied = false
    @State private var cancelling = false
    @State private var capturedAt = Date()
    /// 手指正按在麥克風上。錄音自動停在 60 秒時手指通常還沒放開，
    /// 不能因為手指又動了一下就重新開始錄。
    @State private var pressing = false
    /// 沒送出時的說明，例如沒聽到內容、按得太短。
    @State private var hint: String?
    /// 改用打字（取代原本首頁的「文字」入口）。
    @State private var typing = false
    @FocusState private var typingFocused: Bool

    /// 按不到這麼久當作誤觸，不送出。
    private static let minimumDuration: TimeInterval = 0.6

    var body: some View {
        NavigationStack {
            Group {
                if let upload {
                    ParseProgress(upload: upload)
                } else if typing {
                    typingForm
                } else {
                    recording
                }
            }
            .navigationTitle(typing ? "打字記帳" : "語音記帳")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("取消") {
                        recorder.cancel()
                        dismiss()
                    }
                }
                if upload == nil && typing {
                    ToolbarItem(placement: .confirmationAction) {
                        Button("送出", action: submitTyping).bold()
                            .disabled(text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
                    }
                }
            }
            .task {
                permissionDenied = !(await recorder.requestPermission())
            }
            .onChange(of: recorder.transcript) { _, transcript in text = transcript }
            // 辨識的最後結果好了：直接送出（放開、錄滿 60 秒、切到別的 app 都會走到這裡）。
            .onChange(of: recorder.state) { _, state in
                if state == .finished { submitVoice() }
            }
            .onChange(of: scenePhase) { _, phase in
                // 錄音中切到別的 app：停下來，錄到的內容照樣送出。
                if phase != .active, recorder.state == .recording { recorder.stop() }
            }
            .onDisappear {
                // 下滑關掉 sheet：沒送出的錄音檔不能留在手機裡。
                if upload == nil { recorder.cancel() }
            }
        }
    }

    private var recording: some View {
        VStack(spacing: 20) {
            Text(recorder.isOnDevice ? "在手機上辨識・不需要網路" : "使用 Apple 的線上辨識")
                .font(.footnote)
                .foregroundStyle(.secondary)
            Text("記到：\(model.selectedLedger?.displayName ?? "")").font(.subheadline)

            Text(recorder.transcript.isEmpty ? String(localized: "按住下面的按鈕說話，例如「晚餐牛肉麵 180」") : recorder.transcript)
                .font(.title3)
                .multilineTextAlignment(.center)
                .padding(.horizontal)
                .frame(minHeight: 80)

            Spacer()

            if recorder.state == .recording {
                waveform
                Text(String(format: "%d:%02d / 1:00", Int(recorder.elapsed) / 60, Int(recorder.elapsed) % 60))
                    .font(.footnote.monospacedDigit())
                    .foregroundStyle(.secondary)
            }
            if recorder.state == .finishing {
                HStack(spacing: 8) {
                    ProgressView()
                    Text("辨識中…").foregroundStyle(.secondary)
                }
            }
            if case .failed(let message) = recorder.state {
                Text(message).foregroundStyle(Palette.warning)
            }
            if let hint, recorder.state != .recording {
                Text(hint).font(.footnote).foregroundStyle(Palette.warning)
                    .multilineTextAlignment(.center).padding(.horizontal)
            }
            if permissionDenied {
                Text("需要麥克風和語音辨識的權限，請到「設定」開啟，或改用打字。")
                    .font(.footnote)
                    .foregroundStyle(Palette.warning)
                Button("開啟設定") {
                    if let url = URL(string: UIApplication.openSettingsURLString) { UIApplication.shared.open(url) }
                }
                .font(.footnote)
            }

            micButton
            Text(recorder.state == .recording ? (cancelling ? "放開取消" : "放開送出・往上滑取消") : "按住說話，放開就送出")
                .font(.footnote)
                .foregroundStyle(cancelling ? Palette.warning : .secondary)

            if recorder.state != .recording && recorder.state != .finishing {
                Button(action: switchToTyping) {
                    Label("改用打字", systemImage: "keyboard")
                        .font(.subheadline.weight(.medium))
                }
                .buttonStyle(.bordered)
                .tint(Palette.accent)
            }
        }
        .padding(.vertical, 24)
    }

    private var typingForm: some View {
        Form {
            Section {
                TextField("午餐便當 120，晚上全聯買菜 1280 刷卡", text: $text, axis: .vertical)
                    .lineLimit(3...8)
                    .focused($typingFocused)
            } header: {
                Text("用一句話描述，可以一次寫好幾筆")
            } footer: {
                Text("也可以貼上銀行簡訊或分帳訊息。記到：\(model.selectedLedger?.displayName ?? "")")
            }
            Section {
                Button { typing = false } label: {
                    Label("改用語音", systemImage: "mic")
                }
                .disabled(permissionDenied)
            }
        }
        .onAppear { typingFocused = true }
    }

    /// 改成打字：剛錄的辨識文字留著繼續改，錄音檔不需要了（打字送出不附音檔）。
    private func switchToTyping() {
        recorder.cancel()
        discardRecording()
        hint = nil
        typing = true
    }

    private var waveform: some View {
        HStack(alignment: .center, spacing: 3) {
            ForEach(Array(recorder.levels.enumerated()), id: \.offset) { _, level in
                Capsule().fill(Palette.accent).frame(width: 3, height: max(4, CGFloat(level) * 60))
            }
        }
        .frame(height: 64)
    }

    private var micButton: some View {
        Circle()
            .fill(recorder.state == .recording ? Palette.accent : Palette.accentSoft)
            .frame(width: 88, height: 88)
            .overlay(Image(systemName: "mic.fill").font(.title)
                .foregroundStyle(recorder.state == .recording ? .white : Palette.accentText))
            .scaleEffect(recorder.state == .recording ? 1.1 : 1)
            .animation(.spring(duration: 0.2), value: recorder.state)
            .gesture(
                DragGesture(minimumDistance: 0)
                    .onChanged { value in
                        if !pressing {
                            pressing = true
                            if recorder.state != .recording && recorder.state != .finishing && !permissionDenied {
                                discardRecording()  // 重錄：舊的檔案不再需要
                                hint = nil
                                let file = model.newAttachmentURL(extension: "m4a")
                                audioName = file.name
                                capturedAt = Date()
                                recorder.start(saveTo: file.url)
                            }
                        }
                        cancelling = value.translation.height < -80
                    }
                    .onEnded { _ in
                        pressing = false
                        if cancelling {
                            recorder.cancel()
                            discardRecording()
                        } else if recorder.state == .recording,
                                  Date().timeIntervalSince(capturedAt) < Self.minimumDuration {
                            recorder.cancel()
                            discardRecording()
                            hint = String(localized: "按住按鈕說話，說完再放開。")
                        } else {
                            recorder.stop()  // 等辨識完會自動送出
                        }
                        cancelling = false
                    }
            )
            .disabled(permissionDenied || recorder.state == .finishing)
    }

    private func discardRecording() {
        if let audioName {
            try? FileManager.default.removeItem(at: model.attachments.appendingPathComponent(audioName))
        }
        audioName = nil
    }

    /// 放開後辨識完成：有文字就送出解析，沒有就請使用者再說一次或改用打字（後端只看文字，不處理音檔）。
    private func submitVoice() {
        guard upload == nil, let ledger = model.selectedLedger else { return }
        let trimmed = recorder.transcript.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else {
            discardRecording()
            hint = recorder.isOnDevice ? String(localized: "沒有聽到內容，請再按住說一次。") : String(localized: "沒有辨識出文字（線上辨識需要網路），請再說一次或改用打字。")
            return
        }
        upload = ParseJobUpload(ledgerId: ledger.id, source: .voice, text: trimmed,
                                capturedAt: capturedAt, audioFile: audioName)
    }

    private func submitTyping() {
        guard let ledger = model.selectedLedger else { return }
        let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
        upload = ParseJobUpload(ledgerId: ledger.id, source: .manual, text: trimmed, capturedAt: Date())
    }
}
