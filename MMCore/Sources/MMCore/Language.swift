import Foundation

/// 畫面語言：繁體中文或英文（Alex 2026-11-27，上 App Store 前支援兩種語言）。
///
/// app 的畫面文字放在 app 的 String Catalog（Localizable.xcstrings）；MMCore 不帶資源檔，
/// 少數要給人看的文字（分類名稱、日期、錯誤訊息）用 `localized(_:_:)` 中英並列。
/// 函式可以傳入語言，測試才能固定語言，不受跑測試那台電腦的語言影響。
public enum AppLanguage: Sendable, Hashable {
    case traditionalChinese
    case english

    /// app 現在顯示的語言：跟著 app 實際選用的本地化（系統語言或「設定」裡單獨設定的 app 語言）。
    /// 不是中文的一律用英文。
    public static var current: AppLanguage {
        Bundle.main.preferredLocalizations.first?.hasPrefix("zh") == true ? .traditionalChinese : .english
    }

    /// 語音辨識用的語系。
    public var speechLocale: Locale {
        Locale(identifier: self == .traditionalChinese ? "zh-TW" : "en-US")
    }
}

/// 依語言選中文或英文。
func localized(_ chinese: String, _ english: String, _ language: AppLanguage = .current) -> String {
    language == .traditionalChinese ? chinese : english
}
