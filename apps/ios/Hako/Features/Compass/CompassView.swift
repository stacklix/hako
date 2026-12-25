import SwiftUI
import UIKit

struct CompassView: View {
    @StateObject private var store = CompassStore()
    @Environment(\.scenePhase) private var scenePhase
    @Environment(\.hakoPinPreview) private var pinPreview
    @Environment(\.openURL) private var openURL
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @ScaledMetric(relativeTo: .largeTitle) private var headingSize = 48.0
    @ScaledMetric(relativeTo: .title) private var altitudeSize = 27.0
    @ScaledMetric(relativeTo: .title3) private var tiltSize = 21.0
    @ScaledMetric(relativeTo: .caption2) private var coordinateSwitchWidth = 148.0
    @Environment(\.colorScheme) private var colorScheme
    @State private var system = CompassCoordinateSystem.wgs84
    @AppStorage(CompassCoordinateFormat.storageKey) private var coordinateFormat = CompassCoordinateFormat.degreesMinutesSeconds
    @AppStorage(CompassNorthReference.storageKey) private var northReference = CompassNorthReference.trueNorth
    @State private var showingInfo = false
    @State private var showingSettings = false
    @State private var copied = false
    @State private var visible = false

    private var displayed: CompassCoordinate? { store.location?.coordinate.displayed(in: system) }
    private var canRefresh: Bool { store.locationState.allowsRefresh }

    var body: some View {
        ScrollView {
            VStack(spacing: 14) {
                placeName
                compass
                HStack {
                    Text("当前位置").font(.subheadline).foregroundStyle(.secondary)
                    Spacer()
                    Button { store.refresh() } label: {
                        Label("重新定位", systemImage: "arrow.clockwise").font(.caption)
                            .frame(minHeight: 44)
                    }.disabled(!canRefresh)
                }
                .padding(.bottom, -8)
                if store.locationState.showsReadings(hasLocation: store.location != nil) {
                    locationContent(store.location)
                } else {
                    permissionContent
                    pressureContent
                }
            }
            .padding(.horizontal, 20).padding(.top, 6).padding(.bottom, 24)
            .frame(maxWidth: 560)
            .frame(maxWidth: .infinity)
        }
        .background(Color(uiColor: .systemGroupedBackground))
        .navigationTitle("指南针")
        .navigationBarTitleDisplayMode(.inline)
        .toolbar {
            if !pinPreview {
                ToolbarItem(placement: .topBarTrailing) { HakoPinButton(page: CompassApplicationModule.page) }
            }
            ToolbarItem(placement: .topBarTrailing) {
                Button { showingSettings = true } label: { Image(systemName: "slider.horizontal.3") }
                    .accessibilityLabel("指南针设置")
            }
        }
        .sheet(isPresented: $showingInfo) { information }
        .sheet(isPresented: $showingSettings) { CompassSettingsView(format: $coordinateFormat, reference: $northReference) }
        .onAppear {
            visible = true
            store.setNorthReference(northReference)
            if scenePhase == .active { store.start() }
        }
        .onDisappear { visible = false; store.stop() }
        .onChange(of: scenePhase) { _, phase in
            if visible && phase == .active { store.start() } else { store.stop() }
        }
        .onChange(of: system) { _, _ in copied = false }
        .onChange(of: coordinateFormat) { _, _ in copied = false }
        .onChange(of: northReference) { _, reference in store.setNorthReference(reference); copied = false }
        .task(id: copied) {
            guard copied else { return }
            do { try await Task.sleep(for: .seconds(2)) } catch { return }
            copied = false
        }
    }

    private var placeName: some View {
        VStack(spacing: 4) {
            Text(store.place?.name.title ?? "—")
                .font(.headline).multilineTextAlignment(.center).textSelection(.enabled)
            Text(placeContext)
                .font(.caption2).foregroundStyle(.secondary).multilineTextAlignment(.center)
                .frame(minHeight: 14)
        }
        .frame(maxWidth: .infinity, minHeight: 46)
        .accessibilityElement(children: .combine)
        .accessibilityLabel("当前城市地区")
        .accessibilityValue((store.place?.name.title ?? "暂无地区名称") + "，" + placeContext)
    }

    private var placeContext: String {
        if store.placeLookupFailed {
            return store.place == nil ? "地区名称暂不可用" : "地区更新失败，显示上次结果"
        }
        if let context = store.place?.name.context { return context }
        return store.location?.approximate == true ? "大致位置" : "城市地区"
    }

    private var compass: some View {
        VStack(spacing: 0) {
            CompassDialView(rotation: store.rotation, available: store.heading != nil)
                .frame(maxWidth: 300)
                .background { CompassHeadingBody(store: store).allowsHitTesting(false) }
                .animation(reduceMotion ? nil : .easeOut(duration: 0.18), value: store.rotation)
            HStack(alignment: .firstTextBaseline, spacing: 12) {
                Text(store.heading.map { "\($0.roundedDegrees)°" } ?? "—")
                    .font(.system(size: headingSize, weight: .regular)).monospacedDigit()
                    .lineLimit(1).minimumScaleFactor(0.6)
                Text(headingTitle).font(.title3)
            }
            .accessibilityElement(children: .ignore)
            .accessibilityLabel(store.heading.map { "朝向\($0.direction)，\(northReference.angleTitle)\($0.roundedDegrees)度" } ?? "暂无\(northReference.title)方位")
            HStack(alignment: .top, spacing: 24) {
                tiltReading("前后倾斜", value: store.tilt?.pitchText, direction: store.tilt?.pitchDirection)
                tiltReading("左右倾斜", value: store.tilt?.rollText, direction: store.tilt?.rollDirection)
            }
            .frame(maxWidth: 280).padding(.top, 16).padding(.bottom, 4)
            Button { showingInfo = true } label: {
                HStack(spacing: 5) {
                    Text(headingReferenceText)
                    Image(systemName: "info.circle")
                }
                .font(.caption).foregroundStyle(.secondary).frame(minHeight: 44)
            }.buttonStyle(.plain).accessibilityLabel("指南针、倾斜角与位置说明")
            if store.headingState == .unavailable {
                Text(northReference == .trueNorth ? "真北需要有效定位和方位数据，请检查定位权限并远离磁性物体。" : "请远离磁性物体，并尝试移动手机。")
                    .font(.caption).foregroundStyle(.secondary)
                    .multilineTextAlignment(.center)
            } else if store.headingState == .unsupported {
                Text("此设备不支持罗盘方位读取。").font(.caption).foregroundStyle(.secondary)
            }
        }
        .frame(maxWidth: .infinity)
    }

    private var headingTitle: String {
        if let heading = store.heading { return heading.direction }
        return store.headingState == .waiting ? "" : "方位不可用"
    }

    private var headingReferenceText: String {
        if let heading = store.heading {
            return northReference.title + " · 方位精度 ± \(CompassPresentation.number(heading.accuracy, decimals: 0))°"
        }
        return northReference.title + " · 方位暂不可用"
    }

    private func tiltReading(_ title: String, value: String?, direction: String?) -> some View {
        VStack(spacing: 3) {
            Text(title).font(.caption2).foregroundStyle(.secondary)
            Text(value ?? "—").font(.system(size: tiltSize, weight: .medium)).monospacedDigit()
                .lineLimit(1).minimumScaleFactor(0.7)
            Text(direction ?? (store.tiltState == .waiting ? "—" : "暂不可用"))
                .font(.caption2).foregroundStyle(.secondary)
        }
        .multilineTextAlignment(.center).frame(maxWidth: .infinity)
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(title)
        .accessibilityValue(value.map { $0 + "，" + (direction ?? "") } ?? "不可用")
    }

    @ViewBuilder private func locationContent(_ location: CompassLocationReading?) -> some View {
        VStack(spacing: 0) {
            coordinateHeader
            separator
            valueRow("纬度", value: displayed?.latitudeText(format: coordinateFormat, approximate: location?.approximate ?? false) ?? "—")
            separator
            valueRow("经度", value: displayed?.longitudeText(format: coordinateFormat, approximate: location?.approximate ?? false) ?? "—")
            separator
            valueRow("水平精度", value: location.map { CompassPresentation.distance($0.horizontalAccuracy) } ?? "—", numeric: false)
        }
        .background(Color(uiColor: .secondarySystemGroupedBackground), in: RoundedRectangle(cornerRadius: 12))
        ViewThatFits(in: .horizontal) {
            HStack {
                Text(coordinateSource)
                Spacer(minLength: 8)
                Text(locationTime(location))
            }
            VStack(alignment: .leading, spacing: 4) {
                Text(coordinateSource)
                Text(locationTime(location))
            }.frame(maxWidth: .infinity, alignment: .leading)
        }
        .font(.caption2).foregroundStyle(.secondary).padding(.horizontal, 12)
        VStack(spacing: 4) {
            HStack(alignment: .center, spacing: 12) {
                VStack(alignment: .leading, spacing: 3) {
                    Text("海拔").font(.subheadline)
                    Text("相对平均海平面").font(.caption2).foregroundStyle(.secondary)
                }
                Spacer(minLength: 8)
                VStack(alignment: .trailing, spacing: 3) {
                    HStack(alignment: .firstTextBaseline, spacing: 4) {
                        Text(location?.altitude.map { CompassPresentation.number($0, decimals: 1) } ?? "—")
                            .font(.system(size: altitudeSize)).monospacedDigit().textSelection(.enabled)
                            .lineLimit(1).minimumScaleFactor(0.6)
                        Text("米").font(.caption2).foregroundStyle(.secondary)
                    }
                    Text(location?.verticalAccuracy.map { "垂直精度 " + CompassPresentation.distance($0) }
                        ?? (location == nil ? "垂直精度 —" : "垂直精度不可用"))
                        .font(.caption2).foregroundStyle(.secondary)
                }
            }.padding(14)
        }
        .background(Color(uiColor: .secondarySystemGroupedBackground), in: RoundedRectangle(cornerRadius: 12))
        pressureContent
        Text(locationNote(location)).font(.caption2).foregroundStyle(.secondary)
            .frame(maxWidth: .infinity, alignment: .leading).padding(.horizontal, 12)
        Button {
            guard let value = store.location?.copyText(system: system, format: coordinateFormat,
                reference: northReference, heading: store.heading, pressure: store.pressure) else { return }
            HakoClipboard.copy(value, localOnly: true, expirationDate: Date.now.addingTimeInterval(120))
            copied = true
        } label: {
            Label(copied ? "已复制" : "复制位置", systemImage: copied ? "checkmark" : "doc.on.doc")
        }
        .buttonStyle(HakoActionButtonStyle()).disabled(displayed == nil)
        Text("包含方位、坐标、海拔、气压与精度").font(.caption2).foregroundStyle(.secondary)
    }

    private var coordinateHeader: some View {
        ViewThatFits(in: .horizontal) {
            HStack(spacing: 12) {
                Text("坐标系").font(.subheadline).fixedSize()
                Spacer(minLength: 8)
                coordinateSwitch
            }
            VStack(alignment: .leading, spacing: 2) {
                Text("坐标系").font(.subheadline)
                coordinateSwitch
            }.frame(maxWidth: .infinity, alignment: .leading)
        }
        .padding(.horizontal, 14).padding(.vertical, 4)
    }

    private var coordinateSwitch: some View {
        HStack(spacing: 0) {
            ForEach(CompassCoordinateSystem.allCases) { option in
                Button { system = option } label: {
                    Text(option.rawValue)
                        .font(.caption2.weight(system == option ? .semibold : .medium))
                        .foregroundStyle(system == option ? .primary : .secondary)
                        .frame(maxWidth: .infinity, minHeight: 44)
                        .background {
                            if system == option {
                                RoundedRectangle(cornerRadius: 7)
                                    .fill(Color(uiColor: colorScheme == .dark ? .systemGray3 : .secondarySystemGroupedBackground))
                                    .frame(height: 24)
                            }
                        }
                        .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .accessibilityLabel(option.rawValue + " 坐标系")
                .accessibilityHint("同时切换纬度和经度的坐标系")
                .accessibilityAddTraits(system == option ? .isSelected : [])
            }
        }
        .padding(.horizontal, 2)
        .frame(width: coordinateSwitchWidth)
        .background {
            RoundedRectangle(cornerRadius: 9).fill(.quaternary).frame(height: 28)
        }
        .accessibilityElement(children: .contain)
        .accessibilityLabel("经纬度坐标系")
    }

    private var pressureContent: some View {
        VStack(spacing: 0) {
            HStack(spacing: 12) {
                Label("气压", systemImage: "gauge").font(.subheadline)
                Spacer(minLength: 8)
                HStack(alignment: .firstTextBaseline, spacing: 4) {
                    Text(store.pressure?.text ?? "—").font(.system(size: altitudeSize))
                        .monospacedDigit().textSelection(.enabled).lineLimit(1).minimumScaleFactor(0.6)
                    Text("hPa").font(.caption2).foregroundStyle(.secondary)
                }
            }.padding(.horizontal, 14).padding(.top, 14)
            HStack(spacing: 8) {
                Text(pressureExplanation).font(.caption2).foregroundStyle(.secondary)
                Spacer(minLength: 4)
                if store.pressureState == .denied {
                    Button("前往设置") {
                        if let url = URL(string: UIApplication.openSettingsURLString) { openURL(url) }
                    }.font(.caption).frame(minHeight: 44)
                } else if store.pressureState == .failed {
                    Button("重试") { store.startPressureUpdates() }.font(.caption).frame(minHeight: 44)
                }
            }.frame(minHeight: 44).padding(.horizontal, 14).padding(.bottom, 4)
            separator
            ViewThatFits(in: .horizontal) {
                HStack(spacing: 12) {
                    pressurePercentageLabel.fixedSize()
                    Spacer(minLength: 8)
                    pressurePercentageValue.fixedSize()
                }
                VStack(alignment: .leading, spacing: 8) {
                    pressurePercentageLabel
                    pressurePercentageValue
                }.frame(maxWidth: .infinity, alignment: .leading)
            }
            .padding(14)
        }
        .background(Color(uiColor: .secondarySystemGroupedBackground), in: RoundedRectangle(cornerRadius: 12))
    }

    private var pressurePercentageLabel: some View {
        VStack(alignment: .leading, spacing: 4) {
            Text("相对标准海平面").font(.subheadline)
            Text(CompassPressureReading.standardSeaLevelText + " hPa = 100%")
                .font(.caption2).foregroundStyle(.secondary)
        }
    }

    private var pressurePercentageValue: some View {
        HStack(alignment: .firstTextBaseline, spacing: 4) {
            Text(store.pressure?.percentageText ?? "—")
                .font(.system(size: altitudeSize)).monospacedDigit().textSelection(.enabled)
            Text("%").font(.caption2).foregroundStyle(.secondary)
        }
        .accessibilityElement(children: .ignore)
        .accessibilityLabel("相对标准海平面气压")
        .accessibilityValue(store.pressure.map { $0.percentageText + "%" } ?? "不可用")
    }

    private var pressureExplanation: String {
        if store.pressureState == .failed, let pressure = store.pressure {
            return "读取失败，显示上次读数 · " + pressure.timestamp.formatted(date: .omitted, time: .standard)
        }
        return store.pressureState.explanation
    }

    private var coordinateSource: String {
        if store.location != nil && displayed == nil { return "当前位置不在 GCJ‑02 转换支持范围内" }
        let source = system == .wgs84 ? "WGS‑84 · 原生定位坐标" : "GCJ‑02 · 近似转换坐标"
        return source + (store.location?.approximate == true ? " · 大致位置" : "")
    }
    private func locationTime(_ location: CompassLocationReading?) -> String {
        location.map { $0.timestamp.formatted(date: .omitted, time: .standard) + " 更新" } ?? "—"
    }
    private func locationNote(_ location: CompassLocationReading?) -> String {
        if case .failed = store.locationState { return "位置未能更新，当前显示上次结果，可重新定位。" }
        guard let location else { return "定位与海拔均为估计值，受环境与信号影响。" }
        if location.approximate { return "当前仅获得大致位置，暂不展示海拔。" }
        if location.altitude == nil { return "当前未获得有效海拔，可到开阔处重新定位。" }
        return "定位与海拔均为估计值，受环境与信号影响。"
    }
    private var separator: some View { Divider().padding(.horizontal, 14) }
    private func valueRow(_ title: String, value: String, numeric: Bool = true) -> some View {
        ViewThatFits(in: .horizontal) {
            HStack(spacing: 10) {
                Text(title).font(.subheadline)
                Spacer(minLength: 8)
                Text(value).font(numeric ? .system(.body, design: .monospaced).weight(.medium) : .subheadline)
                    .textSelection(.enabled).fixedSize(horizontal: true, vertical: false)
            }
            VStack(alignment: .leading, spacing: 6) {
                Text(title).font(.subheadline).foregroundStyle(.secondary)
                Text(value).font(.body.monospaced()).textSelection(.enabled)
            }.frame(maxWidth: .infinity, alignment: .leading)
        }.padding(.horizontal, 14).padding(.vertical, 12).hakoFormRow()
    }

    private var permissionContent: some View {
        VStack(spacing: 12) {
            Text(permissionTitle).font(.headline)
            Text(permissionDescription).font(.subheadline).foregroundStyle(.secondary).multilineTextAlignment(.center)
            if store.locationState != .restricted && store.locationState != .locating && store.locationState != .ready {
                Button(permissionAction) {
                    switch store.locationState {
                    case .needsPermission: store.requestPermission()
                    case .denied, .servicesDisabled:
                        if let url = URL(string: UIApplication.openSettingsURLString) { openURL(url) }
                    default: store.refresh()
                    }
                }.buttonStyle(HakoActionButtonStyle())
            }
        }
        .padding(20).frame(maxWidth: .infinity)
        .background(Color(uiColor: .secondarySystemGroupedBackground), in: RoundedRectangle(cornerRadius: 12))
    }
    private var permissionTitle: String {
        switch store.locationState {
        case .needsPermission: "允许访问当前位置"
        case .denied: "定位权限未开启"
        case .restricted: "定位访问受限"
        case .servicesDisabled: "系统定位服务未开启"
        case .locating, .ready: "当前位置"
        case .failed: "暂时无法获取位置"
        }
    }
    private var permissionDescription: String {
        switch store.locationState {
        case .needsPermission: "用于查看这台 iPhone 的经纬度和海拔。仅在使用指南针时获取位置。"
        case .denied: "请在系统设置中允许 Hako 使用位置，然后返回此页面。"
        case .restricted: "定位权限受到系统或设备管理策略限制。"
        case .servicesDisabled: "请在系统的隐私与安全性设置中开启定位服务。"
        case .locating: "暂无位置数据。"
        case .failed(let message): message
        case .ready: "暂无位置数据。"
        }
    }
    private var permissionAction: String {
        switch store.locationState {
        case .needsPermission: "允许使用位置"
        case .denied, .servicesDisabled: "前往系统设置"
        default: "重新定位"
        }
    }

    private var information: some View {
        SettingsSheet(title: "指南针说明") {
            Form {
                Section("方向") {
                    Text("顶部标记表示手机朝向。红色指针指向所选参考北方向，方位角以该方向为 0° 顺时针计算。默认采用真北，可在设置中改为磁北并记住选择。真北需要有效定位和系统真北方位，无效时显示不可用，不自动切回磁北。请远离磁性物体。")
                }
                Section("倾斜角") {
                    Text("前后与左右倾斜分别根据设备重力方向计算，以当前界面的顶部、底部、左侧和右侧为参考。前后为正表示顶部抬起，为负表示底部抬起；左右为正表示右侧抬起，为负表示左侧抬起。平放时均为 0°，读数旁同步标明方向。真北或磁北切换不影响倾斜角。读数仅供参考；设备不支持或数据无效时显示不可用。")
                }
                Section("经纬度") {
                    Text("WGS‑84 直接使用系统定位坐标。GCJ‑02 为本机近似转换结果，仅供坐标参考，不用于测绘或高精度定位；转换支持范围外不输出 GCJ‑02 坐标。")
                    Text("切换坐标系时，显示与复制内容同步变化。大致位置不会显示为精确位置。")
                }
                Section("海拔") {
                    Text("海拔相对平均海平面，与 WGS‑84 椭球高不同，不随经纬度坐标系切换而改变。垂直精度无效时不展示海拔。")
                }
                Section("气压") {
                    Text("气压来自设备气压计，以 hPa 显示当前环境气压，未换算为海平面气压。首次读取可能需要允许运动与健身访问；设备不支持或权限受限时会明确提示。气压读取不依赖定位权限。")
                    Text("相对标准海平面的百分比 = 当前环境气压 ÷ " + CompassPressureReading.standardSeaLevelText + " hPa × 100%，保留两位小数，可超过 100%。基准为固定的标准海平面气压；当地实际海平面气压会随天气变化。百分比与气压使用同一次读数，读取失败时保留上次结果和时间。")
                }
                Section("位置使用") {
                    Text("位置、方位、倾斜角和气压仅在此页面读取，离开页面或进入后台后停止更新。倾斜角和气压仅在本机使用。城市地区通过系统地点服务联网解析，需要向系统服务提供当前位置；不向 Hako 服务器上传位置，也不保存位置历史。复制内容仅保留在本机剪贴板中，两分钟后过期。")
                }
            }
        }
    }
}

private struct CompassHeadingBody: UIViewRepresentable {
    let store: CompassStore
    func makeUIView(context: Context) -> UIView {
        let view = UIView()
        store.setHeadingBody(view)
        store.setMotionBody(view)
        return view
    }
    func updateUIView(_ view: UIView, context: Context) {
        store.setHeadingBody(view)
        store.setMotionBody(view)
    }
}

private struct CompassSettingsView: View {
    @Binding var format: CompassCoordinateFormat
    @Binding var reference: CompassNorthReference

    var body: some View {
        SettingsSheet(title: "指南针设置") {
            Form {
                Section {
                    Picker("经纬度格式", selection: $format) {
                        ForEach(CompassCoordinateFormat.allCases) { option in
                            VStack(alignment: .leading, spacing: 4) {
                                Text(option.title)
                                Text(option.example).font(.caption.monospaced()).foregroundStyle(.secondary)
                            }.tag(option)
                        }
                    }
                    .pickerStyle(.inline)
                    .accessibilityLabel("经纬度显示格式")
                    .hakoFormRow()
                } footer: {
                    Text("显示与复制使用所选格式，并自动记住选择。大致位置下，度分秒显示到分，十进制度保留两位小数。")
                }
                Section {
                    Picker("方位参考", selection: $reference) {
                        ForEach(CompassNorthReference.allCases) { option in
                            VStack(alignment: .leading, spacing: 4) {
                                Text(option.title)
                                Text(option.explanation).font(.caption).foregroundStyle(.secondary)
                            }.tag(option)
                        }
                    }
                    .pickerStyle(.inline)
                    .accessibilityLabel("方位参考")
                    .hakoFormRow()
                } footer: {
                    Text("默认真北，自动记住选择。主页面与复制内容同步变化；真北无效时显示不可用，不自动改用磁北。")
                }
            }
        }
    }
}
