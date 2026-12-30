import SwiftUI
import SwiftData

@MainActor
struct ItemEditorView: View {
    @Environment(\.dismiss) private var dismiss
    @Environment(\.modelContext) private var modelContext
    @Query(sort: \ChecklistItem.sortOrder) private var allItems: [ChecklistItem]

    let item: ChecklistItem?

    @State private var name: String
    @State private var symbolName: String
    @State private var category: ItemCategory
    @State private var didChooseSymbol: Bool
    @State private var errorMessage: String?
    @State private var showingDeleteConfirmation = false

    private let columns = Array(repeating: GridItem(.flexible(), spacing: 8), count: 6)

    init(item: ChecklistItem?) {
        self.item = item
        let initialCategory = item?.category ?? .access
        _name = State(initialValue: item?.name ?? "")
        _symbolName = State(initialValue: item?.symbolName ?? initialCategory.defaultSymbol)
        _category = State(initialValue: initialCategory)
        _didChooseSymbol = State(initialValue: item != nil)
    }

    private var errorBinding: Binding<Bool> {
        Binding(
            get: { errorMessage != nil },
            set: { newValue in if !newValue { errorMessage = nil } }
        )
    }

    var body: some View {
        NavigationStack {
            Form {
                Section("物品") {
                    HStack(spacing: 12) {
                        QuietIconTile(symbolName: symbolName, size: 44)
                        TextField("名称，例如：房卡", text: $name)
                            .textInputAutocapitalization(.never)
                            .autocorrectionDisabled()
                            .submitLabel(.done)
                    }
                }

                Section("分类") {
                    Picker("分类", selection: $category) {
                        ForEach(ItemCategory.allCases) { category in
                            Text(category.title).tag(category)
                        }
                    }
                    .labelsHidden()
                    .onChange(of: category) { _, newCategory in
                        if !didChooseSymbol {
                            symbolName = newCategory.defaultSymbol
                        }
                    }
                }

                Section {
                    LazyVGrid(columns: columns, spacing: 10) {
                        ForEach(ItemCategory.pickerSymbols, id: \.self) { symbol in
                            let isSelected = symbol == symbolName
                            Button {
                                symbolName = symbol
                                didChooseSymbol = true
                                HapticService.tap()
                            } label: {
                                ZStack {
                                    RoundedRectangle(cornerRadius: 11, style: .continuous)
                                        .fill(isSelected ? Theme.accent : Theme.inset)
                                    Image(systemName: symbol)
                                        .font(.system(size: 20, weight: .medium))
                                        .foregroundStyle(isSelected ? Theme.onAccent : Theme.accent)
                                }
                                .frame(height: 46)
                            }
                            .buttonStyle(.plain)
                            .accessibilityLabel(Self.symbolLabel(symbol))
                            .accessibilityValue(isSelected ? "已选中" : "未选中")
                            .accessibilityAddTraits(isSelected ? .isSelected : [])
                        }
                    }
                    .padding(.vertical, 4)
                } header: {
                    Text("图标")
                }

                if item != nil {
                    Section {
                        Button("删除这个物品", role: .destructive) {
                            showingDeleteConfirmation = true
                        }
                    }
                }
            }
            .scrollContentBackground(.hidden)
            .background(Theme.pageBackground.ignoresSafeArea())
            .navigationTitle(item == nil ? "添加物品" : "编辑物品")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("取消") { dismiss() }
                }
                ToolbarItem(placement: .confirmationAction) {
                    Button("保存") { save() }
                        .fontWeight(.semibold)
                }
            }
            .alert("提示", isPresented: errorBinding) {
                Button("好", role: .cancel) {}
            } message: {
                Text(errorMessage ?? "")
            }
            .confirmationDialog(
                "删除“\(item?.name ?? name)”？",
                isPresented: $showingDeleteConfirmation,
                titleVisibility: .visible
            ) {
                Button("删除", role: .destructive) {
                    if let item { delete(item) }
                }
                Button("取消", role: .cancel) {}
            } message: {
                Text("删除后，它不会再出现在出门提醒里。已有核对记录不会被改写。")
            }
        }
    }

    private func save() {
        let trimmed = name.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else {
            errorMessage = "请填写物品名称，例如“房卡”。"
            return
        }
        guard trimmed.count <= 20 else {
            errorMessage = "名称最长 20 个字符，方便在通知里快速扫读。"
            return
        }
        let duplicate = allItems.contains { existing in
            existing.id != item?.id
                && existing.name.localizedCaseInsensitiveCompare(trimmed) == .orderedSame
        }
        guard !duplicate else {
            errorMessage = "清单里已经有“\(trimmed)”了。换个名称，或直接编辑已有那一项。"
            return
        }

        if let item {
            item.name = trimmed
            item.symbolName = symbolName
            item.categoryRawValue = category.rawValue
        } else {
            let nextOrder = (allItems.map(\.sortOrder).max() ?? -1) + 1
            let newItem = ChecklistItem(
                name: trimmed,
                symbolName: symbolName,
                category: category,
                sortOrder: nextOrder
            )
            modelContext.insert(newItem)
        }

        do {
            try modelContext.save()
            HapticService.tap()
            dismiss()
        } catch {
            modelContext.rollback()
            errorMessage = "保存失败：\(error.localizedDescription)"
        }
    }

    private func delete(_ item: ChecklistItem) {
        modelContext.delete(item)
        do {
            try modelContext.save()
            dismiss()
        } catch {
            modelContext.rollback()
            errorMessage = "删除失败：\(error.localizedDescription)"
        }
    }

    private static func symbolLabel(_ symbol: String) -> String {
        let labels: [String: String] = [
            "key.fill": "钥匙或房卡",
            "creditcard.fill": "卡片或钱包",
            "headphones": "耳机",
            "iphone": "手机",
            "bolt.fill": "充电器",
            "umbrella.fill": "雨伞",
            "bag.fill": "包",
            "book.fill": "书",
            "graduationcap.fill": "学位帽",
            "pills.fill": "药品",
            "cross.case.fill": "急救包",
            "drop.fill": "水滴或水杯",
            "fork.knife": "餐具",
            "cup.and.saucer.fill": "杯子",
            "house.fill": "家",
            "car.fill": "汽车",
            "ticket.fill": "票",
            "gift.fill": "礼物",
            "paperclip": "回形针",
            "doc.text.fill": "文件",
            "pencil": "笔",
            "eyeglasses": "眼镜",
            "person.fill": "人物或证件",
            "star.fill": "星标"
        ]
        return labels[symbol] ?? "图标 \(symbol)"
    }
}
