import SwiftUI
import SwiftData
import MapKit
import CoreLocation

@MainActor
struct PlaceEditorView: View {
    @Environment(\.dismiss) private var dismiss
    @Environment(\.modelContext) private var modelContext
    @EnvironmentObject private var coordinator: DepartureCoordinator
    @Query(sort: \TriggerPlace.sortOrder) private var allPlaces: [TriggerPlace]

    let place: TriggerPlace?

    @State private var name: String
    @State private var coordinate: CLLocationCoordinate2D?
    @State private var radius: Double
    @State private var isEnabled: Bool
    @State private var cameraPosition: MapCameraPosition
    @State private var errorMessage: String?
    @State private var waitingForLocation = false

    @StateObject private var locator = DeviceLocationProvider()

    init(place: TriggerPlace?) {
        self.place = place
        _name = State(initialValue: place?.name ?? "")
        let initialCoordinate = place.map {
            CLLocationCoordinate2D(latitude: $0.latitude, longitude: $0.longitude)
        }
        _coordinate = State(initialValue: initialCoordinate)
        _radius = State(initialValue: place?.radius ?? 100)
        _isEnabled = State(initialValue: place?.isEnabled ?? true)
        if let initialCoordinate {
            _cameraPosition = State(
                initialValue: .region(
                    MKCoordinateRegion(
                        center: initialCoordinate,
                        span: MKCoordinateSpan(latitudeDelta: 0.007, longitudeDelta: 0.007)
                    )
                )
            )
        } else {
            _cameraPosition = State(initialValue: .automatic)
        }
    }

    private var errorBinding: Binding<Bool> {
        Binding(
            get: { errorMessage != nil },
            set: { newValue in if !newValue { errorMessage = nil } }
        )
    }

    private var radiusDescription: String {
        if radius < 80 {
            return "偏小：楼内定位漂移更容易造成误触发或漏触发。"
        }
        if radius <= 200 {
            return "推荐范围：在楼内漂移与离开判定之间比较平衡。"
        }
        return "较宽松：适合校园或小区范围，但可能在你已经走远后才触发。"
    }

    var body: some View {
        NavigationStack {
            Form {
                Section {
                    MapReader { proxy in
                        Map(position: $cameraPosition, interactionModes: .all) {
                            if let coordinate {
                                MapCircle(center: coordinate, radius: radius)
                                    .foregroundStyle(Theme.accent.opacity(0.16))
                                    .stroke(Theme.accent, lineWidth: 2)
                                Marker(
                                    name.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
                                        ? "触发点"
                                        : name,
                                    systemImage: "mappin",
                                    coordinate: coordinate
                                )
                                .tint(Theme.accent)
                            }
                        }
                        .mapStyle(.standard(elevation: .flat))
                        .frame(height: 280)
                        .clipShape(RoundedRectangle(cornerRadius: 14, style: .continuous))
                        .overlay {
                            RoundedRectangle(cornerRadius: 14, style: .continuous)
                                .strokeBorder(Theme.hairline.opacity(0.45), lineWidth: 0.5)
                        }
                        .onTapGesture { screenPoint in
                            if let picked = proxy.convert(screenPoint, from: .local) {
                                coordinate = picked
                                errorMessage = nil
                            }
                        }
                        .accessibilityLabel("地图选点区域")
                        .accessibilityHint("轻点地图任意位置设置触发点圆心")
                    }

                    Button {
                        useCurrentLocation()
                    } label: {
                        Label(
                            waitingForLocation ? "正在定位…" : "使用当前位置作为圆心",
                            systemImage: waitingForLocation ? "location.fill" : "location"
                        )
                    }
                    .disabled(waitingForLocation)

                    if coordinate == nil {
                        InfoNote(
                            systemImage: "hand.tap",
                            text: "点地图选圆心，或使用当前位置。"
                        )
                    }

                    if let locationError = locator.errorMessage {
                        Text(locationError)
                            .font(.footnote)
                            .foregroundStyle(Theme.warningDot)
                            .fixedSize(horizontal: false, vertical: true)
                    }
                } header: {
                    Text("圆心")
                } footer: {
                    Text("地图只用于选点，也可用当前位置或手动核对。底图由系统提供，可能来自缓存，离线时可能不显示。")
                }

                Section {
                    VStack(alignment: .leading, spacing: 10) {
                        HStack {
                            Text("出门半径")
                            Spacer()
                            Text("\(Int(radius.rounded())) 米")
                                .font(.body.monospacedDigit().weight(.semibold))
                                .foregroundStyle(Theme.accent)
                        }
                        Slider(value: $radius, in: 50...300, step: 10)
                            .accessibilityLabel("出门半径")
                            .accessibilityValue("\(Int(radius.rounded())) 米")
                        if radius < 80 || radius > 200 {
                            Text(radiusDescription)
                                .font(.footnote)
                                .foregroundStyle(Theme.inkSecondary)
                        }
                    }
                } header: {
                    Text("触发范围")
                } footer: {
                    Text("圆内为“在家”，离开圆周算出门。建议半径 80–200 米。")
                }

                Section("触发点名称与状态") {
                    TextField("名称，例如：宿舍", text: $name)
                        .textInputAutocapitalization(.never)
                        .autocorrectionDisabled()
                    Toggle("启用自动监测", isOn: $isEnabled)
                        .tint(Theme.controlTint)
                }

            }
            .scrollContentBackground(.hidden)
            .background(Theme.pageBackground.ignoresSafeArea())
            .navigationTitle(place == nil ? "添加触发点" : "编辑触发点")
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
            .onChange(of: locator.lastLocation) { _, newLocation in
                guard let newLocation else { return }
                waitingForLocation = false
                let picked = newLocation.coordinate
                coordinate = picked
                cameraPosition = .region(
                    MKCoordinateRegion(
                        center: picked,
                        span: MKCoordinateSpan(latitudeDelta: 0.007, longitudeDelta: 0.007)
                    )
                )
                errorMessage = nil
            }
            .onChange(of: locator.errorMessage) { _, newMessage in
                if newMessage != nil {
                    waitingForLocation = false
                }
            }
        }
    }

    private func useCurrentLocation() {
        if let existing = locator.lastLocation {
            waitingForLocation = false
            let picked = existing.coordinate
            coordinate = picked
            cameraPosition = .region(
                MKCoordinateRegion(
                    center: picked,
                    span: MKCoordinateSpan(latitudeDelta: 0.007, longitudeDelta: 0.007)
                )
            )
            errorMessage = nil
            return
        }
        waitingForLocation = true
        locator.requestCurrentLocation()
    }

    private func save() {
        let trimmed = name.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else {
            errorMessage = "请给触发点起个名字，例如“宿舍”或“家”。"
            return
        }
        guard trimmed.count <= 20 else {
            errorMessage = "地点名称最长 20 个字符。"
            return
        }
        let duplicate = allPlaces.contains { existing in
            existing.id != place?.id
                && existing.name.localizedCaseInsensitiveCompare(trimmed) == .orderedSame
        }
        guard !duplicate else {
            errorMessage = "已经有同名地点“\(trimmed)”了。换个名称，或直接编辑已有地点。"
            return
        }
        guard let coordinate else {
            errorMessage = "还没有选择圆心。请在地图上轻点一个位置，或点“使用当前位置作为圆心”。"
            return
        }
        guard CLLocationCoordinate2DIsValid(coordinate) else {
            errorMessage = "选到的坐标无效，请重新在地图上点选或使用当前位置。"
            return
        }
        if place == nil, allPlaces.count >= 3 {
            errorMessage = "本 App 最多保存 3 个触发点。请先删除或编辑一个已有地点。"
            return
        }

        let clampedRadius = min(max(radius, 50), 300)
        if let place {
            place.name = trimmed
            place.latitude = coordinate.latitude
            place.longitude = coordinate.longitude
            place.radius = clampedRadius
            place.isEnabled = isEnabled
        } else {
            let nextOrder = (allPlaces.map(\.sortOrder).max() ?? -1) + 1
            let newPlace = TriggerPlace(
                name: trimmed,
                latitude: coordinate.latitude,
                longitude: coordinate.longitude,
                radius: clampedRadius,
                isEnabled: isEnabled,
                sortOrder: nextOrder
            )
            modelContext.insert(newPlace)
        }

        do {
            try modelContext.save()
            coordinator.refreshRegions()
            HapticService.tap()
            dismiss()
        } catch {
            modelContext.rollback()
            errorMessage = "保存失败：\(error.localizedDescription)"
        }
    }
}
