import SwiftUI

@MainActor
struct OnboardingView: View {
    @EnvironmentObject private var coordinator: DepartureCoordinator
    @Environment(\.dismiss) private var dismiss
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @AppStorage(PreferenceKeys.didCompleteOnboarding) private var didCompleteOnboarding = false

    let isReview: Bool

    @State private var page = 0
    @State private var isFinishing = false

    var body: some View {
        ZStack {
            Theme.pageBackground.ignoresSafeArea()

            VStack(spacing: 0) {
                HStack {
                    Text("出门核对")
                        .font(.headline)
                        .foregroundStyle(Theme.ink)
                    Spacer()
                    Button(isReview ? "关闭" : "跳过") {
                        complete()
                    }
                    .font(.subheadline.weight(.semibold))
                    .foregroundStyle(Theme.accent)
                    .frame(minWidth: 44, minHeight: 44)
                    .disabled(isFinishing)
                    .accessibilityHint(isReview ? "关闭引导" : "跳过后直接进入清单，之后可在设置中重新查看")
                }
                .padding(.horizontal, 20)
                .padding(.top, 8)

                TabView(selection: $page) {
                    stepOne.tag(0)
                    stepTwo.tag(1)
                    stepThree.tag(2)
                }
                .tabViewStyle(.page(indexDisplayMode: .never))

                VStack(spacing: 12) {
                    HStack(spacing: 8) {
                        ForEach(0..<3, id: \.self) { index in
                            Capsule()
                                .fill(index == page ? Theme.accent : Theme.hairline.opacity(0.45))
                                .frame(width: index == page ? 26 : 8, height: 8)
                        }
                    }
                    .accessibilityElement(children: .ignore)
                    .accessibilityLabel("第 \(page + 1) 步，共 3 步")

                    if page < 2 {
                        Button {
                            if reduceMotion {
                                page += 1
                            } else {
                                withAnimation(.easeInOut(duration: 0.2)) {
                                    page += 1
                                }
                            }
                        } label: {
                            Label("下一步", systemImage: "arrow.right")
                        }
                        .buttonStyle(PrimaryActionButtonStyle())
                    } else {
                        Button {
                            startAutomaticSetup()
                        } label: {
                            if isFinishing {
                                HStack(spacing: 10) {
                                    ProgressView()
                                        .tint(Theme.onAccent)
                                    Text("等待系统权限确认…")
                                }
                            } else {
                                Label(
                                    isReview ? "重新请求自动提醒" : "开启自动提醒",
                                    systemImage: "bell.fill"
                                )
                            }
                        }
                        .buttonStyle(PrimaryActionButtonStyle())
                        .disabled(isFinishing)
                        .accessibilityHint("依次请求通知权限和定位权限，以在离开触发点时后台提醒")

                        Button(isReview ? "关闭" : "先手动核对，稍后再开启") {
                            complete()
                        }
                        .font(.subheadline.weight(.semibold))
                        .foregroundStyle(Theme.accent)
                        .frame(minHeight: 44)
                        .disabled(isFinishing)
                        .accessibilityHint(isReview ? "关闭引导，不改变任何权限" : "不请求任何权限，之后仍可手动核对，也可以在设置里开启自动提醒")
                    }
                }
                .padding(.horizontal, 20)
                .padding(.bottom, 14)
            }
            // Keep the custom onboarding readable on iPad instead of
            // stretching step copy and examples across the full width.
            .frame(maxWidth: 600)
            .frame(maxWidth: .infinity)
        }
    }

    // MARK: - Step 1

    private var stepOne: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 20) {
                stepHeader(
                    title: "把容易忘的，先列下来",
                    detail: "把容易忘的东西列成自己的清单，图标、分类和顺序都可以改。"
                )

                VStack(spacing: 0) {
                    OnboardingExampleRow(symbol: "key.fill", name: "房卡", category: "门禁与钥匙")
                    Divider().overlay(Theme.hairline.opacity(0.35))
                    OnboardingExampleRow(symbol: "headphones", name: "耳机", category: "电子设备")
                    Divider().overlay(Theme.hairline.opacity(0.35))
                    OnboardingExampleRow(symbol: "bolt.fill", name: "充电器", category: "电子设备")
                    Divider().overlay(Theme.hairline.opacity(0.35))
                    OnboardingExampleRow(symbol: "creditcard.fill", name: "钱包", category: "支付与证件")
                    Divider().overlay(Theme.hairline.opacity(0.35))
                    HStack(spacing: 8) {
                        Image(systemName: "checklist")
                            .foregroundStyle(Theme.accent)
                            .accessibilityHidden(true)
                        Text("预置 7 件只是起点，可随时增删、排序。")
                            .font(.footnote)
                            .foregroundStyle(Theme.inkSecondary)
                            .fixedSize(horizontal: false, vertical: true)
                    }
                    .padding(.top, 12)
                }
                .cardStyle()
            }
            .padding(.horizontal, 20)
            .padding(.top, 12)
            .padding(.bottom, 24)
        }
    }

    // MARK: - Step 2

    private var stepTwo: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 20) {
                stepHeader(
                    title: "告诉 App 哪里算“出门”",
                    detail: "选一个位置并设半径，就是出门触发点，最多 3 个。"
                )

                HStack(spacing: 16) {
                    ZStack {
                        Circle()
                            .fill(Theme.accent.opacity(0.12))
                            .frame(width: 108, height: 108)
                        Circle()
                            .stroke(Theme.accent.opacity(0.55), lineWidth: 2)
                            .frame(width: 108, height: 108)
                        Image(systemName: "mappin.and.ellipse")
                            .font(.system(size: 30, weight: .semibold))
                            .foregroundStyle(Theme.accent)
                    }
                    .frame(width: 116, height: 116)
                    .accessibilityHidden(true)

                    VStack(alignment: .leading, spacing: 7) {
                        Text("宿舍")
                            .font(.title3.weight(.semibold))
                        Text("出门半径 100 米")
                            .font(.subheadline.weight(.medium))
                            .foregroundStyle(Theme.accent)
                        Label("圆内：在家", systemImage: "house.fill")
                            .font(.footnote)
                            .foregroundStyle(Theme.inkSecondary)
                        Label("离开圆周：可能出门", systemImage: "figure.walk")
                            .font(.footnote)
                            .foregroundStyle(Theme.inkSecondary)
                    }
                    Spacer(minLength: 0)
                }
                .cardStyle()
                .accessibilityElement(children: .combine)
                .accessibilityLabel("示例：宿舍，出门半径 100 米。圆内表示在家，离开圆周表示可能出门。")

                InfoNote(
                    systemImage: "exclamationmark.triangle",
                    text: "后台监测需要“始终允许”定位。触发可能延迟几十秒到几分钟；围栏受精度影响可能漏报或误报，单个 App 通常约 20 个名额，本 App 最多用 3 个。"
                )

                InfoNote(
                    systemImage: "wifi.slash",
                    text: "自动提醒需同时满足：离开已启用的触发点 + Wi‑Fi 断开；开启设置里的“还需拔掉充电器”后，还要拔掉充电器。离开后 2 分钟内断开 Wi‑Fi 可补提醒；App 被系统挂起时可能错过，建议先断开 Wi‑Fi 再出门。"
                )
            }
            .padding(.horizontal, 20)
            .padding(.top, 12)
            .padding(.bottom, 24)
        }
    }

    // MARK: - Step 3

    private var stepThree: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 20) {
                stepHeader(
                    title: "离开并断网，自动核对",
                    detail: "检测到离开触发点且 Wi‑Fi 断开后，发一条本地通知；App 在前台时会直接弹出核对页。无需账号，也不上传数据。"
                )

                VStack(alignment: .leading, spacing: 12) {
                    HStack(spacing: 10) {
                        QuietIconTile(symbolName: "checklist", size: 36)
                        VStack(alignment: .leading, spacing: 1) {
                            Text("出门核对")
                                .font(.subheadline.weight(.semibold))
                            Text("离开宿舍")
                                .font(.caption)
                                .foregroundStyle(Theme.inkSecondary)
                        }
                        Spacer()
                        Text("现在")
                            .font(.caption)
                            .foregroundStyle(Theme.inkSecondary)
                    }

                    Text("房卡 / 耳机 / 充电器 / 钱包 / 钥匙 / 手机 / 雨伞")
                        .font(.body)
                        .foregroundStyle(Theme.ink)
                        .fixedSize(horizontal: false, vertical: true)

                    HStack {
                        Spacer()
                        Text("都带了")
                            .font(.subheadline.weight(.semibold))
                            .foregroundStyle(Theme.accent)
                            .padding(.horizontal, 18)
                            .padding(.vertical, 9)
                            .background(Theme.inset)
                            .clipShape(Capsule())
                        Spacer()
                    }
                }
                .padding(16)
                .frame(maxWidth: .infinity, alignment: .leading)
                .background(Theme.surface)
                .clipShape(RoundedRectangle(cornerRadius: 22, style: .continuous))
                .overlay {
                    RoundedRectangle(cornerRadius: 22, style: .continuous)
                        .strokeBorder(Theme.hairline.opacity(0.35), lineWidth: 0.5)
                }
                .accessibilityElement(children: .ignore)
                .accessibilityLabel("通知示例。出门核对，离开宿舍。房卡、耳机、充电器、钱包、钥匙、手机、雨伞。操作按钮：都带了。")

                InfoNote(
                    systemImage: "bell",
                    text: "提示音默认开启，连接耳机时从耳机播放；锁屏时通知可镜像到 Apple Watch，需在 Watch App 的“通知 → 出门核对”里开启“镜像我的 iPhone”。锁屏或后台不能自动抢前台，请点通知进入核对页；15 秒无操作自动收起，也可直接回复“都带了”。系统静音、专注模式或手表镜像设置会压制声音与振动。"
                )

                InfoNote(
                    systemImage: "house.fill",
                    text: "回到触发点或重新连上 Wi‑Fi 时，会按地点名提示“欢迎回家 / 欢迎回宿舍 / 欢迎回公司”，并把清单重置为“未核对”；同一趟只欢迎一次，可在设置中关闭。"
                )

                InfoNote(
                    systemImage: "location.fill",
                    text: "为在锁屏、后台或 App 被系统回收后仍能检测离开，下一步依次请求通知与定位“始终允许”。用户主动上滑强退后，iOS 不会自动唤起。位置只在本机用于最多 3 个圆形区域，不上传；拒绝后仍可手动核对。"
                )
            }
            .padding(.horizontal, 20)
            .padding(.top, 12)
            .padding(.bottom, 24)
        }
    }

    // MARK: - Shared pieces

    private func stepHeader(title: String, detail: String) -> some View {
        VStack(alignment: .leading, spacing: 8) {
            Text(title)
                .font(.largeTitle.weight(.bold))
                .foregroundStyle(Theme.ink)
                .fixedSize(horizontal: false, vertical: true)
            Text(detail)
                .font(.body)
                .foregroundStyle(Theme.inkSecondary)
                .lineSpacing(3)
                .fixedSize(horizontal: false, vertical: true)
        }
    }

    private func startAutomaticSetup() {
        guard !isFinishing else { return }
        isFinishing = true
        Task { @MainActor in
            await coordinator.requestAutomaticSetup()
            isFinishing = false
            complete()
        }
    }

    private func complete() {
        if isReview {
            dismiss()
        } else {
            didCompleteOnboarding = true
        }
    }
}

private struct OnboardingExampleRow: View {
    let symbol: String
    let name: String
    let category: String

    var body: some View {
        HStack(spacing: 12) {
            QuietIconTile(symbolName: symbol, size: 38)
            VStack(alignment: .leading, spacing: 1) {
                Text(name)
                    .font(.body.weight(.medium))
                    .foregroundStyle(Theme.ink)
                Text(category)
                    .font(.caption)
                    .foregroundStyle(Theme.inkSecondary)
            }
            Spacer(minLength: 0)
        }
        .padding(.vertical, 9)
        .accessibilityElement(children: .combine)
    }
}
