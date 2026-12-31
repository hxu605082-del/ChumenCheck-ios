import SwiftUI

@MainActor
struct CheckView: View {
    @EnvironmentObject private var coordinator: DepartureCoordinator
    @State private var interactionToken = 0
    @ScaledMetric(relativeTo: .title) private var heroSize: CGFloat = 30
    @ScaledMetric(relativeTo: .largeTitle) private var tallySize: CGFloat = 40
    @ScaledMetric(relativeTo: .title3) private var tallyUnitSize: CGFloat = 20

    private var timeoutKey: String {
        let id = coordinator.activeSession?.id.uuidString ?? "none"
        let finished = coordinator.activeSession?.isFinished ?? false
        return "\(id)-\(finished)-\(interactionToken)"
    }

    var body: some View {
        ZStack {
            Theme.pageBackground.ignoresSafeArea()

            if let session = coordinator.activeSession {
                sessionContent(session)
            } else {
                noSessionContent
            }
        }
        .interactiveDismissDisabled(true)
        .task(id: timeoutKey) {
            await runInactivityTimer()
        }
    }

    private func sessionContent(_ session: ActiveCheck) -> some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 16) {
                topBar(session)
                hero(session)
                progress(session)

                VStack(spacing: 0) {
                    ForEach(Array(session.items.enumerated()), id: \.element.id) { index, item in
                        CheckItemRow(
                            item: item,
                            isChecked: session.checkedIDs.contains(item.id),
                            isFinished: session.isFinished
                        ) {
                            guard !session.isFinished else { return }
                            coordinator.toggleItem(item.id)
                            if coordinator.activeSession?.isFinished == true {
                                HapticService.success()
                            } else {
                                HapticService.tap()
                            }
                            interactionToken += 1
                        }
                        if index < session.items.count - 1 {
                            Divider()
                                .overlay(Theme.hairline)
                                .padding(.leading, 64)
                        }
                    }
                }
                .background(Theme.surface)
                .clipShape(RoundedRectangle(cornerRadius: Theme.cardRadius, style: .continuous))

                footerNote(session)
            }
            .padding(.horizontal, 20)
            .padding(.top, 12)
            .padding(.bottom, 32)
            // The check ledger is a custom screen (not a system List), so
            // cap its measure on iPad; iPhones are narrower than 600pt.
            .frame(maxWidth: 600)
            .frame(maxWidth: .infinity)
        }
    }

    private func topBar(_ session: ActiveCheck) -> some View {
        HStack {
            Label(session.trigger.title, systemImage: session.trigger.symbolName)
                .font(.caption.weight(.semibold))
                .foregroundStyle(Theme.inkSecondary)
                .accessibilityElement(children: .combine)

            Spacer()

            Button {
                coordinator.closeCheckByUser()
            } label: {
                Label(session.isFinished ? "完成" : "收起", systemImage: "chevron.down")
                    .font(.subheadline.weight(.semibold))
            }
            .buttonStyle(.bordered)
            .tint(Theme.accent)
            .controlSize(.large)
            .accessibilityHint(session.isFinished ? "关闭核对页" : "收起核对页，未勾选项会记入本地统计")
        }
    }

    private func hero(_ session: ActiveCheck) -> some View {
        VStack(alignment: .leading, spacing: 6) {
            if session.isFinished {
                HStack(spacing: 10) {
                    Image(systemName: "checkmark.circle.fill")
                        .font(.title3.weight(.semibold))
                        .foregroundStyle(Theme.accent)
                        .accessibilityHidden(true)
                    Text("都带了，放心出门。")
                        .font(.system(size: heroSize, weight: .bold))
                        .foregroundStyle(Theme.ink)
                }
                Text("已确认全部 \(session.items.count) 件，本次核对已记入本机。")
                    .font(.footnote)
                    .foregroundStyle(Theme.inkSecondary)
            } else {
                Text("都带齐了吗？")
                    .font(.system(size: heroSize, weight: .bold))
                    .foregroundStyle(Theme.ink)
                Text("点一下代表带上了。")
                    .font(.footnote)
                    .foregroundStyle(Theme.inkSecondary)
            }
        }
    }

    private func progress(_ session: ActiveCheck) -> some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack(alignment: .center, spacing: 12) {
                HStack(alignment: .firstTextBaseline, spacing: 4) {
                    Text("\(session.checkedCount)")
                        .font(.system(size: tallySize, weight: .bold).monospacedDigit())
                        .foregroundStyle(Theme.ink)
                    Text("/ \(session.items.count)")
                        .font(.system(size: tallyUnitSize, weight: .medium).monospacedDigit())
                        .foregroundStyle(Theme.inkSecondary)
                }
                .accessibilityElement(children: .ignore)
                .accessibilityLabel("核对进度")
                .accessibilityValue("已确认 \(session.checkedCount) 件，共 \(session.items.count) 件")

                Spacer(minLength: 8)

                if !session.isFinished {
                    Button {
                        coordinator.markAllPackedFromCheckPage(sessionID: session.id)
                        HapticService.success()
                        interactionToken += 1
                    } label: {
                        Label("全部带上", systemImage: "checkmark.circle")
                            .font(.subheadline.weight(.semibold))
                    }
                    .buttonStyle(.bordered)
                    .tint(Theme.accent)
                    .controlSize(.large)
                    .accessibilityHint("把全部物品标记为已带，完成本次核对")
                }
            }
            ProgressView(value: Double(session.checkedCount), total: Double(max(session.items.count, 1)))
                .tint(Theme.accent)
                .accessibilityHidden(true)
        }
    }

    private func footerNote(_ session: ActiveCheck) -> some View {
        Text(session.isFinished
             ? "即将自动收起…"
             : "15 秒无操作会自动收起；每次轻点都会重新计时。也可以直接回复通知“都带了”。")
            .font(.footnote)
            .foregroundStyle(Theme.inkSecondary)
            .fixedSize(horizontal: false, vertical: true)
            .padding(.top, 2)
    }

    private var noSessionContent: some View {
        VStack(spacing: 14) {
            Image(systemName: "checkmark.circle")
                .font(.system(size: 40, weight: .medium))
                .foregroundStyle(Theme.accent)
                .accessibilityHidden(true)
            Text("这次核对已经结束")
                .font(.title3.weight(.semibold))
            Text("在清单页点“我要出门了”开始新的核对。")
                .font(.subheadline)
                .foregroundStyle(Theme.inkSecondary)
                .multilineTextAlignment(.center)
            Button("关闭") {
                coordinator.closeCheckByUser()
            }
            .buttonStyle(ProminentActionButtonStyle())
            .padding(.top, 4)
        }
        .padding(28)
    }

    @MainActor
    private func runInactivityTimer() async {
        guard let session = coordinator.activeSession else { return }
        let sessionID = session.id
        coordinator.markCheckInteraction(sessionID: sessionID)
        let delay: UInt64 = session.isFinished ? 1_300_000_000 : 15_000_000_000

        do {
            try await Task.sleep(nanoseconds: delay)
        } catch {
            // A new tap cancelled this timer; a fresh one is starting.
            return
        }
        coordinator.handleInactivity(sessionID: sessionID)
    }
}

private struct CheckItemRow: View {
    let item: CheckItemSnapshot
    let isChecked: Bool
    let isFinished: Bool
    let action: () -> Void

    var body: some View {
        Button(action: action) {
            HStack(spacing: 12) {
                QuietIconTile(symbolName: item.symbolName, size: 40)

                VStack(alignment: .leading, spacing: 3) {
                    Text(item.name)
                        .font(.headline.weight(.semibold))
                        .foregroundStyle(Theme.ink)
                        .multilineTextAlignment(.leading)
                    Text(item.category.title)
                        .font(.footnote)
                        .foregroundStyle(Theme.inkSecondary)
                }

                Spacer(minLength: 8)

                ZStack(alignment: .topTrailing) {
                    ZStack {
                        Circle()
                            .fill(isChecked ? Theme.accent : Theme.inset)
                        if isChecked {
                            Image(systemName: "checkmark")
                                .font(.system(size: 21, weight: .bold))
                                .foregroundStyle(Theme.onAccent)
                        } else {
                            Circle()
                                .strokeBorder(Theme.inkSecondary.opacity(0.7), lineWidth: 1.5)
                        }
                    }
                    .frame(width: 44, height: 44)

                    if !isChecked {
                        Circle()
                            .fill(Theme.warningDot)
                            .frame(width: 10, height: 10)
                            .overlay {
                                Circle().stroke(Theme.surface, lineWidth: 1.5)
                            }
                            .offset(x: 1, y: -1)
                    }
                }
                .accessibilityHidden(true)
            }
            .padding(.vertical, 10)
            .padding(.horizontal, 14)
            .frame(maxWidth: .infinity, minHeight: 64, alignment: .leading)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .disabled(isFinished)
        .accessibilityElement(children: .ignore)
        .accessibilityLabel("\(item.name)，\(item.category.title)")
        .accessibilityValue(isChecked ? "已带上" : "未带上")
        .accessibilityHint(isFinished ? "" : "轻点切换核对状态")
        .accessibilityAddTraits(isChecked ? .isSelected : [])
    }
}
