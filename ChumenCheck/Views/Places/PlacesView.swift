import SwiftUI
import SwiftData
import CoreLocation

@MainActor
struct PlacesView: View {
    @EnvironmentObject private var coordinator: DepartureCoordinator
    @Environment(\.modelContext) private var modelContext
    @Query(sort: [
        SortDescriptor(\TriggerPlace.sortOrder),
        SortDescriptor(\TriggerPlace.createdAt)
    ]) private var places: [TriggerPlace]

    @StateObject private var regions = RegionMonitoringManager.shared

    @State private var showingAdd = false
    @State private var editingPlace: TriggerPlace?
    @State private var pendingDeletion: TriggerPlace?
    @State private var alertMessage: String?
    @State private var showsLimits = false

    private var atLimit: Bool { places.count >= 3 }

    private var deletionBinding: Binding<Bool> {
        Binding(
            get: { pendingDeletion != nil },
            set: { newValue in if !newValue { pendingDeletion = nil } }
        )
    }

    private var errorBinding: Binding<Bool> {
        Binding(
            get: { alertMessage != nil },
            set: { newValue in if !newValue { alertMessage = nil } }
        )
    }

    var body: some View {
        NavigationStack {
            List {
                Section {
                    if places.isEmpty {
                        emptyPlaces
                            .listRowBackground(Theme.surface)
                    } else {
                        ForEach(places) { place in
                            PlaceRow(
                                place: place,
                                regions: regions,
                                onEdit: { editingPlace = place },
                                onToggle: { newValue in setEnabled(place, newValue: newValue) }
                            )
                            .listRowBackground(Theme.surface)
                            .swipeActions(edge: .trailing, allowsFullSwipe: false) {
                                Button(role: .destructive) {
                                    pendingDeletion = place
                                } label: {
                                    Label("删除", systemImage: "trash")
                                }
                            }
                        }
                    }
                    Button {
                        showingAdd = true
                    } label: {
                        HStack(spacing: 12) {
                            Image(systemName: "plus.circle.fill")
                                .font(.title3)
                                .foregroundStyle(Theme.accent)
                                .frame(width: 40, height: 40)
                                .accessibilityHidden(true)
                            Text("添加出门触发点")
                                .font(.body.weight(.medium))
                                .foregroundStyle(Theme.accent)
                            Spacer(minLength: 8)
                        }
                        .padding(.vertical, 6)
                        .contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)
                    .disabled(atLimit)
                    .opacity(atLimit ? 0.38 : 1.0)
                    .accessibilityLabel("添加出门触发点")
                    .accessibilityHint(atLimit ? "已达到 3 个触发点上限" : "在地图上新建一个出门触发点")
                    .listRowBackground(Theme.surface)
                } header: {
                    HStack {
                        Text("出门触发点")
                            .font(.subheadline.weight(.semibold))
                            .foregroundStyle(Theme.inkSecondary)
                            .textCase(nil)
                        Spacer()
                        Text("\(places.count) / 3")
                            .font(.caption.monospacedDigit())
                            .foregroundStyle(Theme.inkSecondary)
                    }
                } footer: {
                    if atLimit {
                        Text("已保存 3 个触发点。删除一个后可再添加。")
                    }
                }

                if regions.authorizationStatus != .authorizedAlways {
                    Section {
                        authorizationCard
                            .listRowBackground(Color.clear)
                            .listRowSeparator(.hidden)
                            .listRowInsets(EdgeInsets(top: 4, leading: 16, bottom: 8, trailing: 16))
                    } header: {
                        Text("自动监测")
                            .font(.subheadline.weight(.semibold))
                            .foregroundStyle(Theme.inkSecondary)
                            .textCase(nil)
                    }
                }

                Section {
                    DisclosureGroup(isExpanded: $showsLimits) {
                        VStack(alignment: .leading, spacing: 8) {
                            Text("• 约 20 个：系统给单个 App 的围栏名额，本 App 最多用 3 个。")
                            Text("• 不保证米级精度：受楼内环境影响，建议半径 80–200 米。")
                            Text("• 可能延迟：离开后通常几十秒到几分钟，由 iOS 调度。")
                        }
                        .font(.footnote)
                        .foregroundStyle(Theme.inkSecondary)
                        .fixedSize(horizontal: false, vertical: true)
                        .padding(.top, 8)
                    } label: {
                        HStack(spacing: 8) {
                            Image(systemName: "info.circle")
                                .foregroundStyle(Theme.accent)
                                .accessibilityHidden(true)
                            VStack(alignment: .leading, spacing: 2) {
                                Text("iOS 地理围栏的限制")
                                    .font(.subheadline.weight(.semibold))
                                    .foregroundStyle(Theme.ink)
                                Text("约 20 个 · 最多 3 个 · 不保证米级 · 可能延迟")
                                    .font(.footnote)
                                    .foregroundStyle(Theme.inkSecondary)
                            }
                        }
                        .padding(.vertical, 4)
                    }
                .tint(Theme.inkSecondary)
                    .listRowBackground(Theme.surface)
                }
            }
            .listStyle(.insetGrouped)
            .scrollContentBackground(.hidden)
            .background(Theme.pageBackground.ignoresSafeArea())
            .navigationTitle("出门地点")
            .navigationBarTitleDisplayMode(.large)
            .sheet(isPresented: $showingAdd) {
                PlaceEditorView(place: nil)
            }
            .sheet(item: $editingPlace) { place in
                PlaceEditorView(place: place)
            }
            .alert("删除触发点", isPresented: deletionBinding) {
                Button("删除", role: .destructive) {
                    if let place = pendingDeletion {
                        delete(place)
                    }
                    pendingDeletion = nil
                }
                Button("取消", role: .cancel) {
                    pendingDeletion = nil
                }
            } message: {
                Text("删除“\(pendingDeletion?.name ?? "")”后，系统将停止监测这个圆形区域。已有核对记录会保留。")
            }
            .alert("提示", isPresented: errorBinding) {
                Button("好", role: .cancel) {}
            } message: {
                Text(alertMessage ?? "")
            }
            .onAppear {
                coordinator.refreshRegions()
            }
        }
    }

    private var authorizationTitle: String {
        switch regions.authorizationStatus {
        case .authorizedAlways: return "后台区域监测已开启"
        case .authorizedWhenInUse: return "还需要“始终允许”定位"
        case .denied: return "定位权限已拒绝"
        case .restricted: return "定位受系统限制"
        case .notDetermined: return "尚未开启自动监测"
        @unknown default: return "定位权限状态未知"
        }
    }

    private var authorizationDetail: String {
        switch regions.authorizationStatus {
        case .authorizedAlways:
            return "锁屏或后台离开时由 iOS 唤起。触发可能延迟几十秒到几分钟。"
        case .authorizedWhenInUse:
            return "仅使用期间无法后台检测。请改为“始终允许”，或手动核对。"
        case .denied:
            return "自动检测不会触发；仍可用“我要出门了”手动核对。"
        case .restricted:
            return "定位受系统限制；地点仍可保存，可手动核对。"
        case .notDetermined:
            return "点下方按钮才会请求定位；拒绝后仍可手动核对。"
        @unknown default:
            return "无法读取定位权限状态，请使用手动核对。"
        }
    }

    private var authorizationCard: some View {
        VStack(alignment: .leading, spacing: 12) {
            HStack(alignment: .top, spacing: 12) {
                QuietIconTile(symbolName: "location", size: 36)
                VStack(alignment: .leading, spacing: 4) {
                    Text(authorizationTitle)
                        .font(.headline.weight(.semibold))
                    Text(authorizationDetail)
                        .font(.footnote)
                        .foregroundStyle(Theme.inkSecondary)
                        .fixedSize(horizontal: false, vertical: true)
                }
            }

            if let error = regions.monitoringError {
                Divider()
                    .overlay(Theme.hairline.opacity(0.4))
                InfoNote(systemImage: "exclamationmark.triangle.fill", text: error)
            }

            switch regions.authorizationStatus {
            case .notDetermined:
                Button {
                    coordinator.requestLocationProtection()
                } label: {
                    Label("开启区域监测", systemImage: "location.circle.fill")
                }
                .buttonStyle(ProminentActionButtonStyle())

            case .authorizedWhenInUse:
                VStack(alignment: .leading, spacing: 8) {
                    Button {
                        coordinator.requestLocationProtection()
                    } label: {
                        Label("请求“始终允许”", systemImage: "location.fill")
                    }
                    .buttonStyle(ProminentActionButtonStyle())

                    Button("打开系统设置") {
                        coordinator.openSystemSettings()
                    }
                    .buttonStyle(.bordered)
                    .controlSize(.large)
                }

            case .denied, .restricted:
                Button("打开系统设置") {
                    coordinator.openSystemSettings()
                }
                .buttonStyle(.bordered)
                .controlSize(.large)

            case .authorizedAlways:
                EmptyView()

            @unknown default:
                EmptyView()
            }
        }
        .cardStyle(padding: 14)
    }

    private var emptyPlaces: some View {
        VStack(spacing: 10) {
            Image(systemName: "mappin.and.ellipse")
                .font(.system(size: 30, weight: .medium))
                .foregroundStyle(Theme.accent)
                .accessibilityHidden(true)
            Text("还没有出门触发点")
                .font(.headline)
            Text("点下方“添加出门触发点”，在地图上选一个位置。")
                .font(.footnote)
                .foregroundStyle(Theme.inkSecondary)
                .multilineTextAlignment(.center)
                .fixedSize(horizontal: false, vertical: true)
        }
        .frame(maxWidth: .infinity)
        .padding(.vertical, 28)
        .padding(.horizontal, 16)
    }

    private func setEnabled(_ place: TriggerPlace, newValue: Bool) {
        let previous = place.isEnabled
        place.isEnabled = newValue
        do {
            try modelContext.save()
            HapticService.tap()
            coordinator.refreshRegions()
        } catch {
            place.isEnabled = previous
            alertMessage = "设置没有保存成功：\(error.localizedDescription)"
        }
    }

    private func delete(_ place: TriggerPlace) {
        modelContext.delete(place)
        do {
            try modelContext.save()
            coordinator.refreshRegions()
        } catch {
            modelContext.rollback()
            alertMessage = "删除没有保存成功：\(error.localizedDescription)"
        }
    }
}

private struct PlaceRow: View {
    let place: TriggerPlace
    @ObservedObject var regions: RegionMonitoringManager
    let onEdit: () -> Void
    let onToggle: (Bool) -> Void

    private var statusText: String {
        let radiusText = "半径 \(Int(place.radius.rounded())) 米"
        guard place.isEnabled else {
            return "\(radiusText) · 已暂停"
        }
        guard regions.authorizationStatus == .authorizedAlways else {
            return "\(radiusText) · 尚未监测（需要“始终允许”定位）"
        }

        let identifier = RegionMonitoringManager.regionIdentifier(for: place.id)
        let stateText: String
        if let state = regions.regionStates[identifier] {
            switch state {
            case .inside: stateText = "在区域内"
            case .outside: stateText = "在区域外"
            case .unknown: stateText = "系统尚未确认位置状态"
            @unknown default: stateText = "系统状态未知"
            }
        } else {
            stateText = "等待系统确认状态"
        }
        return "\(radiusText) · \(stateText)"
    }

    private var toggleBinding: Binding<Bool> {
        Binding(
            get: { place.isEnabled },
            set: { newValue in onToggle(newValue) }
        )
    }

    var body: some View {
        HStack(spacing: 10) {
            Button(action: onEdit) {
                HStack(spacing: 12) {
                    QuietIconTile(symbolName: "mappin.and.ellipse", size: 40)
                    VStack(alignment: .leading, spacing: 3) {
                        Text(place.name)
                            .font(.body.weight(.medium))
                            .foregroundStyle(Theme.ink)
                        Text(statusText)
                            .font(.caption)
                            .foregroundStyle(Theme.inkSecondary)
                            .fixedSize(horizontal: false, vertical: true)
                            .multilineTextAlignment(.leading)
                    }
                }
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .accessibilityLabel("\(place.name)，\(statusText)，点按编辑")

            Spacer(minLength: 4)

            Toggle("", isOn: toggleBinding)
                .labelsHidden()
                .tint(Theme.controlTint)
                .accessibilityLabel("启用\(place.name)的自动监测")
        }
        .padding(.vertical, 5)
    }
}
