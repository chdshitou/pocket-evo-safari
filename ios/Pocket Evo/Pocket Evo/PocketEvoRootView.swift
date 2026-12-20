//
//  PocketEvoRootView.swift
//  ReelEvo
//

import SwiftUI

enum EvoAppearance: String, CaseIterable, Identifiable {
    case system, light, dark
    var id: String { rawValue }
    var label: String {
        switch self {
        case .system: return "跟随系统"
        case .light: return "浅色"
        case .dark: return "深色"
        }
    }
    var colorScheme: ColorScheme? {
        switch self {
        case .system: return nil
        case .light: return .light
        case .dark: return .dark
        }
    }
    var uiUserInterfaceStyle: UIUserInterfaceStyle {
        switch self {
        case .system: return .unspecified
        case .light: return .light
        case .dark: return .dark
        }
    }
}

private func applyWindowAppearance(_ appearance: EvoAppearance) {
    let style = appearance.uiUserInterfaceStyle
    for scene in UIApplication.shared.connectedScenes {
        guard let windowScene = scene as? UIWindowScene else { continue }
        for window in windowScene.windows {
            window.overrideUserInterfaceStyle = style
        }
    }
}

private enum ReelEvoTab: Int, CaseIterable, Identifiable {
    case search, sites, downloaders, settings
    var id: Int { rawValue }
    var title: String {
        switch self {
        case .search: return "搜索"
        case .sites: return "站点"
        case .downloaders: return "下载"
        case .settings: return "设置"
        }
    }
    var icon: String {
        switch self {
        case .search: return "magnifyingglass"
        case .sites: return "server.rack"
        case .downloaders: return "arrow.down.circle"
        case .settings: return "gearshape"
        }
    }
}

struct PocketEvoRootView: View {
    @ObservedObject var engine: EvoEngineService
    @StateObject private var posterStore = SplashPosterStore.shared
    @AppStorage("pocketEvo.iosAppearance") private var appearanceRaw = EvoAppearance.system.rawValue
    @AppStorage("reelEvo.splashMode") private var splashModeRaw = SplashMode.always.rawValue
    @AppStorage("reelEvo.splashHaptics") private var splashHaptics = true
    @AppStorage("reelEvo.hasShownSplash") private var hasShownSplash = false
    @State private var selectedTab: ReelEvoTab = .search
    @State private var didCheckLaunchSplash = false
    @Namespace private var tabNamespace

    private var appearance: EvoAppearance {
        EvoAppearance(rawValue: appearanceRaw) ?? .system
    }

    private var splashMode: SplashMode {
        SplashMode(rawValue: splashModeRaw) ?? .always
    }

    init(engine: EvoEngineService) {
        self.engine = engine
        UITabBar.appearance().isHidden = true
    }

    var body: some View {
        ZStack(alignment: .bottom) {
            Group {
                switch selectedTab {
                case .search:
                    SearchTabView(engine: engine)
                case .sites:
                    SitesTabView(engine: engine)
                case .downloaders:
                    DownloadersTabView(engine: engine)
                case .settings:
                    SettingsTabView(engine: engine, appearanceRaw: $appearanceRaw)
                }
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)

            if !engine.hideTabBar && !engine.showSplash {
                FloatingGlassTabBar(selectedTab: $selectedTab, namespace: tabNamespace)
                    .padding(.horizontal, 20)
                    .padding(.bottom, 6)
                    .transition(.move(edge: .bottom).combined(with: .opacity))
            }

            if let toast = engine.toastMessage {
                VStack {
                    Text(toast)
                        .font(.subheadline.weight(.medium))
                        .padding(.horizontal, 16)
                        .padding(.vertical, 10)
                        .glassChrome()
                        .padding(.top, 8)
                    Spacer()
                }
                .transition(.move(edge: .top).combined(with: .opacity))
                .zIndex(10)
            }

            if engine.showSplash {
                SplashWallView(posterStore: posterStore, hapticsEnabled: splashHaptics) {
                    withAnimation(.easeInOut(duration: 0.45)) {
                        engine.showSplash = false
                    }
                    hasShownSplash = true
                }
                .transition(.opacity)
                .zIndex(100)
            }
        }
        .animation(.spring(response: 0.32, dampingFraction: 0.85), value: engine.toastMessage)
        .animation(.easeInOut(duration: 0.22), value: engine.hideTabBar)
        .preferredColorScheme(appearance.colorScheme)
        .onAppear {
            applyWindowAppearance(appearance)
            if !didCheckLaunchSplash {
                didCheckLaunchSplash = true
                let shouldShow: Bool
                switch splashMode {
                case .always: shouldShow = true
                case .firstLaunch: shouldShow = !hasShownSplash
                case .off: shouldShow = false
                }
                if shouldShow {
                    engine.showSplash = true
                }
            }
        }
        .onChange(of: engine.isReady) { ready in
            if ready {
                Task { await posterStore.prefetchFromEngine(engine) }
            }
        }
        .onChange(of: engine.mediaGroups) { groups in
            let posters = groups.compactMap(\.poster)
            if !posters.isEmpty {
                posterStore.recordPosters(posters)
            }
        }
        .onChange(of: appearanceRaw) { _ in applyWindowAppearance(appearance) }
        .alert("提示", isPresented: Binding(
            get: { engine.errorMessage != nil },
            set: { if !$0 { engine.errorMessage = nil } }
        )) {
            Button("好", role: .cancel) { engine.errorMessage = nil }
        } message: {
            Text(engine.errorMessage ?? "")
        }
    }
}

/// iOS 26/27 原生风格高通透液态玻璃悬浮底部栏（支持点击切换 + 手指在 4 个 Tab 间整体拖动滑动胶囊）
private struct FloatingGlassTabBar: View {
    @Binding var selectedTab: ReelEvoTab
    var namespace: Namespace.ID
    @Environment(\.colorScheme) private var colorScheme
    @State private var isDragging = false
    @State private var dragLocationX: CGFloat = 0
    @State private var hoveredTab: ReelEvoTab? = nil

    private let tabs = ReelEvoTab.allCases

    private func tabIndex(for tab: ReelEvoTab) -> Int {
        tabs.firstIndex(of: tab) ?? 0
    }

    private func clampedOffsetX(barWidth: CGFloat, slotWidth: CGFloat) -> CGFloat {
        if isDragging {
            return min(max(0, dragLocationX - slotWidth / 2), max(0, barWidth - slotWidth))
        }
        return CGFloat(tabIndex(for: selectedTab)) * slotWidth
    }

    private func tab(at x: CGFloat, slotWidth: CGFloat) -> ReelEvoTab {
        guard slotWidth > 0 else { return selectedTab }
        let idx = min(max(0, Int(floor(x / slotWidth))), tabs.count - 1)
        return tabs[idx]
    }

    var body: some View {
        let barInnerHeight: CGFloat = 54
        GeometryReader { geo in
            let innerWidth = max(1, geo.size.width - 12)
            let slotWidth = innerWidth / CGFloat(tabs.count)
            let offsetX = clampedOffsetX(barWidth: innerWidth, slotWidth: slotWidth)
            let activeTab = hoveredTab ?? selectedTab

            ZStack(alignment: .leading) {
                // 可整体滑动的高通透液态玻璃选中胶囊
                Group {
                    if #available(iOS 26.0, *) {
                        Capsule()
                            .fill(Color.clear)
                            .glassEffect(
                                .clear.tint(ReelEvoTheme.accent.opacity(isDragging ? 0.10 : 0.06)).interactive(),
                                in: .capsule
                            )
                            .overlay(
                                Capsule()
                                    .strokeBorder(
                                        LinearGradient(
                                            colors: [
                                                Color.white.opacity(colorScheme == .dark ? 0.34 : 0.85),
                                                Color.white.opacity(colorScheme == .dark ? 0.06 : 0.25),
                                            ],
                                            startPoint: .topLeading,
                                            endPoint: .bottomTrailing
                                        ),
                                        lineWidth: 0.65
                                    )
                            )
                    } else {
                        Capsule()
                            .fill(.ultraThinMaterial)
                            .opacity(0.42)
                            .overlay(
                                Capsule()
                                    .strokeBorder(
                                        colorScheme == .dark ? Color.white.opacity(0.28) : Color.white.opacity(0.75),
                                        lineWidth: 0.65
                                    )
                            )
                    }
                }
                .frame(width: slotWidth, height: barInnerHeight - 2)
                .scaleEffect(isDragging ? 1.06 : 1.0)
                .offset(x: offsetX)
                .animation(.spring(response: isDragging ? 0.16 : 0.32, dampingFraction: isDragging ? 0.86 : 0.78), value: offsetX)
                .animation(.easeOut(duration: 0.15), value: isDragging)

                // 4 个 Tab 图标与文字
                HStack(spacing: 0) {
                    ForEach(tabs) { tab in
                        let isSelected = activeTab == tab
                        VStack(spacing: 3) {
                            Image(systemName: tab.icon)
                                .font(.system(size: 18, weight: isSelected ? .semibold : .regular))
                            Text(tab.title)
                                .font(.system(size: 10, weight: isSelected ? .semibold : .medium))
                        }
                        .foregroundStyle(
                            isSelected
                                ? ReelEvoTheme.accent
                                : (colorScheme == .dark ? Color.white.opacity(0.86) : Color.black.opacity(0.80))
                        )
                        .frame(width: slotWidth, height: barInnerHeight)
                        .contentShape(Rectangle())
                    }
                }
            }
            .padding(.horizontal, 6)
            .padding(.vertical, 5)
            .frame(width: geo.size.width, height: barInnerHeight + 10)
            .contentShape(Capsule())
            .gesture(
                DragGesture(minimumDistance: 0)
                    .onChanged { value in
                        let xInBar = value.location.x - 6
                        if abs(value.translation.width) > 4 {
                            isDragging = true
                        }
                        dragLocationX = xInBar
                        let next = tab(at: xInBar, slotWidth: slotWidth)
                        if hoveredTab != next {
                            hoveredTab = next
                            if isDragging {
                                ReelEvoHaptics.light()
                            }
                        }
                    }
                    .onEnded { value in
                        let xInBar = value.location.x - 6
                        let target = tab(at: xInBar, slotWidth: slotWidth)
                        let changed = target != selectedTab
                        withAnimation(.spring(response: 0.32, dampingFraction: 0.78)) {
                            selectedTab = target
                            isDragging = false
                            hoveredTab = nil
                        }
                        if changed {
                            ReelEvoHaptics.light()
                        }
                    }
            )
            .background {
                if #available(iOS 26.0, *) {
                    Capsule()
                        .fill(Color.clear)
                        .glassEffect(.clear.interactive(), in: .capsule)
                        .shadow(
                            color: colorScheme == .dark ? .black.opacity(0.28) : .black.opacity(0.08),
                            radius: 14,
                            y: 5
                        )
                } else {
                    Capsule()
                        .fill(.ultraThinMaterial)
                        .opacity(0.50)
                        .overlay(
                            Capsule()
                                .strokeBorder(
                                    LinearGradient(
                                        colors: colorScheme == .dark
                                            ? [Color.white.opacity(0.38), Color.white.opacity(0.08), Color.white.opacity(0.20)]
                                            : [Color.white.opacity(0.90), Color.black.opacity(0.08), Color.white.opacity(0.55)],
                                        startPoint: .topLeading,
                                        endPoint: .bottomTrailing
                                    ),
                                    lineWidth: 0.85
                                )
                        )
                        .shadow(
                            color: colorScheme == .dark ? .black.opacity(0.30) : .black.opacity(0.08),
                            radius: 14,
                            y: 5
                        )
                }
            }
        }
        .frame(height: barInnerHeight + 10)
    }
}
