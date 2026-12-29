import MMCore
import SwiftUI

/// 預算（設計畫布「Budgets」）：期限和選定月份重疊的 tag（§12：看期限，不看封存，過去的月份也看得到）。
/// 新增、修改、設結束日都在手機上做（N6、N7）。點一個 tag 進明細頁看它的交易，修改在明細頁右上角。
struct BudgetsView: View {
    @Environment(AppModel.self) private var model
    @State private var creatingOnce = false
    @State private var creatingPeriodic = false

    var body: some View {
        NavigationStack {
            VStack(spacing: 0) {
                OfflineBanner()
                List {
                    Section {
                        ForEach(model.monthTags) { tag in
                            NavigationLink { TagDetailView(tag: tag) } label: {
                                BudgetRow(tag: tag, scheduled: model.scheduledAmount(for: tag))
                            }
                        }
                        if model.monthTags.isEmpty {
                            Text("這個月沒有預算，按右上角的「＋」新增。").foregroundStyle(.secondary)
                        }
                    } footer: {
                        Text("一筆交易可以屬於多個 tag，各 tag 的花費不能相加。")
                    }

                    Section {
                        NavigationLink("週期預算") { TagRulesView() }
                    } footer: {
                        Text("週期預算會依頻率每一期自動產生一個預算，例如每月的伙食費。")
                    }
                }
                .refreshable { await model.refreshLedgerData() }
            }
            .navigationTitle("預算")
            .toolbar {
                ToolbarItem(placement: .topBarLeading) { MonthMenu() }
                ToolbarItem(placement: .topBarTrailing) {
                    Menu {
                        Button("新增預算", systemImage: "plus") { creatingOnce = true }
                        Button("新增週期預算", systemImage: "arrow.triangle.2.circlepath") { creatingPeriodic = true }
                    } label: {
                        Image(systemName: "plus")
                    }
                }
            }
            .sheet(isPresented: $creatingOnce) {
                BudgetEditor()
            }
            .sheet(isPresented: $creatingPeriodic) {
                TagRuleEditor()
            }
        }
    }
}

struct BudgetRow: View {
    let tag: Tag
    var scheduled: Money = .zero

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack {
                TagDot(key: tag.colorKey, size: 10)
                Text(tag.name).font(.headline)
                if tag.isEnded == true {
                    Text("已結束").font(.caption2)
                        .padding(.horizontal, 6).padding(.vertical, 2)
                        .background(Color(.tertiarySystemFill), in: Capsule())
                        .foregroundStyle(.secondary)
                }
                Spacer()
                Text(period).font(.caption).foregroundStyle(.secondary)
            }
            if let budget = tag.budgetAmount {
                BudgetBar(tag: tag, scheduled: scheduled)
                let spentOver = tag.spent.value - budget.value
                let projectedOver = tag.spent.value + scheduled.value - budget.value
                HStack {
                    Text("花了 \(tag.spent.display) / \(budget.display)")
                        .font(.subheadline.monospacedDigit())
                    Spacer()
                    if spentOver > 0 {
                        Text("超支 \(Money(spentOver).display)")
                            .font(.subheadline.monospacedDigit())
                            .foregroundStyle(Palette.warning)
                    } else if let remaining = tag.remaining {
                        Text("還剩 \(remaining.display)")
                            .font(.subheadline.monospacedDigit())
                            .foregroundStyle((tag.progress ?? 0) >= 0.9 ? Palette.warning : Palette.income)
                    }
                }
                if scheduled.value > 0 {
                    HStack(spacing: 6) {
                        Circle()
                            .fill(projectedOver > 0 ? Palette.accent.opacity(0.45) : Palette.teal.opacity(0.45))
                            .frame(width: 6, height: 6)
                        Text("預約 \(scheduled.display)")
                            .font(.caption.monospacedDigit())
                            .foregroundStyle(.secondary)
                        Spacer()
                        if projectedOver > 0 {
                            Text(spentOver > 0
                                 ? "預計共超 \(Money(projectedOver).display)"
                                 : "預計超支 \(Money(projectedOver).display)")
                                .font(.caption.monospacedDigit())
                                .foregroundStyle(Palette.warning)
                        } else {
                            Text("預計剩餘 \(Money(-projectedOver).display)")
                                .font(.caption.monospacedDigit())
                                .foregroundStyle(.secondary)
                        }
                    }
                }
            } else {
                HStack {
                    Text("花了 \(tag.spent.display)").font(.subheadline.monospacedDigit())
                    if scheduled.value > 0 {
                        Text("· 預約 \(scheduled.display)")
                            .font(.caption.monospacedDigit())
                            .foregroundStyle(.secondary)
                    }
                }
            }
        }
        .padding(.vertical, 4)
    }

    /// 「10/1 ~ 10/31」；一次性 tag：「一次性」「一次性・~ 11/27」。
    private var period: String {
        let range = DateText.period(start: tag.periodStart, end: tag.periodEnd)
        if tag.isPeriodic { return range ?? "" }
        return range.map { String(localized: "一次性・\($0)") } ?? String(localized: "一次性")
    }
}
