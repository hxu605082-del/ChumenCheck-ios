import SwiftUI
import SwiftData

@MainActor
struct StatsView: View {
    @Environment(\.modelContext) private var modelContext
    @Query(sort: \CheckRecord.finishedAt, order: .reverse) private var records: [CheckRecord]

    @State private var showingClearConfirmation = false
    @State private var alertMessage: String?

    private var ranking: [(name: String, count: Int)] {
        StatsCalculator.ranking(from: records)
    }

    private var errorBinding: Binding<Bool> {
        Binding(
            get: { alertMessage != nil },
            set: { newValue in if !newValue { alertMessage = nil } }
        )
    }

    var body: some View {
        NavigationStack {
            ScrollView {
                VStack(spacing: 0) {
                    rankingSection
                    Divider()
                        .overlay(Theme.hairline)
                    historySection
                }
                .background(Theme.surface)
                .clipShape(RoundedRectangle(cornerRadius: Theme.cardRadius, style: .continuous))
                .padding(.horizontal, 16)
                .padding(.top, 4)
                .padding(.bottom, 28)
            }
            .background(Theme.pageBackground.ignoresSafeArea())
            .navigationTitle("核对记录")
            .navigationBarTitleDisplayMode(.large)
            .toolbar {
                ToolbarItem(placement: .topBarTrailing) {
                    Button("清空", role: .destructive) {
                        showingClearConfirmation = true
                    }
                    .disabled(records.isEmpty)
                }
            }
            .confirmationDialog(
                "清空所有核对记录？",
                isPresented: $showingClearConfirmation,
                titleVisibility: .visible
            ) {
                Button("清空全部记录", role: .destructive) {
                    clearHistory()
                }
                Button("取消", role: .cancel) {}
            } message: {
                Text("只删除核对历史和未勾选统计，不会删除清单物品和出门地点。清空后无法恢复。")
            }
            .alert("提示", isPresented: errorBinding) {
                Button("好", role: .cancel) {}
            } message: {
                Text(alertMessage ?? "")
            }
        }
    }

    private var rankingSection: some View {
        VStack(alignment: .leading, spacing: 4) {
            Text("最常没勾选")
                .font(.title3.weight(.semibold))
                .foregroundStyle(Theme.ink)
            Text("次数越多，下次提醒排得越靠前。")
                .font(.footnote)
                .foregroundStyle(Theme.inkSecondary)
                .fixedSize(horizontal: false, vertical: true)

            if records.isEmpty {
                statsEmptyState(
                    symbol: "tray",
                    title: "还没有核对记录",
                    detail: "核对结束时仍未勾选的物品会计次。没勾选只表示未确认，不代表漏带。"
                )
            } else if ranking.isEmpty {
                statsEmptyState(
                    symbol: "checkmark.circle",
                    title: "目前没有未勾选记录",
                    detail: "已完成的核对里，每件都确认带上了。"
                )
            } else {
                VStack(spacing: 0) {
                    ForEach(Array(ranking.enumerated()), id: \.element.name) { index, entry in
                        HStack(spacing: 12) {
                            Text("\(index + 1)")
                                .font(.footnote.monospacedDigit().weight(.semibold))
                                .foregroundStyle(index == 0 ? Theme.ink : Theme.inkSecondary)
                                .frame(width: 20, alignment: .leading)
                            Text(entry.name)
                                .font(.body.weight(.semibold))
                                .foregroundStyle(Theme.ink)
                            Spacer(minLength: 8)
                            Text("\(entry.count) 次")
                                .font(.subheadline.monospacedDigit().weight(.medium))
                                .foregroundStyle(Theme.inkSecondary)
                        }
                        .frame(minHeight: 44)
                        .accessibilityElement(children: .ignore)
                        .accessibilityLabel("第 \(index + 1) 名，\(entry.name)，没勾选 \(entry.count) 次")

                        if index < ranking.count - 1 {
                            Divider()
                                .overlay(Theme.hairline)
                        }
                    }
                }
                .padding(.top, 8)

                Text("只统计未确认，不代表实际漏带；回复“都带了”会更新该次。")
                    .font(.footnote)
                    .foregroundStyle(Theme.inkSecondary)
                    .fixedSize(horizontal: false, vertical: true)
                    .padding(.top, 10)
            }
        }
        .padding(16)
    }

    private var historySection: some View {
        VStack(alignment: .leading, spacing: 4) {
            HStack(alignment: .firstTextBaseline) {
                Text("最近核对")
                    .font(.title3.weight(.semibold))
                    .foregroundStyle(Theme.ink)
                Spacer()
                Text("\(records.count) 次")
                    .font(.footnote.monospacedDigit())
                    .foregroundStyle(Theme.inkSecondary)
            }

            if records.isEmpty {
                statsEmptyState(
                    symbol: "clock",
                    title: "暂无历史",
                    detail: "每次核对的时间、触发方式与结果只保存在本机。"
                )
            } else {
                let shown = Array(records.prefix(20))
                VStack(spacing: 0) {
                    ForEach(Array(shown.enumerated()), id: \.element.id) { index, record in
                        HistoryRow(record: record)
                        if index < shown.count - 1 {
                            Divider()
                                .overlay(Theme.hairline)
                        }
                    }
                }
                .padding(.top, 4)

                if records.count > 20 {
                    Text("只显示最近 20 次；排行使用全部 \(records.count) 条本地记录。")
                        .font(.footnote)
                        .foregroundStyle(Theme.inkSecondary)
                        .fixedSize(horizontal: false, vertical: true)
                        .padding(.top, 6)
                }
            }
        }
        .padding(16)
    }

    private func statsEmptyState(symbol: String, title: String, detail: String) -> some View {
        VStack(spacing: 6) {
            Image(systemName: symbol)
                .font(.system(size: 20, weight: .medium))
                .foregroundStyle(Theme.inkSecondary)
                .accessibilityHidden(true)
            Text(title)
                .font(.subheadline.weight(.semibold))
                .foregroundStyle(Theme.ink)
            Text(detail)
                .font(.footnote)
                .foregroundStyle(Theme.inkSecondary)
                .multilineTextAlignment(.center)
                .fixedSize(horizontal: false, vertical: true)
        }
        .frame(maxWidth: .infinity)
        .padding(.vertical, 16)
    }

    private func clearHistory() {
        for record in records {
            modelContext.delete(record)
        }
        do {
            try modelContext.save()
        } catch {
            modelContext.rollback()
            alertMessage = "清空失败：\(error.localizedDescription)"
        }
    }
}

private struct HistoryRow: View {
    let record: CheckRecord

    private var title: String {
        if let placeName = record.placeName, !placeName.isEmpty {
            return "\(record.trigger.title) · \(placeName)"
        }
        return record.trigger.title
    }

    private var dateText: String {
        record.finishedAt.formatted(.dateTime.month().day().hour().minute())
    }

    private var missedText: String {
        "未勾选：\(record.missedItemNames.joined(separator: "、"))"
    }

    var body: some View {
        HStack(alignment: .top, spacing: 10) {
            Image(systemName: record.trigger.symbolName)
                .font(.footnote.weight(.semibold))
                .foregroundStyle(Theme.inkSecondary)
                .frame(width: 20, alignment: .leading)
                .padding(.top, 3)
                .accessibilityHidden(true)

            VStack(alignment: .leading, spacing: 3) {
                Text(title)
                    .font(.body.weight(.semibold))
                    .foregroundStyle(Theme.ink)
                Text("\(dateText) · \(record.finishReason.title)")
                    .font(.footnote.monospacedDigit())
                    .foregroundStyle(Theme.inkSecondary)
                    .fixedSize(horizontal: false, vertical: true)

                if record.missedItemNames.isEmpty {
                    Text("全部带上")
                        .font(.footnote)
                        .foregroundStyle(Theme.inkSecondary)
                } else {
                    HStack(alignment: .top, spacing: 5) {
                        Circle()
                            .fill(Theme.warningDot)
                            .frame(width: 7, height: 7)
                            .padding(.top, 5)
                            .accessibilityHidden(true)
                        Text(missedText)
                            .font(.footnote)
                            .foregroundStyle(Theme.inkSecondary)
                            .fixedSize(horizontal: false, vertical: true)
                    }
                }
            }

            Spacer(minLength: 6)

            Text("\(record.checkedCount) / \(record.totalCount)")
                .font(.subheadline.monospacedDigit().weight(.semibold))
                .foregroundStyle(Theme.ink)
        }
        .padding(.vertical, 11)
        .accessibilityElement(children: .ignore)
        .accessibilityLabel("\(title)，\(dateText)，\(record.finishReason.title)，已确认 \(record.checkedCount) 件，共 \(record.totalCount) 件，\(record.missedItemNames.isEmpty ? "全部带上" : "未勾选 " + record.missedItemNames.joined(separator: "、"))")
    }
}
