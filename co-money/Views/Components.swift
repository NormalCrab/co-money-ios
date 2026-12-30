import MMCore
import SwiftUI

/// 設計畫布上的顏色。
enum Palette {
    static let accent = Color(hex: 0xF34C27)
    static let accentSoft = Color(hex: 0xFFECE7)
    static let accentText = Color(hex: 0xAA1E02)
    static let teal = Color(hex: 0x1EA0B4)
    static let scheduled = Color(hex: 0xF59E0B)
    static let income = Color(hex: 0x00606D)
    static let warning = Color(hex: 0xC22908)
    static let divider = Color(hex: 0xF0EBE5)
    static let border = Color(hex: 0xE8E1D9)
    static let secondaryText = Color(hex: 0x7A736B)
}

extension Color {
    init(hex: UInt32) {
        self.init(red: Double((hex >> 16) & 0xFF) / 255,
                  green: Double((hex >> 8) & 0xFF) / 255,
                  blue: Double(hex & 0xFF) / 255)
    }
}

extension TransactionCategory {
    /// SF Symbols 的圖示。
    var symbol: String {
        switch self {
        case .food: "fork.knife"
        case .clothing: "tshirt"
        case .housing: "house"
        case .transport: "car"
        case .education: "graduationcap"
        case .entertainment: "gamecontroller"
        case .medical: "cross.case"
        case .other: "ellipsis"
        }
    }

    var tint: (background: Color, foreground: Color) {
        switch self {
        case .food: (Color(hex: 0xFFECE7), Color(hex: 0xC22908))
        case .transport: (Color(hex: 0xE5FAFD), Color(hex: 0x007C8D))
        case .housing: (Color(hex: 0xFFF3D6), Color(hex: 0x7A5200))
        case .entertainment: (Color(hex: 0xEFE9FB), Color(hex: 0x5B3FA6))
        default: (Color(hex: 0xF1EFEC), Color(hex: 0x5C5751))
        }
    }
}

struct CategoryIcon: View {
    let category: TransactionCategory

    var body: some View {
        Image(systemName: category.symbol)
            .font(.system(size: 15, weight: .medium))
            .foregroundStyle(category.tint.foreground)
            .frame(width: 36, height: 36)
            .background(category.tint.background, in: RoundedRectangle(cornerRadius: 10))
    }
}

/// tag 的色盤：用系統顏色，深色模式會自動調整。哪個 tag 用哪格由 `TagColors` 決定。
enum TagPalette {
    static let colors: [Color] = [.blue, .green, .purple, .pink, .orange, .teal, .indigo, .brown, .red, .yellow]
}

extension AppModel {
    /// tag 的顏色。這個月的 tag 一起分配，盡量不撞色；不在這個月的 tag 用它最想要的顏色。
    func tagColor(for key: UUID) -> Color {
        let count = TagPalette.colors.count
        let slot = TagColors.assign(tags.map(\.colorKey), count: count)[key]
            ?? TagColors.preferredSlot(for: key, count: count)
        return TagPalette.colors[slot]
    }
}

/// tag 的色點：首頁和交易分頁用它代替 tag 名稱；有顯示名稱的地方也放一個，讓人對得出顏色是哪個 tag。
struct TagDot: View {
    @Environment(AppModel.self) private var model
    let key: UUID
    var size: CGFloat = 8

    var body: some View {
        Circle().fill(model.tagColor(for: key)).frame(width: size, height: size)
    }
}

/// 頂部的細橫幅：離線時「離線中・資料更新於 10:42」（§4.5）；
/// 連得上但讀取失敗（例如伺服器 5xx）時顯示原因，提醒畫面上不是最新的資料。
struct OfflineBanner: View {
    @Environment(AppModel.self) private var model

    var body: some View {
        if model.isOffline {
            banner(symbol: "wifi.slash", text: text, color: Color(hex: 0x5C5751))
        } else if let error = model.loadError {
            banner(symbol: "exclamationmark.triangle", text: error, color: Palette.warning)
        }
    }

    private func banner(symbol: String, text: String, color: Color) -> some View {
        HStack(spacing: 6) {
            Image(systemName: symbol)
            Text(text)
        }
        .font(.footnote)
        .foregroundStyle(.white)
        .frame(maxWidth: .infinity)
        .padding(.vertical, 6)
        .background(color)
    }

    private var text: String {
        guard let updatedAt = model.updatedAt else { return String(localized: "離線中") }
        return String(localized: "離線中・資料更新於 \(DateText.time(updatedAt, in: model.timeZone))")
    }
}

/// 預算進度條：支援「已花費」、「預約花費」與「超出預算（基準線）」。
///
/// - 預算內：已花 = 青綠、預約 = 淺青綠。
/// - 超出預算：已超支 = 橘紅、預約超支 = 琥珀黃（每個非零區段保留最小寬度，避免金額懸殊時看不到）。
struct BudgetBar: View {
    let tag: Tag
    var scheduled: Money = .zero
    var height: CGFloat = 8

    var body: some View {
        let budget = max(0, tag.budgetAmount?.value ?? 0)
        let spent = max(0, tag.spent.value)
        let planned = max(0, scheduled.value)
        let total = spent + planned
        let scale = max(budget, total)

        GeometryReader { geometry in
            let width = geometry.size.width
            ZStack(alignment: .leading) {
                Capsule().fill(Palette.divider)
                if budget > 0, scale > 0 {
                    let widths = segmentWidths(
                        ratios: [
                            ratio(min(spent, budget), of: scale),
                            ratio(min(planned, max(0, budget - spent)), of: scale),
                            ratio(max(0, spent - budget), of: scale),
                            ratio(max(0, total - max(spent, budget)), of: scale),
                        ],
                        totalWidth: width,
                        minSegment: 8
                    )
                    let spentInW = widths[0]
                    let plannedInW = widths[1]
                    let spentOverW = widths[2]
                    let plannedOverW = widths[3]

                    HStack(spacing: 0) {
                        if spentInW > 0 {
                            Rectangle().fill(Palette.teal).frame(width: spentInW)
                        }
                        if plannedInW > 0 {
                            Rectangle().fill(Palette.teal.opacity(0.45)).frame(width: plannedInW)
                        }
                        if spentOverW > 0 {
                            Rectangle().fill(Palette.accent).frame(width: spentOverW)
                        }
                        if plannedOverW > 0 {
                            Rectangle().fill(Palette.scheduled).frame(width: plannedOverW)
                        }
                    }
                    .clipShape(Capsule())

                    if total > budget {
                        let markerX = spentInW + plannedInW
                        RoundedRectangle(cornerRadius: 1)
                            .fill(Color.primary.opacity(0.6))
                            .frame(width: 2, height: height + 4)
                            .offset(x: max(0, min(width - 2, markerX - 1)))
                    }
                }
            }
        }
        .frame(height: height)
    }

    private func ratio(_ value: Decimal, of total: Decimal) -> CGFloat {
        guard total > 0, value > 0 else { return 0 }
        return CGFloat(NSDecimalNumber(decimal: value / total).doubleValue)
    }

    /// 計算各區段寬度：任何非零區段至少保留 `minSegment` pt，多出的寬度從較寬的區段依比例扣除。
    private func segmentWidths(ratios: [CGFloat], totalWidth: CGFloat, minSegment: CGFloat) -> [CGFloat] {
        var widths = ratios.map { $0 * totalWidth }
        let nonZeroIndices = widths.indices.filter { widths[$0] > 0 }
        guard !nonZeroIndices.isEmpty else { return widths }
        let minW = min(minSegment, totalWidth / CGFloat(nonZeroIndices.count))

        var deficit: CGFloat = 0
        for i in nonZeroIndices where widths[i] < minW {
            deficit += minW - widths[i]
            widths[i] = minW
        }
        if deficit > 0 {
            let reducible = nonZeroIndices.filter { widths[$0] > minW }
            let available = reducible.reduce(CGFloat(0)) { $0 + (widths[$1] - minW) }
            if available > 0 {
                for i in reducible {
                    let share = (widths[i] - minW) / available
                    widths[i] -= min(widths[i] - minW, deficit * share)
                }
            }
        }
        return widths
    }
}

/// 常用的幣別。帳本沒設定某個幣別的匯率時，後端會拒絕外幣交易。
enum Currencies {
    static let common = ["TWD", "JPY", "USD", "EUR", "KRW", "HKD", "CNY", "THB"]

    /// 帳本幣別和匯率設定可以選的幣別。
    static let all = common + ["GBP", "AUD", "CAD", "NZD", "SGD", "MYR", "VND", "PHP", "IDR", "CHF"]

    /// 帳本的幣別排第一個，其他常用的接在後面。
    static func options(base: String) -> [String] {
        [base] + common.filter { $0 != base }
    }
}

/// 月份選單：首頁、交易、預算共用同一個月份，在任何一頁換了，其他頁也跟著換。
struct MonthMenu: View {
    @Environment(AppModel.self) private var model

    var body: some View {
        Menu {
            ForEach(model.monthOptions, id: \.self) { option in
                Button {
                    Task { await model.changeMonth(to: option) }
                } label: {
                    if option == model.month {
                        Label(option.label, systemImage: "checkmark")
                    } else {
                        Text(option.label)
                    }
                }
            }
        } label: {
            HStack(spacing: 4) {
                Text(model.month.label)
                Image(systemName: "chevron.down").font(.caption)
            }
        }
    }
}

/// 帳本切換：首頁標題旁邊的選單。
struct LedgerMenu: View {
    @Environment(AppModel.self) private var model

    var body: some View {
        if model.ledgers.count > 1 {
            menu
        } else {
            // 只有一個帳本時不用切換，只顯示類型名稱。
            Text(model.selectedLedger.map(model.ledgerTitle) ?? String(localized: "帳本")).font(.headline)
        }
    }

    private var menu: some View {
        Menu {
            ForEach(model.ledgers) { ledger in
                Button {
                    Task { await model.selectLedger(ledger.id) }
                } label: {
                    if ledger.id == model.selectedLedger?.id {
                        Label(model.ledgerTitle(ledger), systemImage: "checkmark")
                    } else {
                        Text(model.ledgerTitle(ledger))
                    }
                }
            }
        } label: {
            HStack(spacing: 4) {
                Text(model.selectedLedger.map(model.ledgerTitle) ?? String(localized: "帳本")).font(.headline)
                Image(systemName: "chevron.down").font(.caption)
            }
            .foregroundStyle(.primary)
        }
    }
}

extension Money {
    /// 從數字鍵盤輸入的文字建立。小數點跟著地區設定（有些地區是逗號）；
    /// `Money(string:)` 會把逗號當千分位，不先換掉的話 "12,5" 會變成 125。
    init?(userInput text: String) {
        let normalized = Locale.current.decimalSeparator == ","
            ? text.replacingOccurrences(of: ",", with: ".") : text
        self.init(string: normalized)
    }

    /// 支出顯示為正數、收入加負號（和網頁一致：金額代表「花掉」多少）。
    func signed(for type: TransactionType) -> String {
        type == .income ? "−" + display : display
    }
}

extension View {
    /// 卡片樣式：白底、圓角、細框。
    func card() -> some View {
        padding(16)
            .background(Color(.systemBackground), in: RoundedRectangle(cornerRadius: 16))
            .overlay(RoundedRectangle(cornerRadius: 16).stroke(Palette.border, lineWidth: 1))
    }
}
