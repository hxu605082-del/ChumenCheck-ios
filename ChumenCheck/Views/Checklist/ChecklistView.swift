import SwiftUI
import SwiftData

@MainActor
struct ChecklistView: View {
    @EnvironmentObject private var coordinator: DepartureCoordinator
    @Environment(\.modelContext) private var modelContext
    @Environment(\.editMode) private var editMode

    @Query(sort: [
        SortDescriptor(\ChecklistItem.sortOrder),
        SortDescriptor(\ChecklistItem.createdAt)
    ]) private var items: [ChecklistItem]
    @Query(sort: \TriggerPlace.sortOrder) private var places: [TriggerPlace]

    @StateObject private var notifications = NotificationService.shared
    @StateObject private var regions = RegionMonitoringManager.shared

    @State private var showingAdd = false
    @State private var editingItem: ChecklistItem?
    @State private var pendingDeletion: ChecklistItem?
    @State private var alertMessage: String?

    private var enabledPlaces: [TriggerPlace] {
        places.filter(\.isEnabled)
    }

    private var protectionReady: Bool {
        !items.isEmpty
            && !enabledPlaces.isEmpty
            && notifications.authorizationStatus == .authorized
            && regions.authorizationStatus == .authorizedAlways
            && regions.monitoringError == nil
    }

    private var statusTitle: String {
        if items.isEmpty { return "先添加随身物品" }
        if enabledPlaces.isEmpty { return "设一个出门触发点" }
        if notifications.authorizationStatus != .authorized { return "通知还没有开启" }
        if regions.authorizationStatus != .authorizedAlways { return "自动监测还没有开启" }
        if regions.monitoringError != nil { return "区域监测需要注意" }
        return "自动守护中"
    }

    private var statusDetail: String {
        if items.isEmpty { return "添加至少一件随身物品。" }
        if enabledPlaces.isEmpty { return "到“地点”添加并启用一个触发点。" }
        if notifications.authorizationStatus != .authorized { return "到“设置”允许通知；手动核对仍可用。" }
        if regions.authorizationStatus != .authorizedAlways { return "后台检测需要定位“始终允许”；也可手动核对。" }
        if let error = regions.monitoringError {
            return "\(error) 可用手动核对。"
        }
        let names = enabledPlaces.map(\.name).joined(separator: "、")
        return "离开\(names)时静默提醒。iOS 可能延迟几十秒到几分钟。"
    }

    private var statusSymbol: String {
        protectionReady ? "checkmark.shield.fill" : "shield.lefthalf.filled"
    }

    /// One status sentence on the ledger: when protection is active, the
    /// latest event replaces the generic description and keeps the latency
    /// caveat; when something needs action, that action comes first. The
    /// placeholder message is never shown because it would only add noise.
    private var statusMessage: String {
        if protectionReady,
           let date = coordinator.lastEventDate,
           !coordinator.lastEventMessage.isEmpty {
            let stamp = date.formatted(.dateTime.month().day().hour().minute())
            return "\(stamp) \(coordinator.lastEventMessage) 离开提醒可能延迟几十秒到几分钟。"
        }
        return statusDetail
    }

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
                    statusStrip
                        .listRowBackground(Color.clear)
                        .listRowSeparator(.hidden)
                        .listRowInsets(EdgeInsets(top: 2, leading: 16, bottom: 0, trailing: 16))

                    manualArea
                        .listRowBackground(Color.clear)
                        .listRowSeparator(.hidden)
                        .listRowInsets(EdgeInsets(top: 8, leading: 16, bottom: 6, trailing: 16))
                } header: {
                    EmptyView()
                } footer: {
                    EmptyView()
                }

                Section {
                    if items.isEmpty {
                        emptyChecklist
                            .listRowBackground(Theme.surface)
                    } else {
                        ForEach(items) { item in
                            Button {
                                editingItem = item
                            } label: {
                                ChecklistItemRow(item: item)
                            }
                            .buttonStyle(.plain)
                            .accessibilityLabel("\(item.name)，\(item.category.title)，点按编辑")
                            .listRowBackground(Theme.surface)
                            .swipeActions(edge: .trailing, allowsFullSwipe: false) {
                                Button(role: .destructive) {
                                    pendingDeletion = item
                                } label: {
                                    Label("删除", systemImage: "trash")
                                }
                            }
                        }
                        .onMove(perform: moveItems)
                        .onDelete(perform: deleteItems)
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
                            Text("添加物品")
                                .font(.body.weight(.medium))
                                .foregroundStyle(Theme.accent)
                            Spacer(minLength: 8)
                        }
                        .padding(.vertical, 8)
                        .contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)
                    .accessibilityLabel("添加物品")
                    .accessibilityHint("添加一件新的随身物品")
                    .listRowBackground(Theme.surface)
                } header: {
                    HStack {
                        Text("随身清单")
                            .font(.subheadline.weight(.semibold))
                            .foregroundStyle(Theme.inkSecondary)
                            .textCase(nil)
                        Spacer()
                        Text("\(items.count) 件")
                            .font(.caption.monospacedDigit())
                            .foregroundStyle(Theme.inkSecondary)
                    }
                } footer: {
                    if !items.isEmpty, editMode?.wrappedValue.isEditing == true {
                        Text("拖动排序，点红减号删除；所有物品都能自由增删。")
                    }
                }
            }
            .listStyle(.insetGrouped)
            .scrollContentBackground(.hidden)
            .background(Theme.pageBackground.ignoresSafeArea())
            .navigationTitle("出门核对")
            .navigationBarTitleDisplayMode(.large)
            .toolbar {
                ToolbarItemGroup(placement: .topBarTrailing) {
                    if !items.isEmpty {
                        EditButton()
                    }
                }
            }
            .sheet(isPresented: $showingAdd) {
                ItemEditorView(item: nil)
            }
            .sheet(item: $editingItem) { item in
                ItemEditorView(item: item)
            }
            .alert("删除物品", isPresented: deletionBinding) {
                Button("删除", role: .destructive) {
                    if let item = pendingDeletion {
                        delete(item)
                    }
                    pendingDeletion = nil
                }
                Button("取消", role: .cancel) {
                    pendingDeletion = nil
                }
            } message: {
                Text("删除“\(pendingDeletion?.name ?? "")”后，它不会再出现在出门提醒里。已有核对记录不会被改写。")
            }
            .alert("提示", isPresented: errorBinding) {
                Button("好", role: .cancel) {}
            } message: {
                Text(alertMessage ?? "")
            }
            .task {
                await notifications.refreshAuthorizationStatus()
                coordinator.refreshRegions()
            }
        }
    }

    private var statusStrip: some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack(alignment: .top, spacing: 10) {
                Image(systemName: statusSymbol)
                    .font(.system(size: 19, weight: .semibold))
                    .foregroundStyle(Theme.accent)
                    .frame(width: 24, alignment: .leading)
                    .padding(.top, 2)
                    .accessibilityHidden(true)
                VStack(alignment: .leading, spacing: 3) {
                    Text(statusTitle)
                        .font(.headline.weight(.semibold))
                        .foregroundStyle(Theme.ink)
                    Text(statusMessage)
                        .font(.footnote)
                        .foregroundStyle(Theme.inkSecondary)
                        .fixedSize(horizontal: false, vertical: true)
                }
            }

            if let active = coordinator.activeSession, !active.isFinished {
                Button {
                    coordinator.presentActiveCheck()
                } label: {
                    HStack(spacing: 8) {
                        Image(systemName: "exclamationmark.circle.fill")
                        Text("继续核对：还有 \(active.remainingCount) 件没确认")
                            .multilineTextAlignment(.leading)
                        Spacer(minLength: 4)
                        Image(systemName: "chevron.right")
                            .font(.caption.weight(.semibold))
                    }
                    .font(.subheadline.weight(.semibold))
                    .foregroundStyle(Theme.accent)
                    .padding(.vertical, 10)
                    .padding(.horizontal, 12)
                    .frame(maxWidth: .infinity, minHeight: 44, alignment: .leading)
                    .background(Theme.inset)
                    .clipShape(RoundedRectangle(cornerRadius: 12, style: .continuous))
                }
                .buttonStyle(.plain)
                .accessibilityHint("打开正在进行的出门核对")
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }

    private var manualArea: some View {
        VStack(spacing: 8) {
            Button {
                HapticService.tap()
                coordinator.startManualCheck()
            } label: {
                Label("我要出门了", systemImage: "arrow.right.circle.fill")
            }
            .buttonStyle(PrimaryActionButtonStyle())
            .disabled(items.isEmpty)
            .opacity(items.isEmpty ? 0.45 : 1.0)
            .accessibilityHint("立即打开一次核对，不需要定位权限")

            Text(items.isEmpty
                 ? "先添加至少一件物品"
                 : "无需定位权限，不播放提示音。")
                .font(.footnote)
                .foregroundStyle(Theme.inkSecondary)
                .multilineTextAlignment(.center)
        }
        .padding(.top, 4)
    }

    private var emptyChecklist: some View {
        VStack(spacing: 10) {
            Image(systemName: "checklist")
                .font(.system(size: 30, weight: .medium))
                .foregroundStyle(Theme.accent)
                .accessibilityHidden(true)
            Text("随身清单还是空的")
                .font(.headline)
            Text("点下方“添加物品”，添加一件容易忘的东西。")
                .font(.subheadline)
                .foregroundStyle(Theme.inkSecondary)
                .multilineTextAlignment(.center)
                .fixedSize(horizontal: false, vertical: true)
        }
        .frame(maxWidth: .infinity)
        .padding(.vertical, 28)
        .padding(.horizontal, 16)
    }

    private func moveItems(from source: IndexSet, to destination: Int) {
        var reordered = items
        reordered.move(fromOffsets: source, toOffset: destination)
        let previous = items.map { ($0, $0.sortOrder) }

        for (index, item) in reordered.enumerated() {
            item.sortOrder = index
        }

        do {
            try modelContext.save()
        } catch {
            for (item, oldOrder) in previous {
                item.sortOrder = oldOrder
            }
            alertMessage = "排序没有保存成功：\(error.localizedDescription)"
        }
    }

    private func delete(_ item: ChecklistItem) {
        modelContext.delete(item)
        do {
            try modelContext.save()
        } catch {
            modelContext.rollback()
            alertMessage = "删除没有保存成功：\(error.localizedDescription)"
        }
    }

    /// System EditMode red-minus deletion. All items, including seeded ones,
    /// are ordinary rows and can be removed; existing history snapshots are
    /// never rewritten by deleting a checklist item.
    private func deleteItems(at offsets: IndexSet) {
        let targets = offsets.map { items[$0] }
        guard !targets.isEmpty else { return }
        let removedEverything = targets.count == items.count
        for item in targets {
            modelContext.delete(item)
        }
        do {
            try modelContext.save()
            if removedEverything {
                editMode?.wrappedValue = .inactive
            }
            HapticService.tap()
        } catch {
            modelContext.rollback()
            alertMessage = "删除没有保存成功：\(error.localizedDescription)"
        }
    }
}

private struct ChecklistItemRow: View {
    let item: ChecklistItem

    var body: some View {
        HStack(spacing: 12) {
            QuietIconTile(symbolName: item.symbolName, size: 40)

            VStack(alignment: .leading, spacing: 2) {
                Text(item.name)
                    .font(.body.weight(.medium))
                    .foregroundStyle(Theme.ink)
                Text(item.category.title)
                    .font(.caption)
                    .foregroundStyle(Theme.inkSecondary)
            }

            Spacer(minLength: 8)

            Image(systemName: "chevron.right")
                .font(.caption.weight(.semibold))
                .foregroundStyle(Theme.inkTertiary)
                .accessibilityHidden(true)
        }
        .padding(.vertical, 5)
        .contentShape(Rectangle())
    }
}
