#if os(iOS)
import SwiftUI
import UniformTypeIdentifiers
import MapKit
import UIKit
import ProBandNavCore

// MARK: - Luxury Automotive & Wearable Design System (PBNTheme)

enum PBNTheme {
    // Obsidian Titanium Surfaces
    static let canvasTop = Color(red: 0.055, green: 0.075, blue: 0.135)     // #0E1322
    static let canvasBottom = Color(red: 0.031, green: 0.039, blue: 0.063)  // #080A10
    static let cardTop = Color(red: 0.090, green: 0.110, blue: 0.169)       // #171C2B
    static let cardBottom = Color(red: 0.059, green: 0.073, blue: 0.114)    // #0F121D
    static let cardElevated = Color(red: 0.114, green: 0.137, blue: 0.208)  // #1D2335

    // Cohesive Brand Accents (Harmonized with Official AppIcon)
    static let sapphire = Color(red: 0.231, green: 0.510, blue: 0.965)      // #3B82F6
    static let sky = Color(red: 0.220, green: 0.741, blue: 0.973)           // #38BDF8
    static let emerald = Color(red: 0.063, green: 0.725, blue: 0.506)       // #10B981
    static let amber = Color(red: 0.961, green: 0.620, blue: 0.043)         // #F59E0B
    static let coral = Color(red: 0.957, green: 0.247, blue: 0.369)         // #F43F5E

    // Typography Hierarchy
    static let textPrimary = Color.white
    static let textSecondary = Color(red: 0.635, green: 0.686, blue: 0.784) // #A2AFC8
    static let textMuted = Color(red: 0.420, green: 0.475, blue: 0.580)     // #6B7994

    static var brandGradient: LinearGradient {
        LinearGradient(
            colors: [sapphire, emerald],
            startPoint: .topLeading,
            endPoint: .bottomTrailing
        )
    }

    static var primaryButtonGradient: LinearGradient {
        LinearGradient(
            colors: [
                Color(red: 0.196, green: 0.467, blue: 0.961),
                Color(red: 0.078, green: 0.682, blue: 0.565)
            ],
            startPoint: .leading,
            endPoint: .trailing
        )
    }

    static var cardSurfaceGradient: LinearGradient {
        LinearGradient(
            colors: [cardTop, cardBottom],
            startPoint: .topLeading,
            endPoint: .bottomTrailing
        )
    }

    static var cardBorderGradient: LinearGradient {
        LinearGradient(
            colors: [Color.white.opacity(0.14), Color.white.opacity(0.03)],
            startPoint: .topLeading,
            endPoint: .bottomTrailing
        )
    }
}

struct PBNCard<Content: View>: View {
    var padding: CGFloat = 18
    var accentBorder: Color? = nil
    @ViewBuilder let content: () -> Content

    var body: some View {
        content()
            .padding(padding)
            .frame(maxWidth: .infinity, alignment: .leading)
            .background(PBNTheme.cardSurfaceGradient)
            .clipShape(RoundedRectangle(cornerRadius: 22, style: .continuous))
            .overlay(
                RoundedRectangle(cornerRadius: 22, style: .continuous)
                    .stroke(
                        accentBorder.map {
                            LinearGradient(colors: [$0.opacity(0.55), $0.opacity(0.15)], startPoint: .topLeading, endPoint: .bottomTrailing)
                        } ?? PBNTheme.cardBorderGradient,
                        lineWidth: 1
                    )
            )
            .shadow(color: Color.black.opacity(0.32), radius: 14, x: 0, y: 8)
    }
}

struct PBNCanvasBackground: View {
    var body: some View {
        ZStack(alignment: .top) {
            PBNTheme.canvasBottom.ignoresSafeArea()
            RadialGradient(
                colors: [PBNTheme.sapphire.opacity(0.18), PBNTheme.canvasTop.opacity(0.5), .clear],
                center: .top,
                startRadius: 10,
                endRadius: 380
            )
            .ignoresSafeArea()
        }
    }
}

// MARK: - App Entry Point

@main
struct ProBandNavApp: App {
    @StateObject private var vm = NavigationViewModel()
    @Environment(\.scenePhase) private var scenePhase

    init() {
        let tabAppearance = UITabBarAppearance()
        tabAppearance.configureWithDefaultBackground()
        tabAppearance.backgroundEffect = UIBlurEffect(style: .systemUltraThinMaterialDark)
        tabAppearance.backgroundColor = UIColor(red: 0.04, green: 0.05, blue: 0.09, alpha: 0.88)

        let normalAttrs: [NSAttributedString.Key: Any] = [
            .foregroundColor: UIColor(red: 0.48, green: 0.54, blue: 0.65, alpha: 1.0)
        ]
        let selectedAttrs: [NSAttributedString.Key: Any] = [
            .foregroundColor: UIColor(red: 0.23, green: 0.68, blue: 0.96, alpha: 1.0)
        ]
        tabAppearance.stackedLayoutAppearance.normal.iconColor = UIColor(red: 0.48, green: 0.54, blue: 0.65, alpha: 1.0)
        tabAppearance.stackedLayoutAppearance.normal.titleTextAttributes = normalAttrs
        tabAppearance.stackedLayoutAppearance.selected.iconColor = UIColor(red: 0.23, green: 0.68, blue: 0.96, alpha: 1.0)
        tabAppearance.stackedLayoutAppearance.selected.titleTextAttributes = selectedAttrs

        UITabBar.appearance().standardAppearance = tabAppearance
        UITabBar.appearance().scrollEdgeAppearance = tabAppearance
    }

    var body: some Scene {
        WindowGroup {
            MainTabContainerView(vm: vm)
                .preferredColorScheme(.dark)
                .onChange(of: scenePhase) { newPhase in
                    if newPhase == .active {
                        vm.scanProBandNavDropFolder(silentIfEmpty: true)
                    }
                }
                .onOpenURL { url in
                    if url.isFileURL {
                        vm.selectedTab = 1
                        withAnimation(.spring(response: 0.34, dampingFraction: 0.82)) {
                            vm.importKeysFromPickedURLs([url], isTemporaryCopy: true)
                        }
                    } else if let comps = URLComponents(url: url, resolvingAgainstBaseURL: false),
                              let q = comps.queryItems?.first(where: { $0.name == "q" || $0.name == "url" })?.value {
                        vm.selectedTab = 0
                        vm.searchQuery = q
                        Task { await vm.startRouteFromInput() }
                    }
                }
        }
    }
}

/// Direct UIKit Document Picker presenter supporting both `asCopy: true` (copies `.zip` / `manifest.sqlite`
/// directly into the app sandbox, bypassing iOS `fileproviderd` Cocoa 257 bookmark restrictions on
/// sideloaded certificates) and `asCopy: false` (in-place folder picker for matching certs).
@MainActor
final class NativeDocumentPicker: NSObject, UIDocumentPickerDelegate {
    static let shared = NativeDocumentPicker()

    private var onPick: (([URL]) -> Void)?
    private var onError: ((String) -> Void)?
    private weak var activePicker: UIDocumentPickerViewController?

    func present(
        contentTypes: [UTType],
        asCopy: Bool,
        allowsMultipleSelection: Bool = false,
        onPick: @escaping ([URL]) -> Void,
        onError: @escaping (String) -> Void
    ) {
        guard let presenter = Self.topViewController() else {
            onError("Không thể mở cửa sổ Tệp trên màn hình hiện tại.")
            return
        }
        if let existing = activePicker {
            existing.dismiss(animated: false)
        }

        self.onPick = onPick
        self.onError = onError

        let picker = UIDocumentPickerViewController(forOpeningContentTypes: contentTypes, asCopy: asCopy)
        picker.delegate = self
        picker.allowsMultipleSelection = allowsMultipleSelection
        picker.shouldShowFileExtensions = true
        self.activePicker = picker

        presenter.present(picker, animated: true)
    }

    func documentPicker(_ controller: UIDocumentPickerViewController, didPickDocumentsAt urls: [URL]) {
        let callback = self.onPick
        self.onPick = nil
        self.onError = nil
        self.activePicker = nil
        if controller.presentingViewController != nil && !controller.isBeingDismissed {
            controller.dismiss(animated: true)
        }
        if !urls.isEmpty {
            callback?(urls)
        }
    }

    func documentPickerWasCancelled(_ controller: UIDocumentPickerViewController) {
        self.onPick = nil
        self.onError = nil
        self.activePicker = nil
    }

    private static func topViewController() -> UIViewController? {
        let scenes = UIApplication.shared.connectedScenes
            .compactMap { $0 as? UIWindowScene }
        let activeScene = scenes.first(where: { $0.activationState == .foregroundActive }) ?? scenes.first
        let keyWindow = activeScene?.windows.first(where: { $0.isKeyWindow }) ?? activeScene?.windows.first
        var top = keyWindow?.rootViewController
        while let presented = top?.presentedViewController {
            top = presented
        }
        return top
    }
}

struct MainTabContainerView: View {
    @ObservedObject var vm: NavigationViewModel

    var body: some View {
        TabView(selection: $vm.selectedTab) {
            RouteCockpitTab(vm: vm)
                .tabItem {
                    Label("Dẫn đường", systemImage: "location.north.line.fill")
                }
                .tag(0)

            BandDeviceSetupTab(vm: vm)
                .tabItem {
                    Label("Band 9 Pro", systemImage: "applewatch.radiowaves.left.and.right")
                }
                .tag(1)

            SafetyAndEcoSettingsTab(vm: vm)
                .tabItem {
                    Label("Cảnh báo & Pin", systemImage: "bolt.shield.fill")
                }
                .tag(2)
        }
        .tint(PBNTheme.sky)
    }
}

// MARK: - Brand Logo & Header Bar

struct BrandLogoBadge: View {
    var size: CGFloat = 44

    var body: some View {
        Group {
            if UIImage(named: "BrandLogo") != nil {
                Image("BrandLogo")
                    .resizable()
                    .interpolation(.high)
                    .scaledToFit()
            } else {
                ZStack {
                    RoundedRectangle(cornerRadius: size * 0.24, style: .continuous)
                        .fill(
                            LinearGradient(
                                colors: [PBNTheme.cardElevated, PBNTheme.canvasBottom],
                                startPoint: .topLeading,
                                endPoint: .bottomTrailing
                            )
                        )
                    Image(systemName: "location.north.line.fill")
                        .font(.system(size: size * 0.46, weight: .bold))
                        .foregroundStyle(PBNTheme.brandGradient)
                }
            }
        }
        .frame(width: size, height: size)
        .clipShape(RoundedRectangle(cornerRadius: size * 0.24, style: .continuous))
        .overlay(
            RoundedRectangle(cornerRadius: size * 0.24, style: .continuous)
                .stroke(Color.white.opacity(0.18), lineWidth: 0.8)
        )
        .shadow(color: PBNTheme.sapphire.opacity(0.28), radius: 8, x: 0, y: 4)
    }
}

struct BrandTopHeader: View {
    @ObservedObject var vm: NavigationViewModel
    @ObservedObject var session: CoreBluetoothBandSession

    private var isConnected: Bool {
        session.phase == .ready || session.phase == .streamingMap || session.phase == .installingRpk
    }

    var body: some View {
        HStack(spacing: 12) {
            BrandLogoBadge(size: 44)

            VStack(alignment: .leading, spacing: 2) {
                HStack(spacing: 6) {
                    Text("ProBandNav")
                        .font(.system(size: 22, weight: .bold, design: .rounded))
                        .foregroundColor(PBNTheme.textPrimary)
                    Text("2.5")
                        .font(.system(size: 11, weight: .bold, design: .rounded))
                        .padding(.horizontal, 7)
                        .padding(.vertical, 2)
                        .background(PBNTheme.sapphire.opacity(0.22))
                        .foregroundColor(PBNTheme.sky)
                        .clipShape(Capsule())
                }
                Text("XIAOMI BAND 9 PRO GLOBAL • REAL OSM")
                    .font(.system(size: 10, weight: .semibold))
                    .tracking(0.8)
                    .foregroundColor(PBNTheme.textMuted)
            }

            Spacer(minLength: 4)

            Button {
                withAnimation(.spring(response: 0.32, dampingFraction: 0.82)) {
                    vm.selectedTab = 1
                }
            } label: {
                HStack(spacing: 6) {
                    Circle()
                        .fill(isConnected ? PBNTheme.emerald : PBNTheme.amber)
                        .frame(width: 7, height: 7)
                        .shadow(color: (isConnected ? PBNTheme.emerald : PBNTheme.amber).opacity(0.8), radius: 4)

                    if isConnected {
                        Text(session.batteryPercent.map { "Band • \($0)%" } ?? "Đã kết nối")
                            .font(.system(size: 12, weight: .semibold, design: .rounded))
                            .foregroundColor(PBNTheme.emerald)
                    } else {
                        Text("Kết nối vòng")
                            .font(.system(size: 12, weight: .semibold, design: .rounded))
                            .foregroundColor(PBNTheme.textPrimary)
                        Image(systemName: "chevron.right")
                            .font(.system(size: 10, weight: .bold))
                            .foregroundColor(PBNTheme.textMuted)
                    }
                }
                .padding(.horizontal, 12)
                .padding(.vertical, 8)
                .background(PBNTheme.cardElevated.opacity(0.9))
                .clipShape(Capsule())
                .overlay(
                    Capsule().stroke(
                        (isConnected ? PBNTheme.emerald : Color.white).opacity(0.22),
                        lineWidth: 1
                    )
                )
            }
        }
    }
}

struct VietnameseSpeedLimitBadge: View {
    let limitKmh: Int
    var size: CGFloat = 44

    var body: some View {
        ZStack {
            Circle()
                .fill(Color.white)
            Circle()
                .stroke(PBNTheme.coral, lineWidth: size * 0.11)
                .padding(size * 0.055)
            Text("\(limitKmh)")
                .font(.system(size: size * 0.40, weight: .heavy, design: .rounded))
                .foregroundColor(.black)
        }
        .frame(width: size, height: size)
        .shadow(color: Color.black.opacity(0.35), radius: 6, x: 0, y: 3)
    }
}

// MARK: - Tab 1: Automotive Navigation Cockpit

struct RouteCockpitTab: View {
    @ObservedObject var vm: NavigationViewModel
    @ObservedObject private var session: CoreBluetoothBandSession

    init(vm: NavigationViewModel) {
        self.vm = vm
        self._session = ObservedObject(wrappedValue: vm.bandSession)
    }

    var body: some View {
        ZStack {
            PBNCanvasBackground()

            ScrollView(showsIndicators: false) {
                VStack(spacing: 16) {
                    BrandTopHeader(vm: vm, session: session)
                        .padding(.top, 6)

                    heroMapCockpitCard

                    if vm.isNavigating {
                        liveAutomotiveHudCard
                    }

                    destinationSearchCard
                }
                .padding(.horizontal, 16)
                .padding(.bottom, 28)
            }
        }
    }

    private var heroMapCockpitCard: some View {
        ZStack(alignment: .top) {
            RoutePreviewMapRepresentable(
                routeCoords: vm.activeRouteCoordinates,
                hazards: vm.corridorHazards
            )
            .frame(height: 304)
            .clipShape(RoundedRectangle(cornerRadius: 24, style: .continuous))
            .overlay(
                RoundedRectangle(cornerRadius: 24, style: .continuous)
                    .stroke(PBNTheme.cardBorderGradient, lineWidth: 1)
            )
            .shadow(color: Color.black.opacity(0.38), radius: 16, x: 0, y: 10)

            // Top Map Overlay: Vietnamese Speed Limit Sign + Real OSM Data Pill
            HStack(alignment: .top) {
                VietnameseSpeedLimitBadge(limitKmh: vm.speedLimitKmh, size: 46)

                Spacer()

                HStack(spacing: 6) {
                    Image(systemName: "sparkles")
                        .font(.system(size: 11, weight: .bold))
                        .foregroundColor(PBNTheme.sky)
                    Text(vm.realRoadCountInTile > 0 ? "\(vm.realRoadCountInTile) đường OSM thực" : "\(vm.corridorHazards.count) điểm Phạt nguội/Đèn GT")
                        .font(.system(size: 12, weight: .semibold, design: .rounded))
                        .foregroundColor(PBNTheme.textPrimary)
                }
                .padding(.horizontal, 12)
                .padding(.vertical, 7)
                .background(.ultraThinMaterial)
                .clipShape(Capsule())
                .overlay(Capsule().stroke(Color.white.opacity(0.14), lineWidth: 0.8))
            }
            .padding(14)

            // Bottom Floating Vehicle Mode Pills
            VStack {
                Spacer()
                HStack(spacing: 6) {
                    ForEach(FreeOSRMRoutingService.VehicleProfile.allCases) { profile in
                        let active = (vm.vehicleProfile == profile)
                        Button {
                            UISelectionFeedbackGenerator().selectionChanged()
                            withAnimation(.spring(response: 0.28, dampingFraction: 0.8)) {
                                vm.vehicleProfile = profile
                            }
                        } label: {
                            HStack(spacing: 5) {
                                Image(systemName: iconForVehicle(profile))
                                    .font(.system(size: 12, weight: .bold))
                                Text(shortTitleForVehicle(profile))
                                    .font(.system(size: 12.5, weight: .semibold, design: .rounded))
                            }
                            .padding(.horizontal, 12)
                            .padding(.vertical, 9)
                            .frame(maxWidth: .infinity)
                            .background(
                                Group {
                                    if active {
                                        PBNTheme.primaryButtonGradient
                                    } else {
                                        Color.clear
                                    }
                                }
                            )
                            .foregroundColor(active ? .white : PBNTheme.textSecondary)
                            .clipShape(Capsule())
                        }
                    }
                }
                .padding(5)
                .background(.ultraThinMaterial)
                .clipShape(Capsule())
                .overlay(Capsule().stroke(Color.white.opacity(0.14), lineWidth: 0.8))
                .padding(.horizontal, 12)
                .padding(.bottom, 12)
            }
        }
        .frame(height: 304)
    }

    private func iconForVehicle(_ profile: FreeOSRMRoutingService.VehicleProfile) -> String {
        switch profile {
        case .motorbike: return "scooter"
        case .car: return "car.fill"
        case .bicycle: return "bicycle"
        }
    }

    private func shortTitleForVehicle(_ profile: FreeOSRMRoutingService.VehicleProfile) -> String {
        switch profile {
        case .motorbike: return "Xe máy • Né CT"
        case .car: return "Ô tô"
        case .bicycle: return "Xe đạp"
        }
    }

    private var liveAutomotiveHudCard: some View {
        PBNCard(padding: 18, accentBorder: PBNTheme.emerald) {
            VStack(alignment: .leading, spacing: 14) {
                HStack(spacing: 14) {
                    ZStack {
                        RoundedRectangle(cornerRadius: 16, style: .continuous)
                            .fill(PBNTheme.brandGradient)
                            .frame(width: 54, height: 54)
                        Image(systemName: sfSymbolForManeuver(vm.nextManeuver))
                            .font(.system(size: 24, weight: .bold))
                            .foregroundColor(.white)
                    }
                    .shadow(color: PBNTheme.sapphire.opacity(0.35), radius: 8, x: 0, y: 4)

                    VStack(alignment: .leading, spacing: 3) {
                        HStack(alignment: .firstTextBaseline, spacing: 8) {
                            Text(formatMeters(vm.distanceToNextTurn))
                                .font(.system(size: 26, weight: .heavy, design: .rounded))
                                .foregroundColor(PBNTheme.textPrimary)
                            Text("• ETA \(vm.etaString)")
                                .font(.system(size: 13, weight: .semibold, design: .rounded))
                                .foregroundColor(PBNTheme.emerald)
                        }
                        Text(vm.nextRoadName)
                            .font(.system(size: 14, weight: .medium))
                            .foregroundColor(PBNTheme.textSecondary)
                            .lineLimit(2)
                    }

                    Spacer(minLength: 4)

                    VStack(alignment: .trailing, spacing: 2) {
                        let over = Int(vm.currentSpeedKmh.rounded()) > (vm.speedLimitKmh + vm.riderSettings.speedToleranceKmh)
                        Text("\(Int(vm.currentSpeedKmh.rounded()))")
                            .font(.system(size: 30, weight: .heavy, design: .rounded))
                            .foregroundColor(over ? PBNTheme.coral : PBNTheme.textPrimary)
                        Text("KM/H")
                            .font(.system(size: 10, weight: .bold))
                            .tracking(0.8)
                            .foregroundColor(PBNTheme.textMuted)
                    }
                }

                // Live Safety Hazard Pills
                HStack(spacing: 8) {
                    if let camD = vm.upcomingCameraDistance {
                        HStack(spacing: 5) {
                            Image(systemName: "video.fill")
                                .font(.system(size: 11, weight: .bold))
                            Text("Phạt nguội \(Int(camD))m")
                                .font(.system(size: 12, weight: .bold, design: .rounded))
                        }
                        .padding(.horizontal, 11)
                        .padding(.vertical, 6)
                        .background(PBNTheme.amber.opacity(0.2))
                        .foregroundColor(PBNTheme.amber)
                        .clipShape(Capsule())
                    }

                    if let tlD = vm.upcomingTrafficLightDistance {
                        HStack(spacing: 5) {
                            Image(systemName: "light.beacon.max.fill")
                                .font(.system(size: 11, weight: .bold))
                            Text("Đèn GT \(Int(tlD))m")
                                .font(.system(size: 12, weight: .bold, design: .rounded))
                        }
                        .padding(.horizontal, 11)
                        .padding(.vertical, 6)
                        .background(PBNTheme.emerald.opacity(0.18))
                        .foregroundColor(PBNTheme.emerald)
                        .clipShape(Capsule())
                    }

                    Spacer()

                    HStack(spacing: 5) {
                        Circle()
                            .fill(session.isEncryptedSessionReady ? PBNTheme.emerald : PBNTheme.amber)
                            .frame(width: 6, height: 6)
                        Text(session.isEncryptedSessionReady ? session.activeEngineBadge : "Chưa nối Band")
                            .font(.system(size: 11, weight: .bold, design: .rounded))
                            .foregroundColor(session.isEncryptedSessionReady ? PBNTheme.emerald : PBNTheme.amber)
                    }
                    .padding(.horizontal, 10)
                    .padding(.vertical, 5)
                    .background((session.isEncryptedSessionReady ? PBNTheme.emerald : PBNTheme.amber).opacity(0.14))
                    .clipShape(Capsule())
                }

                HStack(spacing: 8) {
                    Button {
                        Task { await vm.resendCurrentNavToBand() }
                    } label: {
                        HStack(spacing: 5) {
                            Image(systemName: "applewatch.radiowaves.left.and.right")
                            Text("Hiện lên Band")
                        }
                        .font(.system(size: 12.5, weight: .bold, design: .rounded))
                        .frame(maxWidth: .infinity)
                        .padding(.vertical, 12)
                        .background(PBNTheme.emerald.opacity(0.18))
                        .foregroundColor(PBNTheme.emerald)
                        .clipShape(RoundedRectangle(cornerRadius: 14, style: .continuous))
                        .overlay(
                            RoundedRectangle(cornerRadius: 14, style: .continuous)
                                .stroke(PBNTheme.emerald.opacity(0.36), lineWidth: 1)
                        )
                    }

                    Button {
                        UIImpactFeedbackGenerator(style: .medium).impactOccurred()
                        Task { await vm.pinCurrentLocationAsSpeedCamera() }
                    } label: {
                        HStack(spacing: 5) {
                            Image(systemName: "camera.fill")
                            Text("+Phạt Nguội")
                        }
                        .font(.system(size: 12.5, weight: .bold, design: .rounded))
                        .frame(maxWidth: .infinity)
                        .padding(.vertical, 12)
                        .background(PBNTheme.amber.opacity(0.16))
                        .foregroundColor(PBNTheme.amber)
                        .clipShape(RoundedRectangle(cornerRadius: 14, style: .continuous))
                        .overlay(
                            RoundedRectangle(cornerRadius: 14, style: .continuous)
                                .stroke(PBNTheme.amber.opacity(0.35), lineWidth: 1)
                        )
                    }

                    Button {
                        UIImpactFeedbackGenerator(style: .rigid).impactOccurred()
                        vm.stopNavigation()
                    } label: {
                        Text("Dừng")
                            .font(.system(size: 12.5, weight: .bold, design: .rounded))
                            .padding(.horizontal, 16)
                            .padding(.vertical, 12)
                            .background(PBNTheme.coral.opacity(0.18))
                            .foregroundColor(PBNTheme.coral)
                            .clipShape(RoundedRectangle(cornerRadius: 14, style: .continuous))
                            .overlay(
                                RoundedRectangle(cornerRadius: 14, style: .continuous)
                                    .stroke(PBNTheme.coral.opacity(0.35), lineWidth: 1)
                            )
                    }
                }
            }
        }
    }

    private var destinationSearchCard: some View {
        PBNCard(padding: 18) {
            VStack(alignment: .leading, spacing: 14) {
                HStack {
                    Text("LỘ TRÌNH THÔNG MINH")
                        .font(.system(size: 11, weight: .bold))
                        .tracking(1.0)
                        .foregroundColor(PBNTheme.textMuted)
                    Spacer()
                    Button {
                        if let clip = UIPasteboard.general.string, !clip.isEmpty {
                            UIImpactFeedbackGenerator(style: .light).impactOccurred()
                            vm.searchQuery = clip
                        }
                    } label: {
                        HStack(spacing: 4) {
                            Image(systemName: "doc.on.clipboard.fill")
                                .font(.system(size: 11))
                            Text("Dán link Google Maps")
                                .font(.system(size: 11.5, weight: .semibold, design: .rounded))
                        }
                        .padding(.horizontal, 10)
                        .padding(.vertical, 5)
                        .background(PBNTheme.sapphire.opacity(0.16))
                        .foregroundColor(PBNTheme.sky)
                        .clipShape(Capsule())
                    }
                }

                HStack(spacing: 10) {
                    Image(systemName: "magnifyingglass")
                        .font(.system(size: 15, weight: .semibold))
                        .foregroundColor(PBNTheme.sky)

                    TextField("Nhập địa chỉ hoặc dán link Google Maps...", text: $vm.searchQuery)
                        .textInputAutocapitalization(.never)
                        .font(.system(size: 15, weight: .medium))
                        .foregroundColor(PBNTheme.textPrimary)

                    if !vm.searchQuery.isEmpty {
                        Button {
                            vm.searchQuery = ""
                        } label: {
                            Image(systemName: "xmark.circle.fill")
                                .foregroundColor(PBNTheme.textMuted)
                        }
                    }
                }
                .padding(.horizontal, 14)
                .padding(.vertical, 13)
                .background(PBNTheme.canvasBottom.opacity(0.75))
                .clipShape(RoundedRectangle(cornerRadius: 15, style: .continuous))
                .overlay(
                    RoundedRectangle(cornerRadius: 15, style: .continuous)
                        .stroke(Color.white.opacity(0.10), lineWidth: 1)
                )

                // Quick Rider Stops
                ScrollView(.horizontal, showsIndicators: false) {
                    HStack(spacing: 8) {
                        quickPoiPill("Cây xăng", icon: "fuelpump.fill", tint: PBNTheme.amber, query: "Trạm xăng gần đây")
                        quickPoiPill("Trạm sạc", icon: "bolt.car.fill", tint: PBNTheme.emerald, query: "Trạm sạc xe điện")
                        quickPoiPill("Gửi xe", icon: "parkingsign.circle.fill", tint: PBNTheme.sky, query: "Bãi giữ xe")
                        quickPoiPill("Sửa xe", icon: "wrench.and.screwdriver.fill", tint: PBNTheme.coral, query: "Tiệm sửa xe máy")
                        quickPoiPill("Nhà thuốc", icon: "cross.case.fill", tint: PBNTheme.emerald, query: "Nhà thuốc")
                    }
                }

                if !vm.bannerNotice.isEmpty {
                    HStack(spacing: 8) {
                        Image(systemName: "info.circle.fill")
                            .foregroundColor(PBNTheme.sky)
                        Text(vm.bannerNotice)
                            .font(.system(size: 12.5, weight: .medium))
                            .foregroundColor(PBNTheme.textSecondary)
                    }
                    .padding(.horizontal, 12)
                    .padding(.vertical, 9)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .background(PBNTheme.sapphire.opacity(0.12))
                    .clipShape(RoundedRectangle(cornerRadius: 12, style: .continuous))
                }

                Button {
                    UIImpactFeedbackGenerator(style: .medium).impactOccurred()
                    Task { await vm.startRouteFromInput() }
                } label: {
                    HStack(spacing: 8) {
                        if vm.isLoadingCorridor {
                            ProgressView()
                                .tint(.white)
                        } else {
                            Image(systemName: "location.north.fill")
                                .font(.system(size: 14, weight: .bold))
                        }
                        Text(vm.isLoadingCorridor ? "Đang tải lưới đường thực & camera..." : "Bắt đầu dẫn đường lên Band 9 Pro")
                            .font(.system(size: 15, weight: .bold, design: .rounded))
                    }
                    .frame(maxWidth: .infinity)
                    .padding(.vertical, 15)
                    .background(PBNTheme.primaryButtonGradient)
                    .foregroundColor(.white)
                    .clipShape(RoundedRectangle(cornerRadius: 16, style: .continuous))
                    .shadow(color: PBNTheme.sapphire.opacity(0.35), radius: 12, x: 0, y: 6)
                }
            }
        }
    }

    private func quickPoiPill(_ title: String, icon: String, tint: Color, query: String) -> some View {
        Button {
            UIImpactFeedbackGenerator(style: .light).impactOccurred()
            Task { await vm.quickSearchNearby(query) }
        } label: {
            HStack(spacing: 6) {
                Image(systemName: icon)
                    .font(.system(size: 11, weight: .semibold))
                    .foregroundColor(tint)
                Text(title)
                    .font(.system(size: 12.5, weight: .semibold, design: .rounded))
                    .foregroundColor(PBNTheme.textPrimary)
            }
            .padding(.horizontal, 12)
            .padding(.vertical, 8)
            .background(PBNTheme.cardElevated.opacity(0.75))
            .clipShape(Capsule())
            .overlay(Capsule().stroke(Color.white.opacity(0.08), lineWidth: 1))
        }
    }

    private func sfSymbolForManeuver(_ code: String) -> String {
        switch code {
        case "left": return "arrow.turn.up.left"
        case "right": return "arrow.turn.up.right"
        case "slight_left": return "arrow.up.left"
        case "slight_right": return "arrow.up.right"
        case "uturn": return "arrow.uturn.down"
        case "roundabout": return "arrow.triangle.2.circlepath"
        case "arrive": return "flag.checkered"
        default: return "arrow.up"
        }
    }

    private func formatMeters(_ m: Double) -> String {
        if m >= 1000 {
            return String(format: "%.1f km", m / 1000.0)
        }
        return "\(max(0, Int(m.rounded()))) m"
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
        map.pointOfInterestFilter = .excludingAll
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
                edgePadding: UIEdgeInsets(top: 44, left: 32, bottom: 56, right: 32),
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
                r.strokeColor = UIColor(red: 0.23, green: 0.62, blue: 0.98, alpha: 0.96)
                r.lineWidth = 5.0
                return r
            }
            return MKOverlayRenderer(overlay: overlay)
        }
    }
}

// MARK: - Tab 2: Visual Xiaomi Band 9 Pro Studio & 3-Step Guided Setup

struct Band9ProHardwarePreview: View {
    let isConnected: Bool

    var body: some View {
        ZStack {
            // Outer Brushed Titanium Aluminum Frame (1.74" 336x480 0.7 aspect ratio)
            RoundedRectangle(cornerRadius: 24, style: .continuous)
                .fill(
                    LinearGradient(
                        colors: [
                            Color(red: 0.62, green: 0.67, blue: 0.76),
                            Color(red: 0.25, green: 0.29, blue: 0.36),
                            Color(red: 0.48, green: 0.53, blue: 0.62)
                        ],
                        startPoint: .topLeading,
                        endPoint: .bottomTrailing
                    )
                )
                .frame(width: 84, height: 120)
                .shadow(color: (isConnected ? PBNTheme.emerald : PBNTheme.sapphire).opacity(0.28), radius: 14, x: 0, y: 6)

            // True-Black 2.5D Curved AMOLED Display
            RoundedRectangle(cornerRadius: 20, style: .continuous)
                .fill(Color.black)
                .frame(width: 76, height: 112)
                .overlay(
                    VStack(spacing: 6) {
                        // Mini Turn Pill
                        HStack(spacing: 3) {
                            Image(systemName: "arrow.turn.up.right")
                                .font(.system(size: 8, weight: .bold))
                                .foregroundColor(PBNTheme.emerald)
                            Text("120m")
                                .font(.system(size: 8, weight: .bold, design: .rounded))
                                .foregroundColor(.white)
                        }
                        .padding(.horizontal, 7)
                        .padding(.vertical, 3)
                        .background(Color.white.opacity(0.10))
                        .clipShape(Capsule())
                        .padding(.top, 7)

                        // Mini Glowing Route Canvas
                        ZStack {
                            Circle()
                                .stroke(PBNTheme.sapphire.opacity(0.24), lineWidth: 1)
                                .frame(width: 44, height: 44)
                            Image(systemName: "location.north.line.fill")
                                .font(.system(size: 24, weight: .bold))
                                .foregroundStyle(PBNTheme.brandGradient)
                        }
                        .frame(maxHeight: .infinity)

                        // Mini Bottom Speed Bar
                        HStack(spacing: 4) {
                            VietnameseSpeedLimitBadge(limitKmh: 50, size: 15)
                            Text("44 km/h")
                                .font(.system(size: 8, weight: .bold, design: .rounded))
                                .foregroundColor(PBNTheme.sky)
                        }
                        .padding(.bottom, 7)
                    }
                )
                .overlay(
                    RoundedRectangle(cornerRadius: 20, style: .continuous)
                        .stroke(Color.white.opacity(0.16), lineWidth: 0.7)
                )
        }
    }
}

struct BandDeviceSetupTab: View {
    @ObservedObject var vm: NavigationViewModel
    @ObservedObject private var session: CoreBluetoothBandSession

    @State private var showManualKeyEntry = false
    @State private var showBleDiagnostics = false

    init(vm: NavigationViewModel) {
        self.vm = vm
        self._session = ObservedObject(wrappedValue: vm.bandSession)
    }

    private var hasValidKey: Bool {
        MiFitnessKeyExtractor.normalizeHexKey(vm.authKeyInput) != nil
    }

    private var isBleConnected: Bool {
        session.phase == .ready || session.phase == .streamingMap || session.phase == .installingRpk
    }

    var body: some View {
        ZStack {
            PBNCanvasBackground()

            ScrollView(showsIndicators: false) {
                VStack(spacing: 16) {
                    wearableHeroCard
                    step1ExtractKeyCard
                    step2BleConnectCard
                    displayEngineModeCard
                    step3InstallRpkCard
                    bleDiagnosticsCard
                }
                .padding(.horizontal, 16)
                .padding(.top, 10)
                .padding(.bottom, 30)
            }
        }
    }

    private func openMiFitnessPicker(types: [UTType], asCopy: Bool, multiSelect: Bool = false) {
        UIImpactFeedbackGenerator(style: .medium).impactOccurred()
        NativeDocumentPicker.shared.present(
            contentTypes: types,
            asCopy: asCopy,
            allowsMultipleSelection: multiSelect,
            onPick: { urls in
                withAnimation(.spring(response: 0.34, dampingFraction: 0.82)) {
                    vm.importKeysFromPickedURLs(urls, isTemporaryCopy: asCopy)
                }
            },
            onError: { msg in
                withAnimation {
                    vm.keyImportSucceeded = false
                    vm.keyImportFeedback = msg
                }
            }
        )
    }

    private var wearableHeroCard: some View {
        PBNCard(padding: 18, accentBorder: isBleConnected ? PBNTheme.emerald : nil) {
            HStack(spacing: 18) {
                Band9ProHardwarePreview(isConnected: isBleConnected)

                VStack(alignment: .leading, spacing: 8) {
                    HStack(spacing: 6) {
                        Text(session.deviceModelCode.isEmpty ? "BAND 9 PRO GLOBAL" : session.deviceModelCode.uppercased())
                            .font(.system(size: 10, weight: .bold))
                            .tracking(0.9)
                            .foregroundColor(PBNTheme.sky)
                        if !session.firmwareVersion.isEmpty {
                            Text("• FW \(session.firmwareVersion)")
                                .font(.system(size: 10, weight: .semibold, design: .monospaced))
                                .foregroundColor(PBNTheme.textMuted)
                        }
                        if let bat = session.batteryPercent {
                            Text("• \(bat)%")
                                .font(.system(size: 10, weight: .bold, design: .rounded))
                                .foregroundColor(PBNTheme.emerald)
                        }
                    }

                    Text(session.connectedBandName.isEmpty ? "Xiaomi Smart Band 9 Pro" : session.connectedBandName)
                        .font(.system(size: 19, weight: .bold, design: .rounded))
                        .foregroundColor(PBNTheme.textPrimary)

                    Text(session.statusMessage)
                        .font(.system(size: 12.5, weight: .medium))
                        .foregroundColor(PBNTheme.textSecondary)
                        .fixedSize(horizontal: false, vertical: true)

                    HStack(spacing: 8) {
                        statusPill(
                            title: hasValidKey ? "Đã có khóa" : "Chưa có khóa",
                            ok: hasValidKey
                        )
                        statusPill(
                            title: isBleConnected ? session.activeEngineBadge : "Chưa kết nối",
                            ok: isBleConnected
                        )
                    }
                }
            }
        }
    }

    private func statusPill(title: String, ok: Bool) -> some View {
        HStack(spacing: 5) {
            Image(systemName: ok ? "checkmark.circle.fill" : "circle.dotted")
                .font(.system(size: 11, weight: .bold))
            Text(title)
                .font(.system(size: 11, weight: .semibold, design: .rounded))
        }
        .padding(.horizontal, 9)
        .padding(.vertical, 5)
        .background((ok ? PBNTheme.emerald : Color.white).opacity(ok ? 0.16 : 0.06))
        .foregroundColor(ok ? PBNTheme.emerald : PBNTheme.textMuted)
        .clipShape(Capsule())
    }

    private var step1ExtractKeyCard: some View {
        PBNCard(padding: 18, accentBorder: vm.keyImportSucceeded == false ? PBNTheme.amber : (hasValidKey ? PBNTheme.emerald.opacity(0.6) : nil)) {
            VStack(alignment: .leading, spacing: 14) {
                stepHeader(
                    number: 1,
                    done: hasValidKey,
                    title: "Lấy khóa bảo mật từ Mi Fitness",
                    subtitle: "Chỉ cần thực hiện 1 lần duy nhất ngay trên iPhone, giữ nguyên ghép đôi gốc."
                )

                // Automatic Sideload Bundle-ID Mismatch Diagnostic (Explains iOS Cocoa 257 "Open" lock)
                if vm.provisioningHealth.hasBundleIdMismatch, let certNote = vm.provisioningHealth.summaryNote, !hasValidKey {
                    HStack(alignment: .top, spacing: 10) {
                        Image(systemName: "checkmark.shield.fill")
                            .font(.system(size: 16, weight: .bold))
                            .foregroundColor(PBNTheme.sky)
                            .padding(.top, 1)
                        Text(certNote)
                            .font(.system(size: 12, weight: .medium))
                            .foregroundColor(PBNTheme.textSecondary)
                            .fixedSize(horizontal: false, vertical: true)
                    }
                    .padding(12)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .background(PBNTheme.sapphire.opacity(0.14))
                    .clipShape(RoundedRectangle(cornerRadius: 14, style: .continuous))
                    .overlay(
                        RoundedRectangle(cornerRadius: 14, style: .continuous)
                            .stroke(PBNTheme.sky.opacity(0.32), lineWidth: 1)
                    )
                }

                // Instant Loading / Diagnostic / Success Feedback Banner
                if vm.isImportingKeys {
                    HStack(spacing: 10) {
                        ProgressView()
                            .tint(PBNTheme.sky)
                        Text(vm.keyImportFeedback.isEmpty ? "Đang quét khóa bảo mật..." : vm.keyImportFeedback)
                            .font(.system(size: 12.5, weight: .semibold, design: .rounded))
                            .foregroundColor(PBNTheme.sky)
                    }
                    .padding(12)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .background(PBNTheme.sapphire.opacity(0.14))
                    .clipShape(RoundedRectangle(cornerRadius: 14, style: .continuous))
                } else if !vm.keyImportFeedback.isEmpty {
                    let ok = (vm.keyImportSucceeded == true)
                    HStack(alignment: .top, spacing: 10) {
                        Image(systemName: ok ? "checkmark.seal.fill" : "exclamationmark.triangle.fill")
                            .font(.system(size: 16, weight: .bold))
                            .foregroundColor(ok ? PBNTheme.emerald : PBNTheme.amber)
                            .padding(.top, 1)
                        Text(vm.keyImportFeedback)
                            .font(.system(size: 12.5, weight: .medium))
                            .foregroundColor(ok ? PBNTheme.textPrimary : PBNTheme.amber)
                            .fixedSize(horizontal: false, vertical: true)
                    }
                    .padding(12)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .background((ok ? PBNTheme.emerald : PBNTheme.amber).opacity(0.14))
                    .clipShape(RoundedRectangle(cornerRadius: 14, style: .continuous))
                    .overlay(
                        RoundedRectangle(cornerRadius: 14, style: .continuous)
                            .stroke((ok ? PBNTheme.emerald : PBNTheme.amber).opacity(0.35), lineWidth: 1)
                    )
                } else if hasValidKey {
                    HStack(spacing: 10) {
                        Image(systemName: "key.fill")
                            .foregroundColor(PBNTheme.emerald)
                        Text("Đã lưu khóa bảo mật (••••••••\(String(vm.authKeyInput.suffix(4)))) trong Keychain")
                            .font(.system(size: 12.5, weight: .semibold, design: .rounded))
                            .foregroundColor(PBNTheme.emerald)
                    }
                    .padding(12)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .background(PBNTheme.emerald.opacity(0.12))
                    .clipShape(RoundedRectangle(cornerRadius: 14, style: .continuous))
                }

                // Discovered Band List (if multiple devices found in Mi Fitness)
                if !vm.discoveredKeys.isEmpty {
                    VStack(spacing: 8) {
                        ForEach(vm.discoveredKeys) { item in
                            let selected = (vm.authKeyInput.lowercased() == item.hexKey.lowercased())
                            Button {
                                UISelectionFeedbackGenerator().selectionChanged()
                                vm.authKeyInput = item.hexKey
                            } label: {
                                HStack(spacing: 10) {
                                    Image(systemName: selected ? "checkmark.circle.fill" : "circle")
                                        .foregroundColor(selected ? PBNTheme.emerald : PBNTheme.textMuted)
                                    VStack(alignment: .leading, spacing: 2) {
                                        Text(item.name)
                                            .font(.system(size: 13.5, weight: .bold, design: .rounded))
                                            .foregroundColor(PBNTheme.textPrimary)
                                        Text("\(item.model) • \(item.maskedKey)")
                                            .font(.system(size: 11, weight: .medium, design: .monospaced))
                                            .foregroundColor(PBNTheme.textMuted)
                                    }
                                    Spacer()
                                    if item.isProBand {
                                        Text("BAND PRO")
                                            .font(.system(size: 10, weight: .heavy, design: .rounded))
                                            .padding(.horizontal, 8)
                                            .padding(.vertical, 4)
                                            .background(PBNTheme.brandGradient)
                                            .foregroundColor(.white)
                                            .clipShape(Capsule())
                                    }
                                }
                                .padding(11)
                                .background(PBNTheme.canvasBottom.opacity(0.65))
                                .clipShape(RoundedRectangle(cornerRadius: 13, style: .continuous))
                            }
                        }
                    }
                }

                // Method 1: Zero-Picker Native ProBandNav Drop Folder (100% Immune to iOS Sideload Cocoa 257!)
                VStack(alignment: .leading, spacing: 10) {
                    HStack(spacing: 6) {
                        Text("CÁCH 1 • KHUYÊN DÙNG (100% THÀNH CÔNG)")
                            .font(.system(size: 10.5, weight: .bold))
                            .tracking(0.6)
                            .foregroundColor(PBNTheme.emerald)
                        Spacer()
                        if vm.dropFolderItemCount > 0 {
                            Text("\(vm.dropFolderItemCount) mục sẵn sàng")
                                .font(.system(size: 10.5, weight: .bold, design: .rounded))
                                .padding(.horizontal, 8)
                                .padding(.vertical, 3)
                                .background(PBNTheme.emerald.opacity(0.2))
                                .foregroundColor(PBNTheme.emerald)
                                .clipShape(Capsule())
                        }
                    }

                    VStack(alignment: .leading, spacing: 6) {
                        miniStepRow("1", "Mở app Tệp → Trên iPhone của tôi → Mi Fitness → giữ MHWCahe chọn Sao chép")
                        miniStepRow("2", "Vào Trên iPhone của tôi → ProBandNav → bấm Dán")
                        miniStepRow("3", "Quay lại ProBandNav (tự động đọc khóa & tự dọn bản sao)")
                    }
                    .padding(11)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .background(PBNTheme.canvasBottom.opacity(0.65))
                    .clipShape(RoundedRectangle(cornerRadius: 13, style: .continuous))
                    .overlay(
                        RoundedRectangle(cornerRadius: 13, style: .continuous)
                            .stroke(Color.white.opacity(0.07), lineWidth: 1)
                    )

                    HStack(spacing: 10) {
                        Button {
                            vm.openAppleFilesApp()
                        } label: {
                            HStack(spacing: 6) {
                                Image(systemName: "folder.badge.gearshape")
                                    .font(.system(size: 14, weight: .bold))
                                Text("Mở ứng dụng Tệp")
                                    .font(.system(size: 13.5, weight: .bold, design: .rounded))
                            }
                            .frame(maxWidth: .infinity)
                            .padding(.vertical, 13)
                            .background(hasValidKey ? PBNTheme.cardElevated : Color.clear)
                            .background(
                                Group {
                                    if !hasValidKey { PBNTheme.primaryButtonGradient }
                                }
                            )
                            .foregroundColor(.white)
                            .clipShape(RoundedRectangle(cornerRadius: 14, style: .continuous))
                        }

                        Button {
                            UIImpactFeedbackGenerator(style: .medium).impactOccurred()
                            vm.scanProBandNavDropFolder(silentIfEmpty: false)
                        } label: {
                            HStack(spacing: 5) {
                                Image(systemName: "magnifyingglass.circle.fill")
                                    .font(.system(size: 14, weight: .semibold))
                                Text("Quét ngay")
                                    .font(.system(size: 13.5, weight: .bold, design: .rounded))
                            }
                            .padding(.horizontal, 14)
                            .padding(.vertical, 13)
                            .background(PBNTheme.emerald.opacity(0.18))
                            .foregroundColor(PBNTheme.emerald)
                            .clipShape(RoundedRectangle(cornerRadius: 14, style: .continuous))
                            .overlay(
                                RoundedRectangle(cornerRadius: 14, style: .continuous)
                                    .stroke(PBNTheme.emerald.opacity(0.35), lineWidth: 1)
                            )
                        }
                    }
                }

                Divider()
                    .background(Color.white.opacity(0.08))

                // Method 2: Direct Picker (`asCopy: true` for .zip / manifest.sqlite + in-place folder)
                VStack(alignment: .leading, spacing: 8) {
                    Text("CÁCH 2 • CHỌN TRỰC TIẾP TỆP .ZIP / SQLITE HOẶC THƯ MỤC")
                        .font(.system(size: 10.5, weight: .bold))
                        .tracking(0.6)
                        .foregroundColor(PBNTheme.textMuted)

                    HStack(spacing: 10) {
                        Button {
                            openMiFitnessPicker(
                                types: [.zip, .database, .data, .item],
                                asCopy: true,
                                multiSelect: true
                            )
                        } label: {
                            HStack(spacing: 6) {
                                Image(systemName: "doc.zipper")
                                    .font(.system(size: 13.5, weight: .bold))
                                Text("Chọn .zip / sqlite")
                                    .font(.system(size: 13, weight: .bold, design: .rounded))
                            }
                            .frame(maxWidth: .infinity)
                            .padding(.vertical, 12.5)
                            .background(PBNTheme.cardElevated)
                            .foregroundColor(PBNTheme.sky)
                            .clipShape(RoundedRectangle(cornerRadius: 14, style: .continuous))
                            .overlay(
                                RoundedRectangle(cornerRadius: 14, style: .continuous)
                                    .stroke(PBNTheme.sky.opacity(0.24), lineWidth: 1)
                            )
                        }

                        Button {
                            openMiFitnessPicker(
                                types: [.folder],
                                asCopy: false,
                                multiSelect: false
                            )
                        } label: {
                            HStack(spacing: 6) {
                                Image(systemName: "folder.fill")
                                    .font(.system(size: 13, weight: .semibold))
                                Text("Chọn thư mục")
                                    .font(.system(size: 13, weight: .semibold, design: .rounded))
                            }
                            .frame(maxWidth: .infinity)
                            .padding(.vertical, 12.5)
                            .background(PBNTheme.cardElevated)
                            .foregroundColor(PBNTheme.textSecondary)
                            .clipShape(RoundedRectangle(cornerRadius: 14, style: .continuous))
                        }
                    }
                }

                // Collapsible Manual Hex Entry
                Button {
                    withAnimation(.easeInOut(duration: 0.2)) {
                        showManualKeyEntry.toggle()
                    }
                } label: {
                    HStack(spacing: 5) {
                        Text(showManualKeyEntry ? "Ẩn nhập khóa thủ công" : "Hoặc tự dán khóa AuthKey 32 ký tự hex")
                            .font(.system(size: 12, weight: .medium))
                        Image(systemName: showManualKeyEntry ? "chevron.up" : "chevron.down")
                            .font(.system(size: 10, weight: .bold))
                    }
                    .foregroundColor(PBNTheme.textMuted)
                }

                if showManualKeyEntry {
                    HStack(spacing: 8) {
                        TextField("Nhập 32 ký tự hex (0-9, a-f)...", text: $vm.authKeyInput)
                            .textInputAutocapitalization(.never)
                            .autocorrectionDisabled()
                            .font(.system(size: 13, weight: .medium, design: .monospaced))
                            .foregroundColor(PBNTheme.textPrimary)

                        Text("\(vm.authKeyInput.trimmingCharacters(in: .whitespaces).count)/32")
                            .font(.system(size: 11, weight: .bold, design: .monospaced))
                            .foregroundColor(hasValidKey ? PBNTheme.emerald : PBNTheme.textMuted)
                    }
                    .padding(12)
                    .background(PBNTheme.canvasBottom.opacity(0.8))
                    .clipShape(RoundedRectangle(cornerRadius: 12, style: .continuous))
                    .overlay(
                        RoundedRectangle(cornerRadius: 12, style: .continuous)
                            .stroke(Color.white.opacity(0.1), lineWidth: 1)
                    )
                }
            }
        }
    }

    private func miniStepRow(_ num: String, _ text: String) -> some View {
        HStack(alignment: .top, spacing: 8) {
            Text(num)
                .font(.system(size: 10.5, weight: .heavy, design: .rounded))
                .foregroundColor(PBNTheme.sky)
                .frame(width: 18, height: 18)
                .background(PBNTheme.sapphire.opacity(0.2))
                .clipShape(Circle())
            Text(text)
                .font(.system(size: 12, weight: .medium))
                .foregroundColor(PBNTheme.textSecondary)
                .fixedSize(horizontal: false, vertical: true)
        }
    }

    private var step2BleConnectCard: some View {
        PBNCard(padding: 18, accentBorder: isBleConnected ? PBNTheme.emerald.opacity(0.55) : nil) {
            VStack(alignment: .leading, spacing: 14) {
                stepHeader(
                    number: 2,
                    done: isBleConnected,
                    title: "Kết nối kênh tốc độ cao BLE V2",
                    subtitle: "Vuốt đóng hẳn app Mi Fitness ở màn hình đa nhiệm trước khi bấm Kết nối. Khi đi tới nơi, bấm Nhả cho Mi Fitness để đồng bộ sức khỏe lại bình thường."
                )

                HStack(spacing: 10) {
                    Button {
                        vm.connectBand()
                    } label: {
                        HStack(spacing: 7) {
                            Image(systemName: "antenna.radiowaves.left.and.right")
                            Text(isBleConnected ? "Đã kết nối Band Pro" : "Kết nối Band 9 Pro")
                        }
                        .font(.system(size: 14, weight: .bold, design: .rounded))
                        .frame(maxWidth: .infinity)
                        .padding(.vertical, 14)
                        .background(
                            Group {
                                if isBleConnected {
                                    PBNTheme.emerald.opacity(0.22)
                                } else {
                                    PBNTheme.primaryButtonGradient
                                }
                            }
                        )
                        .foregroundColor(isBleConnected ? PBNTheme.emerald : .white)
                        .clipShape(RoundedRectangle(cornerRadius: 15, style: .continuous))
                    }

                    if session.phase != .disconnected {
                        Button {
                            UIImpactFeedbackGenerator(style: .light).impactOccurred()
                            session.disconnectCleanly()
                        } label: {
                            Text("Nhả Mi Fitness")
                                .font(.system(size: 13, weight: .semibold, design: .rounded))
                                .padding(.horizontal, 14)
                                .padding(.vertical, 14)
                                .background(PBNTheme.cardElevated)
                                .foregroundColor(PBNTheme.textSecondary)
                                .clipShape(RoundedRectangle(cornerRadius: 15, style: .continuous))
                        }
                    }
                }

                if session.miFitnessBackgroundWarning {
                    HStack(alignment: .top, spacing: 10) {
                        Image(systemName: "exclamationmark.triangle.fill")
                            .font(.system(size: 16, weight: .bold))
                            .foregroundColor(PBNTheme.coral)
                            .padding(.top, 1)
                        Text("Phát hiện app Mi Fitness vẫn đang chạy ngầm và vừa tranh kênh Bluetooth! Hãy vuốt đa nhiệm đóng hẳn Mi Fitness để kết nối ổn định 100%.")
                            .font(.system(size: 12, weight: .semibold))
                            .foregroundColor(PBNTheme.coral)
                            .fixedSize(horizontal: false, vertical: true)
                    }
                    .padding(11)
                    .background(PBNTheme.coral.opacity(0.14))
                    .clipShape(RoundedRectangle(cornerRadius: 13, style: .continuous))
                }

                HStack(spacing: 10) {
                    Button {
                        vm.testBandVibrationAndHud()
                    } label: {
                        HStack(spacing: 6) {
                            Image(systemName: "bell.and.waves.left.and.right.fill")
                                .font(.system(size: 13.5, weight: .bold))
                            Text("Test HUD BLE V2")
                                .font(.system(size: 13, weight: .bold, design: .rounded))
                        }
                        .frame(maxWidth: .infinity)
                        .padding(.vertical, 13)
                        .background(PBNTheme.amber.opacity(0.20))
                        .foregroundColor(PBNTheme.amber)
                        .clipShape(RoundedRectangle(cornerRadius: 14, style: .continuous))
                        .overlay(
                            RoundedRectangle(cornerRadius: 14, style: .continuous)
                                .stroke(PBNTheme.amber.opacity(0.45), lineWidth: 1)
                        )
                    }

                    Button {
                        vm.testIosAncsHudDirectly()
                    } label: {
                        HStack(spacing: 6) {
                            Image(systemName: "app.badge.fill")
                                .font(.system(size: 13.5, weight: .bold))
                            Text("Test ANCS iOS")
                                .font(.system(size: 13, weight: .bold, design: .rounded))
                        }
                        .frame(maxWidth: .infinity)
                        .padding(.vertical, 13)
                        .background(PBNTheme.emerald.opacity(0.20))
                        .foregroundColor(PBNTheme.emerald)
                        .clipShape(RoundedRectangle(cornerRadius: 14, style: .continuous))
                        .overlay(
                            RoundedRectangle(cornerRadius: 14, style: .continuous)
                                .stroke(PBNTheme.emerald.opacity(0.45), lineWidth: 1)
                        )
                    }
                }

                Text("• 'Test HUD BLE V2': bắn thẻ dẫn đường chuẩn Vela proto2 (đã bỏ lệnh 2/18 chấm tròn).\n• 'Test ANCS iOS': bắn qua Thông báo Hệ thống Apple → luôn hiện chữ Tiếng Việt trên Band 9 Pro (nhớ cho phép Thông báo & bật 'Thông báo ứng dụng → Khác' trong Mi Fitness).")
                    .font(.system(size: 11.5, weight: .medium))
                    .foregroundColor(PBNTheme.textMuted)
                    .fixedSize(horizontal: false, vertical: true)
            }
        }
    }

    private var displayEngineModeCard: some View {
        PBNCard(padding: 18) {
            VStack(alignment: .leading, spacing: 12) {
                HStack {
                    Text("CHẾ ĐỘ HIỂN THỊ TRÊN BAND 9 PRO QUỐC TẾ")
                        .font(.system(size: 10.5, weight: .bold))
                        .tracking(0.8)
                        .foregroundColor(PBNTheme.sky)
                    Spacer()
                    Text(vm.riderSettings.bandDisplayMode.shortBadgeVi)
                        .font(.system(size: 10.5, weight: .bold, design: .rounded))
                        .padding(.horizontal, 8)
                        .padding(.vertical, 3)
                        .background(PBNTheme.emerald.opacity(0.18))
                        .foregroundColor(PBNTheme.emerald)
                        .clipShape(Capsule())
                }

                ForEach(BandDisplayMode.allCases) { mode in
                    let selected = (vm.riderSettings.bandDisplayMode == mode)
                    Button {
                        UISelectionFeedbackGenerator().selectionChanged()
                        withAnimation(.spring(response: 0.26, dampingFraction: 0.82)) {
                            vm.riderSettings.bandDisplayMode = mode
                        }
                        if mode == .iosAncsUniversal {
                            Task { _ = await vm.requestAncsAuthorizationIfNeeded() }
                        }
                    } label: {
                        HStack(alignment: .top, spacing: 10) {
                            Image(systemName: selected ? "checkmark.circle.fill" : "circle")
                                .font(.system(size: 16, weight: .bold))
                                .foregroundColor(selected ? PBNTheme.emerald : PBNTheme.textMuted)
                                .padding(.top, 1)

                            VStack(alignment: .leading, spacing: 3) {
                                Text(mode.titleVi)
                                    .font(.system(size: 13.5, weight: .bold, design: .rounded))
                                    .foregroundColor(PBNTheme.textPrimary)
                                    .multilineTextAlignment(.leading)

                                Text(subtitleForDisplayMode(mode))
                                    .font(.system(size: 11.5, weight: .medium))
                                    .foregroundColor(PBNTheme.textMuted)
                                    .multilineTextAlignment(.leading)
                                    .fixedSize(horizontal: false, vertical: true)
                            }
                            Spacer(minLength: 0)
                        }
                        .padding(12)
                        .background(selected ? PBNTheme.emerald.opacity(0.11) : PBNTheme.canvasBottom.opacity(0.60))
                        .clipShape(RoundedRectangle(cornerRadius: 14, style: .continuous))
                        .overlay(
                            RoundedRectangle(cornerRadius: 14, style: .continuous)
                                .stroke(selected ? PBNTheme.emerald.opacity(0.40) : Color.white.opacity(0.06), lineWidth: 1)
                        )
                    }
                }

                Toggle(isOn: $vm.riderSettings.mirrorToIosAncsWhenRpkClosed) {
                    VStack(alignment: .leading, spacing: 2) {
                        Text("Đồng bộ thêm qua Thông báo Gốc iOS (ANCS)")
                            .font(.system(size: 13, weight: .bold, design: .rounded))
                            .foregroundColor(PBNTheme.textPrimary)
                        Text("Đảm bảo thẻ chữ dẫn đường Tiếng Việt luôn hiện trên Band 9 Pro ngay cả khi chưa mở RPK")
                            .font(.system(size: 11, weight: .medium))
                            .foregroundColor(PBNTheme.textMuted)
                    }
                }
                .tint(PBNTheme.emerald)
                .padding(.top, 4)
            }
        }
    }

    private func subtitleForDisplayMode(_ mode: BandDisplayMode) -> String {
        switch mode {
        case .hybridAuto:
            return "Khuyên dùng: Truyền bản đồ nền đen 60Hz khi bạn mở 'ProBand Map' trên đồng hồ; tự động đẩy thẻ dẫn đường Tiếng Việt khi ở mặt đồng hồ thường."
        case .nativeGlobalHudOnly:
            return "Truyền thẻ chữ Tiếng Việt trực tiếp qua BLE V2 (NotifyData proto2 chuẩn Vela), không cần mở RPK."
        case .iosAncsUniversal:
            return "Truyền qua kênh Thông báo Bluetooth chuẩn của iOS (ANCS) — hoạt động 100% kể cả khi bạn đang mở Mi Fitness chạy ngầm!"
        case .rpkMiniMapOnly:
            return "Chỉ truyền bản đồ OSM nền đen 60Hz vào ứng dụng 'ProBand Map' trên đồng hồ."
        }
    }

    private var step3InstallRpkCard: some View {
        PBNCard(padding: 18, accentBorder: session.bandAppReady ? PBNTheme.emerald : nil) {
            VStack(alignment: .leading, spacing: 14) {
                stepHeader(
                    number: 3,
                    done: session.installedRpkVersion >= 5 || session.bandAppReady,
                    title: "Cập nhật Bản đồ Mini RPK 2.5 (60Hz)",
                    subtitle: "Bản RPK 2.5 bổ sung lệnh getReadyState() để mở khoá kênh bản đồ 2 chiều ngay khi bạn mở 'ProBand Map' trên đồng hồ."
                )

                if session.bandAppReady {
                    HStack(spacing: 10) {
                        Image(systemName: "checkmark.seal.fill")
                            .foregroundColor(PBNTheme.emerald)
                        Text("🟢 Đã thông kênh Bản đồ 60Hz trực tiếp với ProBand Map trên màn hình Band 9 Pro!")
                            .font(.system(size: 12.5, weight: .bold, design: .rounded))
                            .foregroundColor(PBNTheme.emerald)
                    }
                    .padding(12)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .background(PBNTheme.emerald.opacity(0.14))
                    .clipShape(RoundedRectangle(cornerRadius: 14, style: .continuous))
                } else if session.isRpkInstalled {
                    HStack(alignment: .top, spacing: 10) {
                        Image(systemName: "hand.tap.fill")
                            .font(.system(size: 16, weight: .bold))
                            .foregroundColor(PBNTheme.sky)
                            .padding(.top, 1)
                        Text(session.installedRpkVersion >= 5
                             ? "ProBand Map v2.5 đã cài vào đồng hồ! Hãy vuốt danh sách ứng dụng trên màn hình Band 9 Pro và chạm mở 'ProBand Map' để xem Bản đồ nền đen 60Hz."
                             : "Đồng hồ đang có bản RPK cũ (v\(session.installedRpkVersion)) — Hãy bấm 'Nâng cấp ProBand Map 2.5' bên dưới rồi mở 'ProBand Map' trên đồng hồ!")
                            .font(.system(size: 12.5, weight: .semibold))
                            .foregroundColor(PBNTheme.textPrimary)
                            .fixedSize(horizontal: false, vertical: true)
                    }
                    .padding(12)
                    .background(PBNTheme.sapphire.opacity(0.16))
                    .clipShape(RoundedRectangle(cornerRadius: 14, style: .continuous))
                    .overlay(
                        RoundedRectangle(cornerRadius: 14, style: .continuous)
                            .stroke(PBNTheme.sky.opacity(0.38), lineWidth: 1)
                    )
                }

                if session.phase == .installingRpk {
                    VStack(alignment: .leading, spacing: 6) {
                        ProgressView(value: session.rpkInstallProgress)
                            .tint(PBNTheme.emerald)
                        Text("Đang truyền gói RPK 2.5 ổn định: \(Int(session.rpkInstallProgress * 100))%")
                            .font(.system(size: 11.5, weight: .semibold, design: .monospaced))
                            .foregroundColor(PBNTheme.emerald)
                    }
                }

                HStack(spacing: 10) {
                    Button {
                        vm.installBundledBandApp()
                    } label: {
                        HStack(spacing: 7) {
                            Image(systemName: "arrow.down.app.fill")
                            Text(session.installedRpkVersion >= 5 ? "Cài lại ProBand Map 2.5" : "Nâng cấp ProBand Map 2.5 lên Band")
                        }
                        .font(.system(size: 14, weight: .bold, design: .rounded))
                        .frame(maxWidth: .infinity)
                        .padding(.vertical, 13)
                        .background(PBNTheme.sapphire.opacity(0.22))
                        .foregroundColor(PBNTheme.sky)
                        .clipShape(RoundedRectangle(cornerRadius: 14, style: .continuous))
                        .overlay(
                            RoundedRectangle(cornerRadius: 14, style: .continuous)
                                .stroke(PBNTheme.sapphire.opacity(0.42), lineWidth: 1)
                        )
                    }

                    if session.isRpkInstalled {
                        Button {
                            UIImpactFeedbackGenerator(style: .light).impactOccurred()
                            session.launchMapAppOnWrist()
                        } label: {
                            Text("Gọi mở")
                                .font(.system(size: 13, weight: .bold, design: .rounded))
                                .padding(.horizontal, 15)
                                .padding(.vertical, 13)
                                .background(PBNTheme.cardElevated)
                                .foregroundColor(.white)
                                .clipShape(RoundedRectangle(cornerRadius: 14, style: .continuous))
                        }
                    }
                }
            }
        }
    }

    private var bleDiagnosticsCard: some View {
        PBNCard(padding: 16) {
            VStack(alignment: .leading, spacing: 10) {
                Button {
                    withAnimation(.easeInOut(duration: 0.2)) {
                        showBleDiagnostics.toggle()
                    }
                } label: {
                    HStack {
                        Image(systemName: "waveform.path.ecg.rectangle")
                            .font(.system(size: 14, weight: .semibold))
                            .foregroundColor(PBNTheme.sky)
                        Text("Nhật ký chẩn đoán BLE thực tế (\(session.diagnosticLog.count))")
                            .font(.system(size: 13, weight: .bold, design: .rounded))
                            .foregroundColor(PBNTheme.textSecondary)
                        Spacer()
                        Image(systemName: showBleDiagnostics ? "chevron.up" : "chevron.down")
                            .font(.system(size: 11, weight: .bold))
                            .foregroundColor(PBNTheme.textMuted)
                    }
                }

                if showBleDiagnostics {
                    if session.diagnosticLog.isEmpty {
                        Text("Chưa có gói tin nào. Hãy bấm Kết nối ở Bước 2 để xem phản hồi trực tiếp từ Band 9 Pro.")
                            .font(.system(size: 11.5, weight: .medium))
                            .foregroundColor(PBNTheme.textMuted)
                    } else {
                        VStack(alignment: .leading, spacing: 4) {
                            ForEach(Array(session.diagnosticLog.suffix(18).enumerated()), id: \.offset) { _, line in
                                Text(line)
                                    .font(.system(size: 11, weight: .medium, design: .monospaced))
                                    .foregroundColor(PBNTheme.textSecondary)
                                    .fixedSize(horizontal: false, vertical: true)
                            }
                        }
                        .padding(10)
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .background(PBNTheme.canvasBottom.opacity(0.85))
                        .clipShape(RoundedRectangle(cornerRadius: 12, style: .continuous))

                        HStack(spacing: 10) {
                            Button {
                                UIPasteboard.general.string = session.diagnosticExportText
                                UINotificationFeedbackGenerator().notificationOccurred(.success)
                            } label: {
                                HStack(spacing: 5) {
                                    Image(systemName: "doc.on.doc")
                                    Text("Sao chép nhật ký")
                                }
                                .font(.system(size: 12, weight: .semibold, design: .rounded))
                                .padding(.horizontal, 12)
                                .padding(.vertical, 8)
                                .background(PBNTheme.cardElevated)
                                .foregroundColor(PBNTheme.sky)
                                .clipShape(Capsule())
                            }

                            Button {
                                session.clearDiagnosticLog()
                            } label: {
                                Text("Xoá")
                                    .font(.system(size: 12, weight: .medium, design: .rounded))
                                    .padding(.horizontal, 12)
                                    .padding(.vertical, 8)
                                    .foregroundColor(PBNTheme.textMuted)
                            }
                        }
                    }
                }
            }
        }
    }

    private func stepHeader(number: Int, done: Bool, title: String, subtitle: String) -> some View {
        HStack(alignment: .top, spacing: 12) {
            ZStack {
                Circle()
                    .fill(done ? PBNTheme.emerald : PBNTheme.sapphire.opacity(0.22))
                    .frame(width: 28, height: 28)
                if done {
                    Image(systemName: "checkmark")
                        .font(.system(size: 12, weight: .heavy))
                        .foregroundColor(.black)
                } else {
                    Text("\(number)")
                        .font(.system(size: 13, weight: .heavy, design: .rounded))
                        .foregroundColor(PBNTheme.sky)
                }
            }

            VStack(alignment: .leading, spacing: 3) {
                Text(title)
                    .font(.system(size: 16, weight: .bold, design: .rounded))
                    .foregroundColor(PBNTheme.textPrimary)
                Text(subtitle)
                    .font(.system(size: 12.5, weight: .medium))
                    .foregroundColor(PBNTheme.textSecondary)
                    .fixedSize(horizontal: false, vertical: true)
            }
        }
    }
}

// MARK: - Tab 3: Luxury Custom Card Settings (Smart Haptics, Phạt Nguội & Eco-AMOLED)

struct SafetyAndEcoSettingsTab: View {
    @ObservedObject var vm: NavigationViewModel

    var body: some View {
        ZStack {
            PBNCanvasBackground()

            ScrollView(showsIndicators: false) {
                VStack(spacing: 16) {
                    settingsHeroHeader
                    hapticsAndAlertsCard
                    amoledAndThermalCard
                }
                .padding(.horizontal, 16)
                .padding(.top, 10)
                .padding(.bottom, 30)
            }
        }
    }

    private var settingsHeroHeader: some View {
        HStack(spacing: 12) {
            BrandLogoBadge(size: 38)
            VStack(alignment: .leading, spacing: 2) {
                Text("Cảnh báo & Tối ưu Pin")
                    .font(.system(size: 20, weight: .bold, design: .rounded))
                    .foregroundColor(PBNTheme.textPrimary)
                Text("Đồng bộ tức thì 2 chiều với Xiaomi Band 9 Pro")
                    .font(.system(size: 12, weight: .medium))
                    .foregroundColor(PBNTheme.textMuted)
            }
            Spacer()
        }
    }

    private var hapticsAndAlertsCard: some View {
        PBNCard(padding: 18) {
            VStack(alignment: .leading, spacing: 16) {
                Text("CẢNH BÁO GIAO THÔNG & RUNG CỔ TAY")
                    .font(.system(size: 11, weight: .bold))
                    .tracking(1.0)
                    .foregroundColor(PBNTheme.textMuted)

                modernToggleRow(
                    icon: "bell.badge.fill",
                    tint: PBNTheme.sky,
                    title: "Rung cảnh báo tổng trên vòng đeo",
                    subtitle: "Tắt để chuyển sang chế độ yên lặng chỉ hiển thị hình ảnh",
                    isOn: $vm.riderSettings.masterVibrate
                )

                Rectangle().fill(Color.white.opacity(0.07)).frame(height: 1)

                modernToggleRow(
                    icon: "video.fill",
                    tint: PBNTheme.amber,
                    title: "Camera Phạt Nguội (Rung 3 nhịp)",
                    subtitle: "Phát chuỗi rung Dài – Ngắn – Ngắn đặc trưng từ khoảng cách 330m",
                    isOn: $vm.riderSettings.vibrateCamera
                )

                modernToggleRow(
                    icon: "light.beacon.max.fill",
                    tint: PBNTheme.emerald,
                    title: "Cột đèn tín hiệu giao thông",
                    subtitle: "Báo trước 140m khi tiếp cận ngã tư có đèn tín hiệu trên lộ trình",
                    isOn: $vm.riderSettings.vibrateTrafficLight
                )

                modernToggleRow(
                    icon: "speedometer",
                    tint: PBNTheme.coral,
                    title: "Cảnh báo vượt tốc độ giới hạn",
                    subtitle: "So sánh GPS thực tế với biển tốc độ tối đa (maxspeed) của tuyến đường",
                    isOn: $vm.riderSettings.vibrateSpeed
                )

                // Custom Speed Tolerance Pill Stepper
                HStack {
                    VStack(alignment: .leading, spacing: 2) {
                        Text("Dung sai tốc độ cho phép")
                            .font(.system(size: 14, weight: .semibold, design: .rounded))
                            .foregroundColor(PBNTheme.textPrimary)
                        Text("Chỉ báo vượt tốc khi quá ngưỡng + dung sai")
                            .font(.system(size: 11.5))
                            .foregroundColor(PBNTheme.textMuted)
                    }
                    Spacer()
                    HStack(spacing: 10) {
                        Button {
                            if vm.riderSettings.speedToleranceKmh > 0 {
                                UISelectionFeedbackGenerator().selectionChanged()
                                vm.riderSettings.speedToleranceKmh -= 1
                            }
                        } label: {
                            Image(systemName: "minus")
                                .font(.system(size: 12, weight: .bold))
                                .frame(width: 28, height: 28)
                                .background(PBNTheme.cardElevated)
                                .foregroundColor(.white)
                                .clipShape(Circle())
                        }

                        Text("+\(vm.riderSettings.speedToleranceKmh) km/h")
                            .font(.system(size: 13.5, weight: .bold, design: .rounded))
                            .foregroundColor(PBNTheme.amber)
                            .frame(minWidth: 64)

                        Button {
                            if vm.riderSettings.speedToleranceKmh < 10 {
                                UISelectionFeedbackGenerator().selectionChanged()
                                vm.riderSettings.speedToleranceKmh += 1
                            }
                        } label: {
                            Image(systemName: "plus")
                                .font(.system(size: 12, weight: .bold))
                                .frame(width: 28, height: 28)
                                .background(PBNTheme.cardElevated)
                                .foregroundColor(.white)
                                .clipShape(Circle())
                        }
                    }
                }

                Divider().overlay(Color.white.opacity(0.06))

                modernToggleRow(
                    icon: "arrow.triangle.turn.up.right.diamond.fill",
                    tint: PBNTheme.sapphire,
                    title: "Rung báo rẽ & Tự phóng to giao lộ",
                    subtitle: "Rung nhẹ ở 200m, rung kép ở 60m và tự phóng cận cảnh ngã rẽ",
                    isOn: $vm.riderSettings.autoIntersectionZoom
                )
            }
        }
    }

    private var amoledAndThermalCard: some View {
        PBNCard(padding: 18) {
            VStack(alignment: .leading, spacing: 16) {
                Text("MÀN HÌNH LUÔN SÁNG & BẢO VỆ PIN BAND 9 PRO")
                    .font(.system(size: 11, weight: .bold))
                    .tracking(1.0)
                    .foregroundColor(PBNTheme.textMuted)

                modernToggleRow(
                    icon: "sun.max.fill",
                    tint: PBNTheme.emerald,
                    title: "Giữ sáng liên tục + Tự hạ sáng Eco",
                    subtitle: "Màn hình luôn sáng suốt chuyến đi, tự giảm sáng mát máy ở đoạn thẳng dài",
                    isOn: $vm.riderSettings.ecoDimmer
                )

                VStack(alignment: .leading, spacing: 8) {
                    HStack {
                        Text("Độ sáng Eco đoạn thẳng")
                            .font(.system(size: 13.5, weight: .semibold, design: .rounded))
                            .foregroundColor(PBNTheme.textPrimary)
                        Spacer()
                        Text("\(Int((Double(vm.riderSettings.ecoBrightness) / 255.0 * 100).rounded()))%")
                            .font(.system(size: 13, weight: .bold, design: .monospaced))
                            .foregroundColor(PBNTheme.emerald)
                    }
                    Slider(
                        value: Binding(
                            get: { Double(vm.riderSettings.ecoBrightness) },
                            set: { vm.riderSettings.ecoBrightness = Int($0) }
                        ),
                        in: 55...155,
                        step: 5
                    )
                    .tint(PBNTheme.emerald)
                }

                VStack(alignment: .leading, spacing: 8) {
                    HStack {
                        Text("Độ sáng khi sắp rẽ / có Phạt nguội")
                            .font(.system(size: 13.5, weight: .semibold, design: .rounded))
                            .foregroundColor(PBNTheme.textPrimary)
                        Spacer()
                        Text("\(Int((Double(vm.riderSettings.activeBrightness) / 255.0 * 100).rounded()))%")
                            .font(.system(size: 13, weight: .bold, design: .monospaced))
                            .foregroundColor(PBNTheme.sky)
                    }
                    Slider(
                        value: Binding(
                            get: { Double(vm.riderSettings.activeBrightness) },
                            set: { vm.riderSettings.activeBrightness = Int($0) }
                        ),
                        in: 140...255,
                        step: 5
                    )
                    .tint(PBNTheme.sky)
                }

                Divider().overlay(Color.white.opacity(0.06))

                modernToggleRow(
                    icon: "thermometer.medium",
                    tint: PBNTheme.amber,
                    title: "Dùng thêm chip GPS nội tại trên vòng",
                    subtitle: "Khuyên TẮT: lấy GPS qua iPhone giúp Band 9 Pro mát lạnh & tiết kiệm ~65% pin",
                    isOn: $vm.riderSettings.useBandGnssBackup
                )
            }
        }
    }

    private func modernToggleRow(
        icon: String,
        tint: Color,
        title: String,
        subtitle: String,
        isOn: Binding<Bool>
    ) -> some View {
        HStack(alignment: .center, spacing: 13) {
            ZStack {
                RoundedRectangle(cornerRadius: 11, style: .continuous)
                    .fill(tint.opacity(0.16))
                    .frame(width: 38, height: 38)
                Image(systemName: icon)
                    .font(.system(size: 16, weight: .semibold))
                    .foregroundColor(tint)
            }

            VStack(alignment: .leading, spacing: 2) {
                Text(title)
                    .font(.system(size: 14.5, weight: .semibold, design: .rounded))
                    .foregroundColor(PBNTheme.textPrimary)
                Text(subtitle)
                    .font(.system(size: 11.5, weight: .medium))
                    .foregroundColor(PBNTheme.textMuted)
                    .fixedSize(horizontal: false, vertical: true)
            }

            Spacer(minLength: 6)

            Toggle("", isOn: isOn)
                .labelsHidden()
                .tint(PBNTheme.emerald)
        }
    }
}
#endif
