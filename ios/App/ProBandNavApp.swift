#if os(iOS)
import SwiftUI
import UniformTypeIdentifiers
import MapKit
import UIKit
import ProBandNavCore

@main
struct ProBandNavApp: App {
    @StateObject private var vm = NavigationViewModel()

    var body: some Scene {
        WindowGroup {
            MainTabContainerView(vm: vm)
                .preferredColorScheme(.dark)
                .onOpenURL { url in
                    if let comps = URLComponents(url: url, resolvingAgainstBaseURL: false),
                       let q = comps.queryItems?.first(where: { $0.name == "q" || $0.name == "url" })?.value {
                        vm.searchQuery = q
                        Task { await vm.startRouteFromInput() }
                    }
                }
        }
    }
}

struct MainTabContainerView: View {
    @ObservedObject var vm: NavigationViewModel

    var body: some View {
        TabView {
            RouteCockpitTab(vm: vm)
                .tabItem {
                    Label("Dẫn đường", systemImage: "location.north.line.fill")
                }

            BandDeviceSetupTab(vm: vm)
                .tabItem {
                    Label("Band 9 Pro", systemImage: "applewatch.radiowaves.left.and.right")
                }

            SafetyAndEcoSettingsTab(vm: vm)
                .tabItem {
                    Label("Cảnh báo & Pin", systemImage: "shield.lefthalf.filled.badge.checkmark")
                }
        }
        .tint(.cyan)
    }
}

// MARK: - Tab 1: Modern Navigation Cockpit

struct RouteCockpitTab: View {
    @ObservedObject var vm: NavigationViewModel
    @ObservedObject private var session: CoreBluetoothBandSession

    init(vm: NavigationViewModel) {
        self.vm = vm
        self._session = ObservedObject(wrappedValue: vm.bandSession)
    }

    var body: some View {
        NavigationStack {
            ScrollView {
                VStack(spacing: 14) {
                    statusStrip
                    vehiclePickerCard
                    searchAndQuickPoiCard
                    if vm.isNavigating {
                        liveSafetyTelemetryCard
                    }
                    iphoneRouteMapPreview
                }
                .padding(16)
            }
            .background(Color(red: 0.02, green: 0.04, blue: 0.08).ignoresSafeArea())
            .navigationTitle("ProBandNav 2.0")
        }
    }

    private var statusStrip: some View {
        HStack(spacing: 10) {
            Circle()
                .fill(session.phase == .ready || session.phase == .streamingMap ? Color.mint : Color.orange)
                .frame(width: 9, height: 9)
            Text(session.phase.rawValue)
                .font(.caption.bold())
            Spacer()
            if vm.realRoadCountInTile > 0 {
                Text("\(vm.realRoadCountInTile) tuyến đường OSM thực")
                    .font(.caption2)
                    .padding(.horizontal, 8)
                    .padding(.vertical, 3)
                    .background(Color.cyan.opacity(0.15))
                    .foregroundStyle(.cyan)
                    .clipShape(Capsule())
            }
        }
        .padding(.horizontal, 14)
        .padding(.vertical, 10)
        .background(Color(red: 0.06, green: 0.10, blue: 0.17))
        .clipShape(RoundedRectangle(cornerRadius: 12))
    }

    private var vehiclePickerCard: some View {
        VStack(alignment: .leading, spacing: 8) {
            Text("Phương tiện (Tối ưu giao thông Việt Nam)")
                .font(.caption.bold())
                .foregroundStyle(.secondary)

            Picker("Phương tiện", selection: $vm.vehicleProfile) {
                ForEach(FreeOSRMRoutingService.VehicleProfile.allCases) { profile in
                    Text(profile.rawValue).tag(profile)
                }
            }
            .pickerStyle(.segmented)
        }
        .padding(14)
        .background(Color(red: 0.06, green: 0.10, blue: 0.17))
        .clipShape(RoundedRectangle(cornerRadius: 14))
    }

    private var searchAndQuickPoiCard: some View {
        VStack(alignment: .leading, spacing: 12) {
            HStack(spacing: 8) {
                TextField("Tìm địa điểm hoặc dán link Google Maps...", text: $vm.searchQuery)
                    .textInputAutocapitalization(.never)
                    .padding(11)
                    .background(Color.white.opacity(0.07))
                    .clipShape(RoundedRectangle(cornerRadius: 10))

                Button {
                    if let clip = UIPasteboard.general.string {
                        vm.searchQuery = clip
                    }
                } label: {
                    Image(systemName: "doc.on.clipboard")
                        .padding(11)
                        .background(Color.cyan.opacity(0.16))
                        .foregroundStyle(.cyan)
                        .clipShape(RoundedRectangle(cornerRadius: 10))
                }
            }

            // 1-Tap Quick Rider Stops
            ScrollView(.horizontal, showsIndicators: false) {
                HStack(spacing: 8) {
                    quickChip("Cây xăng", icon: "fuelpump.fill", query: "Trạm xăng gần đây")
                    quickChip("Trạm sạc", icon: "bolt.car.fill", query: "Trạm sạc xe điện")
                    quickChip("Gửi xe", icon: "parkingsign.circle.fill", query: "Bãi giữ xe")
                    quickChip("Nhà thuốc", icon: "cross.case.fill", query: "Nhà thuốc")
                    quickChip("Sửa xe", icon: "wrench.and.screwdriver.fill", query: "Tiệm sửa xe máy")
                }
            }

            if !vm.bannerNotice.isEmpty {
                Text(vm.bannerNotice)
                    .font(.caption)
                    .foregroundStyle(.mint)
            }

            Button {
                Task { await vm.startRouteFromInput() }
            } label: {
                HStack {
                    if vm.isLoadingCorridor {
                        ProgressView().tint(.black)
                    } else {
                        Image(systemName: "paperplane.fill")
                    }
                    Text(vm.isLoadingCorridor ? "Đang tải bản đồ thực & camera..." : "Bắt đầu dẫn đường lên Band 9 Pro")
                        .font(.subheadline.bold())
                }
                .frame(maxWidth: .infinity)
                .padding(.vertical, 13)
                .background(LinearGradient(colors: [.cyan, .mint], startPoint: .leading, endPoint: .trailing))
                .foregroundStyle(.black)
                .clipShape(RoundedRectangle(cornerRadius: 12))
            }
        }
        .padding(15)
        .background(Color(red: 0.06, green: 0.10, blue: 0.17))
        .clipShape(RoundedRectangle(cornerRadius: 16))
    }

    private func quickChip(_ title: String, icon: String, query: String) -> some View {
        Button {
            Task { await vm.quickSearchNearby(query) }
        } label: {
            Label(title, systemImage: icon)
                .font(.caption.bold())
                .padding(.horizontal, 11)
                .padding(.vertical, 7)
                .background(Color.white.opacity(0.08))
                .foregroundStyle(.white)
                .clipShape(Capsule())
        }
    }

    private var liveSafetyTelemetryCard: some View {
        VStack(alignment: .leading, spacing: 12) {
            HStack {
                VStack(alignment: .leading, spacing: 4) {
                    Text(vm.nextRoadName)
                        .font(.headline)
                    Text("Còn \(Int(vm.distanceToNextTurn)) m tới ngã rẽ • ETA \(vm.etaString)")
                        .font(.caption)
                        .foregroundStyle(.cyan)
                }
                Spacer()
                VStack(alignment: .trailing) {
                    Text("\(Int(vm.currentSpeedKmh)) km/h")
                        .font(.title3.bold())
                        .foregroundStyle(Int(vm.currentSpeedKmh) > vm.speedLimitKmh ? .red : .mint)
                    Text("Giới hạn \(vm.speedLimitKmh) km/h")
                        .font(.caption2)
                        .foregroundStyle(.secondary)
                }
            }

            HStack(spacing: 8) {
                if let camD = vm.upcomingCameraDistance {
                    Label("Phạt nguội \(Int(camD))m", systemImage: "video.badge.waveform.fill")
                        .font(.caption.bold())
                        .padding(.horizontal, 10)
                        .padding(.vertical, 5)
                        .background(Color.orange.opacity(0.22))
                        .foregroundStyle(.orange)
                        .clipShape(Capsule())
                }
                if let tlD = vm.upcomingTrafficLightDistance {
                    Label("Đèn GT \(Int(tlD))m", systemImage: "light.beacon.max.fill")
                        .font(.caption.bold())
                        .padding(.horizontal, 10)
                        .padding(.vertical, 5)
                        .background(Color.mint.opacity(0.2))
                        .foregroundStyle(.mint)
                        .clipShape(Capsule())
                }
                Spacer()
                Text("Tile \(String(format: "%.1f", Double(vm.lastSceneBytes) / 1024.0)) KB")
                    .font(.caption2.monospaced())
                    .foregroundStyle(.secondary)
            }

            HStack(spacing: 10) {
                Button {
                    Task { await vm.pinCurrentLocationAsSpeedCamera() }
                } label: {
                    Label("+ Ghim Phạt Nguội", systemImage: "camera.metering.spot")
                        .font(.footnote.bold())
                        .frame(maxWidth: .infinity)
                        .padding(.vertical, 10)
                        .background(Color.orange.opacity(0.2))
                        .foregroundStyle(.orange)
                        .clipShape(RoundedRectangle(cornerRadius: 10))
                }

                Button(role: .destructive) {
                    vm.stopNavigation()
                } label: {
                    Text("Kết thúc")
                        .font(.footnote.bold())
                        .padding(.horizontal, 18)
                        .padding(.vertical, 10)
                        .background(Color.red.opacity(0.22))
                        .foregroundStyle(.red)
                        .clipShape(RoundedRectangle(cornerRadius: 10))
                }
            }
        }
        .padding(15)
        .background(Color(red: 0.05, green: 0.14, blue: 0.14))
        .clipShape(RoundedRectangle(cornerRadius: 16))
    }

    private var iphoneRouteMapPreview: some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack {
                Text("Bản đồ thực tế & Điểm cảnh báo trên tuyến")
                    .font(.caption.bold())
                    .foregroundStyle(.secondary)
                Spacer()
                Text("\(vm.corridorHazards.count) điểm Camera/Đèn GT")
                    .font(.caption2)
                    .foregroundStyle(.orange)
            }

            RoutePreviewMapRepresentable(
                routeCoords: vm.activeRouteCoordinates,
                hazards: vm.corridorHazards
            )
            .frame(height: 210)
            .clipShape(RoundedRectangle(cornerRadius: 14))
        }
        .padding(14)
        .background(Color(red: 0.06, green: 0.10, blue: 0.17))
        .clipShape(RoundedRectangle(cornerRadius: 16))
    }
}

struct RoutePreviewMapRepresentable: UIViewRepresentable {
    let routeCoords: [CLLocationCoordinate2D]
    let hazards: [OSMCorridorSafetyEngine.SafetyHazardNode]

    func makeUIView(context: Context) -> MKMapView {
        let map = MKMapView()
        map.delegate = context.coordinator
        map.showsUserLocation = true
        map.overrideUserInterfaceStyle = .dark
        return map
    }

    func updateUIView(_ map: MKMapView, context: Context) {
        map.removeOverlays(map.overlays)
        map.removeAnnotations(map.annotations.filter { !($0 is MKUserLocation) })

        if routeCoords.count >= 2 {
            let poly = MKPolyline(coordinates: routeCoords, count: routeCoords.count)
            map.addOverlay(poly)
            map.setVisibleMapRect(
                poly.boundingMapRect,
                edgePadding: UIEdgeInsets(top: 28, left: 28, bottom: 28, right: 28),
                animated: true
            )
        }

        for hz in hazards.prefix(60) {
            let ann = MKPointAnnotation()
            ann.coordinate = CLLocationCoordinate2D(latitude: hz.coordinate.latitude, longitude: hz.coordinate.longitude)
            ann.title = hz.label
            map.addAnnotation(ann)
        }
    }

    func makeCoordinator() -> Coordinator { Coordinator() }

    final class Coordinator: NSObject, MKMapViewDelegate {
        func mapView(_ mapView: MKMapView, rendererFor overlay: MKOverlay) -> MKOverlayRenderer {
            if let poly = overlay as? MKPolyline {
                let r = MKPolylineRenderer(polyline: poly)
                r.strokeColor = .systemCyan
                r.lineWidth = 4.5
                return r
            }
            return MKOverlayRenderer(overlay: overlay)
        }
    }
}

// MARK: - Tab 2: Xiaomi Band 9 Pro / 10 Pro / 11 Pro Pairing & RPK Installer

struct BandDeviceSetupTab: View {
    @ObservedObject var vm: NavigationViewModel
    @ObservedObject private var session: CoreBluetoothBandSession
    @State private var showFolderPicker = false
    @State private var discoveredKeys: [MiFitnessKeyExtractor.DiscoveredBandKey] = []

    init(vm: NavigationViewModel) {
        self.vm = vm
        self._session = ObservedObject(wrappedValue: vm.bandSession)
    }

    var body: some View {
        NavigationStack {
            ScrollView {
                VStack(spacing: 16) {
                    connectionCard
                    rpkOtaCard
                    coexistenceTipsCard
                }
                .padding(16)
            }
            .background(Color(red: 0.02, green: 0.04, blue: 0.08).ignoresSafeArea())
            .navigationTitle("Kết nối Band 9 Pro")
            .sheet(isPresented: $showFolderPicker) {
                MiFitnessFolderPicker { folderURL in
                    discoveredKeys = vm.importKeysFromMiFitnessFolder(folderURL)
                }
            }
        }
    }

    private var connectionCard: some View {
        VStack(alignment: .leading, spacing: 12) {
            HStack {
                Text(session.connectedBandName.isEmpty ? "Xiaomi Smart Band 9 Pro+" : session.connectedBandName)
                    .font(.headline)
                Spacer()
                if let bat = session.batteryPercent {
                    Text("Pin \(bat)%")
                        .font(.caption.bold())
                        .padding(.horizontal, 8)
                        .padding(.vertical, 4)
                        .background(Color.green.opacity(0.2))
                        .foregroundStyle(.green)
                        .clipShape(Capsule())
                }
            }

            Text(session.statusMessage)
                .font(.caption)
                .foregroundStyle(.secondary)

            HStack(spacing: 8) {
                SecureField("AuthKey 32 ký tự hex", text: $vm.authKeyInput)
                    .textInputAutocapitalization(.never)
                    .autocorrectionDisabled()
                    .font(.system(.footnote, design: .monospaced))
                    .padding(10)
                    .background(Color.white.opacity(0.07))
                    .clipShape(RoundedRectangle(cornerRadius: 10))

                Button {
                    showFolderPicker = true
                } label: {
                    Label("Lấy từ Tệp", systemImage: "folder.fill.badge.gearshape")
                        .font(.footnote.bold())
                        .padding(.horizontal, 12)
                        .padding(.vertical, 10)
                        .background(Color.cyan.opacity(0.18))
                        .foregroundStyle(.cyan)
                        .clipShape(RoundedRectangle(cornerRadius: 10))
                }
            }

            ForEach(discoveredKeys) { item in
                Button {
                    vm.authKeyInput = item.hexKey
                } label: {
                    HStack {
                        Text(item.name).font(.caption.bold())
                        Text("(\(item.macSuffix))").font(.caption2).foregroundStyle(.secondary)
                        Spacer()
                        if item.isProBand {
                            Text("BAND PRO")
                                .font(.caption2.bold())
                                .foregroundStyle(.black)
                                .padding(.horizontal, 6)
                                .padding(.vertical, 2)
                                .background(Color.cyan)
                                .clipShape(Capsule())
                        }
                    }
                }
            }

            HStack(spacing: 10) {
                Button {
                    vm.connectBand()
                } label: {
                    Text(session.phase == .disconnected || session.phase == .error ? "Kết nối Band Pro" : session.phase.rawValue)
                        .font(.subheadline.bold())
                        .frame(maxWidth: .infinity)
                        .padding(.vertical, 12)
                        .background(Color.cyan)
                        .foregroundStyle(.black)
                        .clipShape(RoundedRectangle(cornerRadius: 12))
                }

                if session.phase != .disconnected {
                    Button {
                        session.disconnectCleanly()
                    } label: {
                        Text("Nhả cho Mi Fitness")
                            .font(.footnote.bold())
                            .padding(.horizontal, 12)
                            .padding(.vertical, 12)
                            .background(Color.white.opacity(0.1))
                            .foregroundStyle(.white)
                            .clipShape(RoundedRectangle(cornerRadius: 12))
                    }
                }
            }
        }
        .padding(16)
        .background(Color(red: 0.06, green: 0.10, blue: 0.17))
        .clipShape(RoundedRectangle(cornerRadius: 16))
    }

    private var rpkOtaCard: some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack {
                Text("ProBand Map 2.0 (.rpk)")
                    .font(.subheadline.bold())
                Spacer()
                Text(session.installedRpkVersion >= 2 ? "v2.0 Đã cài" : (session.isRpkInstalled ? "Cần lên v2.0" : "Chưa cài"))
                    .font(.caption.bold())
                    .foregroundStyle(session.installedRpkVersion >= 2 ? .mint : .orange)
            }

            if session.phase == .installingRpk {
                ProgressView(value: session.rpkInstallProgress)
                    .tint(.mint)
            }

            HStack(spacing: 10) {
                Button {
                    vm.installBundledBandApp()
                } label: {
                    Text(session.installedRpkVersion >= 2 ? "Cài lại ProBand Map 2.0" : "Đẩy ProBand Map 2.0 lên Band Pro")
                        .font(.footnote.bold())
                        .frame(maxWidth: .infinity)
                        .padding(.vertical, 11)
                        .background(Color.mint.opacity(0.2))
                        .foregroundStyle(.mint)
                        .clipShape(RoundedRectangle(cornerRadius: 10))
                }

                if session.isRpkInstalled {
                    Button {
                        session.launchMapAppOnWrist()
                    } label: {
                        Text("Mở trên tay")
                            .font(.footnote.bold())
                            .padding(.horizontal, 14)
                            .padding(.vertical, 11)
                            .background(Color.white.opacity(0.1))
                            .foregroundStyle(.white)
                            .clipShape(RoundedRectangle(cornerRadius: 10))
                    }
                }
            }
        }
        .padding(16)
        .background(Color(red: 0.06, green: 0.10, blue: 0.17))
        .clipShape(RoundedRectangle(cornerRadius: 16))
    }

    private var coexistenceTipsCard: some View {
        VStack(alignment: .leading, spacing: 8) {
            Label("Mẹo dùng mượt với Mi Fitness gốc trên iPhone", systemImage: "checkmark.shield.fill")
                .font(.footnote.bold())
                .foregroundStyle(.cyan)
            Text("1. Giữ nguyên ghép đôi Band 9 Pro trong Mi Fitness (không hủy ghép đôi).\n2. Trước khi chạy xe, vuốt đóng Mi Fitness ở màn hình đa nhiệm rồi bấm Kết nối trong ProBandNav.\n3. Khi đi tới nơi, bấm 'Nhả cho Mi Fitness' để đồng bộ sức khỏe bình thường.")
                .font(.caption)
                .foregroundStyle(.secondary)
        }
        .padding(16)
        .background(Color(red: 0.06, green: 0.10, blue: 0.17))
        .clipShape(RoundedRectangle(cornerRadius: 16))
    }
}

// MARK: - Tab 3: Smart Haptics, Phạt Nguội Alerts & Battery/Thermal Optimization

struct SafetyAndEcoSettingsTab: View {
    @ObservedObject var vm: NavigationViewModel

    var body: some View {
        NavigationStack {
            Form {
                Section("Cảnh báo thông minh & Rung trên cổ tay") {
                    Toggle("Bật Rung cảnh báo tổng", isOn: $vm.riderSettings.masterVibrate)
                    Toggle("Cảnh báo Camera Phạt Nguội (Rung 3 nhịp trước 330m)", isOn: $vm.riderSettings.vibrateCamera)
                    Toggle("Cảnh báo Cột đèn giao thông (Rung nhẹ trước 140m)", isOn: $vm.riderSettings.vibrateTrafficLight)
                    Toggle("Cảnh báo Vượt tốc độ cho phép", isOn: $vm.riderSettings.vibrateSpeed)
                    Toggle("Rung báo trước ngã rẽ (200m & 60m)", isOn: $vm.riderSettings.vibrateTurns)
                    Stepper("Dung sai quá tốc độ: +\(vm.riderSettings.speedToleranceKmh) km/h", value: $vm.riderSettings.speedToleranceKmh, in: 0...10)
                    Toggle("Tự động phóng to bản đồ khi vào ngã rẽ", isOn: $vm.riderSettings.autoIntersectionZoom)
                }

                Section("Giữ sáng liên tục, Mát máy & Tiết kiệm Pin Band 9 Pro") {
                    Toggle("Sáng liên tục + Tự hạ sáng Eco đoạn thẳng", isOn: $vm.riderSettings.ecoDimmer)
                    VStack(alignment: .leading) {
                        Text("Độ sáng Eco đoạn thẳng: \(vm.riderSettings.ecoBrightness)/255")
                            .font(.caption)
                        Slider(
                            value: Binding(
                                get: { Double(vm.riderSettings.ecoBrightness) },
                                set: { vm.riderSettings.ecoBrightness = Int($0) }
                            ),
                            in: 55...150,
                            step: 5
                        )
                    }
                    VStack(alignment: .leading) {
                        Text("Độ sáng khi sắp rẽ / có Phạt nguội: \(vm.riderSettings.activeBrightness)/255")
                            .font(.caption)
                        Slider(
                            value: Binding(
                                get: { Double(vm.riderSettings.activeBrightness) },
                                set: { vm.riderSettings.activeBrightness = Int($0) }
                            ),
                            in: 140...255,
                            step: 5
                        )
                    }
                    Toggle("Dùng thêm GPS độc lập trên Band 9 Pro (Tắt = Mát máy & giảm 65% hao pin)", isOn: $vm.riderSettings.useBandGnssBackup)
                }
            }
            .navigationTitle("Cảnh báo & Tối ưu Pin")
        }
    }
}

struct MiFitnessFolderPicker: UIViewControllerRepresentable {
    let onPick: (URL) -> Void

    func makeUIViewController(context: Context) -> UIDocumentPickerViewController {
        let picker = UIDocumentPickerViewController(forOpeningContentTypes: [.folder])
        picker.delegate = context.coordinator
        picker.allowsMultipleSelection = false
        return picker
    }

    func updateUIViewController(_ uiViewController: UIDocumentPickerViewController, context: Context) {}

    func makeCoordinator() -> Coordinator { Coordinator(onPick: onPick) }

    final class Coordinator: NSObject, UIDocumentPickerDelegate {
        let onPick: (URL) -> Void
        init(onPick: @escaping (URL) -> Void) { self.onPick = onPick }

        func documentPicker(_ controller: UIDocumentPickerViewController, didPickDocumentsAt urls: [URL]) {
            if let first = urls.first { onPick(first) }
        }
    }
}
#endif
