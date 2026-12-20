//
//  SplashWallView.swift
//  ReelEvo
//

import SwiftUI
import Combine
import CryptoKit
import CoreHaptics
import AudioToolbox

enum SplashMode: String, CaseIterable, Identifiable {
    case always, firstLaunch, off
    var id: String { rawValue }
    var label: String {
        switch self {
        case .always: return "每次启动"
        case .firstLaunch: return "仅首次"
        case .off: return "关闭"
        }
    }
}

/// 使用 CoreHaptics 直接驱动 Taptic Engine（无触摸的开屏动画也能产生清晰、有节奏的震动），失败时回退到重度 UIImpactFeedbackGenerator
@MainActor
private final class SplashHaptics {
    static let shared = SplashHaptics()

    private var engine: CHHapticEngine?
    private var patternPlayer: CHHapticPatternPlayer?
    private let heavyFallback = UIImpactFeedbackGenerator(style: .heavy)
    private let rigidFallback = UIImpactFeedbackGenerator(style: .rigid)

    private init() {}

    private func ensureEngine() -> CHHapticEngine? {
        guard CHHapticEngine.capabilitiesForHardware().supportsHaptics else { return nil }
        if let engine { return engine }
        do {
            let e = try CHHapticEngine()
            e.playsHapticsOnly = true
            e.isAutoShutdownEnabled = false
            e.resetHandler = { [weak self] in
                Task { @MainActor in
                    try? self?.engine?.start()
                }
            }
            e.stoppedHandler = { [weak self] _ in
                Task { @MainActor in
                    self?.patternPlayer = nil
                }
            }
            try e.start()
            engine = e
            return e
        } catch {
            return nil
        }
    }

    func prepareAll() {
        heavyFallback.prepare()
        rigidFallback.prepare()
        _ = ensureEngine()
    }

    /// 播放一条持续渐强的 CoreHaptics 震动曲线（类似来电连续震动，从微弱循序渐进到 Slogan 出现时达到最大）
    func startSplashSequence() -> Bool {
        guard let engine = ensureEngine() else { return false }

        let totalHapticDuration: TimeInterval = 12.65
        let continuousEvent = CHHapticEvent(
            eventType: .hapticContinuous,
            parameters: [
                CHHapticEventParameter(parameterID: .hapticIntensity, value: 1.0),
                CHHapticEventParameter(parameterID: .hapticSharpness, value: 1.0),
            ],
            relativeTime: 0.0,
            duration: totalHapticDuration
        )

        // 强度曲线：从几乎不可察觉的微震循序渐进增强，11.95s Slogan 出现时达到 1.0 最大值，随后柔和收尾
        let intensityCurve = CHHapticParameterCurve(
            parameterID: .hapticIntensityControl,
            controlPoints: [
                .init(relativeTime: 0.00, value: 0.06),
                .init(relativeTime: 2.50, value: 0.18),
                .init(relativeTime: 5.50, value: 0.36),
                .init(relativeTime: 8.50, value: 0.60),
                .init(relativeTime: 10.80, value: 0.84),
                .init(relativeTime: 11.95, value: 1.00),
                .init(relativeTime: 12.22, value: 1.00),
                .init(relativeTime: totalHapticDuration, value: 0.00),
            ],
            relativeTime: 0.0
        )

        // 锐度曲线：保持偏低到中等的醇厚连续震感（避免按键般尖锐），随高潮略微提升饱满度
        let sharpnessCurve = CHHapticParameterCurve(
            parameterID: .hapticSharpnessControl,
            controlPoints: [
                .init(relativeTime: 0.00, value: 0.10),
                .init(relativeTime: 5.50, value: 0.22),
                .init(relativeTime: 9.50, value: 0.36),
                .init(relativeTime: 11.95, value: 0.52),
                .init(relativeTime: totalHapticDuration, value: 0.18),
            ],
            relativeTime: 0.0
        )

        do {
            try engine.start()
            let pattern = try CHHapticPattern(
                events: [continuousEvent],
                parameterCurves: [intensityCurve, sharpnessCurve]
            )
            let player = try engine.makePlayer(with: pattern)
            try player.start(atTime: CHHapticTimeImmediate)
            patternPlayer = player
            return true
        } catch {
            return false
        }
    }

    func stopSequence() {
        try? patternPlayer?.stop(atTime: CHHapticTimeImmediate)
        patternPlayer = nil
    }

    func fallbackPulse(strong: Bool = false) {
        if strong {
            rigidFallback.impactOccurred(intensity: 1.0)
            rigidFallback.prepare()
            AudioServicesPlaySystemSound(1520)
        } else {
            heavyFallback.impactOccurred(intensity: 0.95)
            heavyFallback.prepare()
        }
    }
}

/// 磁盘缓存海报管理器（支持豆瓣防盗链 Referer，最多缓存 220 张缩略海报，分批并发预加载）
@MainActor
final class SplashPosterStore: ObservableObject {
    static let shared = SplashPosterStore()

    static let maxCachedPosters = 220
    static let maxTrackedURLs = 260

    @Published private(set) var images: [UIImage] = []
    private let urlsKey = "reelEvo.splashPosterURLs"
    private let cacheDir: URL
    private var isPrefetching = false
    private var isNativePrefetching = false

    private init() {
        let caches = FileManager.default.urls(for: .cachesDirectory, in: .userDomainMask).first!
        cacheDir = caches.appendingPathComponent("ReelEvoSplash", isDirectory: true)
        try? FileManager.default.createDirectory(at: cacheDir, withIntermediateDirectories: true)
        loadCachedImagesFromDisk()
    }

    nonisolated private static func fileURL(in dir: URL, for remote: String) -> URL {
        let digest = SHA256.hash(data: Data(remote.utf8)).map { String(format: "%02x", $0) }.joined()
        return dir.appendingPathComponent("\(digest).jpg")
    }

    private func loadCachedImagesFromDisk() {
        let urls = UserDefaults.standard.stringArray(forKey: urlsKey) ?? []
        var loaded: [UIImage] = []
        let dir = cacheDir
        for u in urls {
            let p = Self.fileURL(in: dir, for: u)
            if let data = try? Data(contentsOf: p), let img = UIImage(data: data) {
                loaded.append(img)
            }
            if loaded.count >= Self.maxCachedPosters { break }
        }
        if !loaded.isEmpty {
            images = loaded
        }
    }

    func clearCache() {
        UserDefaults.standard.removeObject(forKey: urlsKey)
        try? FileManager.default.removeItem(at: cacheDir)
        try? FileManager.default.createDirectory(at: cacheDir, withIntermediateDirectories: true)
        images = []
    }

    /// 合并海报 URL 并分批并发静默缓存到磁盘
    func recordPosters(_ newURLs: [String]) {
        let clean = newURLs
            .map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }
            .filter { $0.hasPrefix("http") }
        guard !clean.isEmpty else { return }

        var existing = UserDefaults.standard.stringArray(forKey: urlsKey) ?? []
        var seen = Set(existing)
        var added: [String] = []
        for u in clean where !seen.contains(u) {
            seen.insert(u)
            added.append(u)
        }
        if !added.isEmpty {
            existing.insert(contentsOf: added, at: 0)
            if existing.count > Self.maxTrackedURLs {
                existing = Array(existing.prefix(Self.maxTrackedURLs))
            }
            UserDefaults.standard.set(existing, forKey: urlsKey)
        }

        let targetURLs = Array(existing.prefix(Self.maxCachedPosters))
        let dir = cacheDir
        Task.detached(priority: .userInitiated) { [weak self] in
            guard let self else { return }
            await self.downloadMissing(urls: targetURLs, cacheDir: dir)
        }
    }

    /// 通过 JS 引擎拉取多源海报（含用户配置的 TMDB 热门）
    func prefetchFromEngine(_ engine: EvoEngineService) async {
        guard !isPrefetching else { return }
        isPrefetching = true
        defer { isPrefetching = false }
        let fetched = await engine.fetchSplashPosters()
        if !fetched.isEmpty {
            recordPosters(fetched)
        }
    }

    /// 首次启动直接用原生 URLSession 拉取豆瓣公开榜单，无需等待隐藏 WebView 初始化
    func prefetchNativeIfNeeded() {
        guard images.count < 120, !isNativePrefetching else { return }
        isNativePrefetching = true
        Task.detached(priority: .userInitiated) { [weak self] in
            let sources = [
                "https://m.douban.com/rexxar/api/v2/subject_collection/movie_showing/items?start=0&count=50",
                "https://m.douban.com/rexxar/api/v2/subject_collection/movie_hot_gaia/items?start=0&count=50",
                "https://m.douban.com/rexxar/api/v2/subject_collection/tv_hot/items?start=0&count=50",
                "https://m.douban.com/rexxar/api/v2/subject_collection/movie_top250/items?start=0&count=50",
                "https://m.douban.com/rexxar/api/v2/subject_collection/movie_top250/items?start=50&count=50",
                "https://m.douban.com/rexxar/api/v2/subject_collection/movie_top250/items?start=100&count=50",
            ]
            var collected: [String] = []
            var seen = Set<String>()

            await withTaskGroup(of: [String].self) { group in
                for raw in sources {
                    group.addTask {
                        guard let url = URL(string: raw) else { return [] }
                        var req = URLRequest(url: url, cachePolicy: .reloadIgnoringLocalCacheData, timeoutInterval: 8)
                        req.setValue("https://m.douban.com/movie/", forHTTPHeaderField: "Referer")
                        req.setValue("Mozilla/5.0 (iPhone; CPU iPhone OS 17_0 like Mac OS X) AppleWebKit/605.1.15 (KHTML, like Gecko) Version/17.0 Mobile/15E148 Safari/604.1", forHTTPHeaderField: "User-Agent")
                        guard let (data, resp) = try? await URLSession.shared.data(for: req),
                              let http = resp as? HTTPURLResponse,
                              (200...299).contains(http.statusCode),
                              let json = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
                              let items = json["subject_collection_items"] as? [[String: Any]] else {
                            return []
                        }
                        var urls: [String] = []
                        for item in items {
                            if let pic = item["pic"] as? [String: Any] {
                                if let normal = pic["normal"] as? String, normal.hasPrefix("http") {
                                    urls.append(normal)
                                    continue
                                }
                                if let large = pic["large"] as? String, large.hasPrefix("http") {
                                    urls.append(large)
                                    continue
                                }
                            }
                            if let cover = item["cover"] as? [String: Any],
                               let cu = cover["url"] as? String, cu.hasPrefix("http") {
                                urls.append(cu)
                            }
                        }
                        return urls
                    }
                }
                for await batch in group {
                    for u in batch where seen.insert(u).inserted {
                        collected.append(u)
                    }
                }
            }

            await MainActor.run {
                guard let self else { return }
                self.isNativePrefetching = false
                if !collected.isEmpty {
                    self.recordPosters(collected)
                }
            }
        }
    }

    nonisolated private static func resizePosterIfNeeded(_ image: UIImage, maxWidth: CGFloat = 220) -> (UIImage, Data?) {
        let size = image.size
        guard size.width > 0, size.height > 0 else { return (image, image.jpegData(compressionQuality: 0.72)) }
        let target: UIImage
        if size.width > maxWidth {
            let scale = maxWidth / size.width
            let newSize = CGSize(width: maxWidth, height: size.height * scale)
            let format = UIGraphicsImageRendererFormat.default()
            format.scale = 1.0
            let renderer = UIGraphicsImageRenderer(size: newSize, format: format)
            target = renderer.image { _ in
                image.draw(in: CGRect(origin: .zero, size: newSize))
            }
        } else {
            target = image
        }
        return (target, target.jpegData(compressionQuality: 0.72))
    }

    private func downloadMissing(urls: [String], cacheDir: URL) async {
        // 先读取已在磁盘的图，按顺序去重收集
        var resultsByIndex: [Int: UIImage] = [:]
        var missing: [(Int, String)] = []

        for (idx, raw) in urls.enumerated() {
            let target = Self.fileURL(in: cacheDir, for: raw)
            if FileManager.default.fileExists(atPath: target.path),
               let data = try? Data(contentsOf: target),
               let img = UIImage(data: data) {
                resultsByIndex[idx] = img
            } else {
                missing.append((idx, raw))
            }
        }

        if !resultsByIndex.isEmpty {
            let ordered = resultsByIndex.keys.sorted().compactMap { resultsByIndex[$0] }
            await MainActor.run {
                if ordered.count >= self.images.count {
                    self.images = Array(ordered.prefix(Self.maxCachedPosters))
                }
            }
        }

        // 分批并发下载（每批 10 张，每完成一批就增量刷新 UI，首屏秒出图）
        let batchSize = 10
        var start = 0
        while start < missing.count {
            let end = min(start + batchSize, missing.count)
            let slice = Array(missing[start..<end])
            start = end

            await withTaskGroup(of: (Int, UIImage?).self) { group in
                for (idx, raw) in slice {
                    group.addTask {
                        guard let url = URL(string: raw) else { return (idx, nil) }
                        let target = Self.fileURL(in: cacheDir, for: raw)
                        var req = URLRequest(url: url, cachePolicy: .returnCacheDataElseLoad, timeoutInterval: 8)
                        req.setValue("Mozilla/5.0 (iPhone; CPU iPhone OS 17_0 like Mac OS X) AppleWebKit/605.1.15 (KHTML, like Gecko) Version/17.0 Mobile/15E148 Safari/604.1", forHTTPHeaderField: "User-Agent")
                        let host = url.host?.lowercased() ?? ""
                        if host.contains("doubanio.com") || host.contains("douban.com") {
                            req.setValue("https://movie.douban.com/", forHTTPHeaderField: "Referer")
                        }
                        guard let (data, resp) = try? await URLSession.shared.data(for: req),
                              let http = resp as? HTTPURLResponse,
                              (200...299).contains(http.statusCode),
                              let rawImg = UIImage(data: data) else {
                            return (idx, nil)
                        }
                        let (resized, jpegData) = Self.resizePosterIfNeeded(rawImg)
                        if let jpegData {
                            try? jpegData.write(to: target, options: .atomic)
                        }
                        return (idx, resized)
                    }
                }
                for await (idx, img) in group {
                    if let img {
                        resultsByIndex[idx] = img
                    }
                }
            }

            let ordered = resultsByIndex.keys.sorted().compactMap { resultsByIndex[$0] }
            if !ordered.isEmpty {
                await MainActor.run {
                    self.images = Array(ordered.prefix(Self.maxCachedPosters))
                }
            }
        }
    }
}

/// 约 15 秒电影海报墙开屏动画（连续单曲线缩放，零分镜停顿；不重复海报洗牌 + 稳定震动反馈）
struct SplashWallView: View {
    @ObservedObject var posterStore: SplashPosterStore
    var hapticsEnabled: Bool = true
    let onFinish: () -> Void

    private let columnsCount = 12
    private let rowsCount = 18
    private var totalCells: Int { columnsCount * rowsCount }

    private let zoomDuration: TimeInterval = 12.2
    private let totalDuration: TimeInterval = 15.2

    @State private var startDate: Date = Date()
    @State private var displayImages: [UIImage] = []
    @State private var didLockFirstLoadSnapshot = false
    @State private var tileIndices: [Int] = []
    @State private var dismissed = false
    @State private var usingCoreHaptics = false
    @State private var eventTask: Task<Void, Never>?

    private let fallbackPalettes: [[Color]] = [
        [Color(red: 0.72, green: 0.22, blue: 0.20), Color(red: 0.16, green: 0.05, blue: 0.07)],
        [Color(red: 0.14, green: 0.34, blue: 0.60), Color(red: 0.04, green: 0.09, blue: 0.20)],
        [Color(red: 0.76, green: 0.46, blue: 0.16), Color(red: 0.20, green: 0.10, blue: 0.04)],
        [Color(red: 0.16, green: 0.48, blue: 0.38), Color(red: 0.04, green: 0.14, blue: 0.12)],
        [Color(red: 0.44, green: 0.20, blue: 0.58), Color(red: 0.11, green: 0.04, blue: 0.18)],
        [Color(red: 0.24, green: 0.27, blue: 0.34), Color(red: 0.07, green: 0.08, blue: 0.12)],
        [Color(red: 0.62, green: 0.26, blue: 0.38), Color(red: 0.14, green: 0.05, blue: 0.10)],
        [Color(red: 0.18, green: 0.42, blue: 0.52), Color(red: 0.05, green: 0.12, blue: 0.18)],
    ]

    var body: some View {
        ZStack {
            Color.black.ignoresSafeArea()

            TimelineView(.animation(paused: dismissed)) { context in
                let elapsed = max(0, context.date.timeIntervalSince(startDate))
                let zProgress = min(1.0, elapsed / zoomDuration)
                // 单一连续平滑曲线：开头稍慢看清特写，中段流畅拉远，末段柔和落位，全程无停顿
                let easedZoom = smoothZoomCurve(zProgress)
                let currentScale = 3.35 - (3.35 - 1.0) * easedZoom

                // 遮罩与模糊在最后 2 秒平滑收束
                let finishT = max(0, min(1.0, (elapsed - 10.6) / 1.5))
                let easedFinish = finishT * finishT * (3 - 2 * finishT)
                let scrim = 0.08 + 0.78 * easedFinish
                let blurRadius = 3.2 * easedFinish

                // 品牌名 & 按钮平滑显现
                let brandT = max(0, min(1.0, (elapsed - 11.9) / 0.75))
                let brandEase = 1 - pow(1 - brandT, 3)
                let btnT = max(0, min(1.0, (elapsed - 12.55) / 0.5))

                ZStack {
                    GeometryReader { geo in
                        let gap: CGFloat = 3
                        let cellW = (geo.size.width + 24) / CGFloat(columnsCount) - gap
                        let cellH = cellW * 1.48

                        VStack(spacing: gap) {
                            ForEach(0..<rowsCount, id: \.self) { r in
                                HStack(spacing: gap) {
                                    ForEach(0..<columnsCount, id: \.self) { c in
                                        let i = r * columnsCount + c
                                        posterTile(cellIndex: i, width: cellW, height: cellH)
                                    }
                                }
                            }
                        }
                        .frame(width: geo.size.width, height: geo.size.height, alignment: .center)
                        .compositingGroup()
                        .scaleEffect(currentScale)
                        .blur(radius: blurRadius)
                        .clipped()
                    }
                    .ignoresSafeArea()

                    LinearGradient(
                        colors: [
                            Color.black.opacity(scrim * 0.88),
                            Color.black.opacity(scrim),
                            Color.black.opacity(min(0.94, scrim + 0.08)),
                        ],
                        startPoint: .top,
                        endPoint: .bottom
                    )
                    .ignoresSafeArea()

                    VStack(spacing: 12) {
                        Text("ReelEvo")
                            .font(.system(size: 46, weight: .black, design: .rounded))
                            .tracking(1.2)
                            .foregroundStyle(
                                LinearGradient(
                                    colors: [.white, Color.white.opacity(0.84)],
                                    startPoint: .top,
                                    endPoint: .bottom
                                )
                            )
                            .shadow(color: .black.opacity(0.45), radius: 18, y: 6)

                        Text("汇集光影，触手可及")
                            .font(.subheadline.weight(.medium))
                            .tracking(2.0)
                            .foregroundStyle(Color.white.opacity(0.84))
                    }
                    .opacity(brandEase)
                    .scaleEffect(0.92 + 0.08 * brandEase)

                    VStack {
                        Spacer()
                        Button {
                            finish()
                        } label: {
                            Text("即刻体验")
                                .font(.subheadline.weight(.semibold))
                                .foregroundStyle(.white)
                                .frame(maxWidth: .infinity)
                                .frame(height: 50)
                                .glassChrome(tint: ReelEvoTheme.accent)
                        }
                        .buttonStyle(.plain)
                        .padding(.horizontal, 28)
                        .padding(.bottom, 34)
                        .opacity(btnT)
                    }
                }
            }
        }
        .onAppear {
            startDate = Date()
            if !posterStore.images.isEmpty {
                displayImages = posterStore.images
                didLockFirstLoadSnapshot = posterStore.images.count >= 24
            }
            reseedTilesNonRepeating()
            if hapticsEnabled {
                SplashHaptics.shared.prepareAll()
                usingCoreHaptics = SplashHaptics.shared.startSplashSequence()
            }
            posterStore.prefetchNativeIfNeeded()
            startEventLoop()
        }
        .onChange(of: posterStore.images.count) { newCount in
            // 仅在首次冷启动且尚未锁定快照时更新一次，避免缩放途中反复重排造成渲染卡顿/闪烁
            guard !didLockFirstLoadSnapshot, newCount >= 24 else { return }
            didLockFirstLoadSnapshot = true
            displayImages = posterStore.images
            withAnimation(.easeInOut(duration: 0.45)) {
                reseedTilesNonRepeating()
            }
        }
        .onDisappear {
            SplashHaptics.shared.stopSequence()
            eventTask?.cancel()
        }
    }

    /// 连续单调缩放函数：从特写到全景无任何停顿拐点
    private func smoothZoomCurve(_ t: Double) -> CGFloat {
        // 结合轻微的指数减速感，前段更有张力，后段平滑展开
        let clamped = max(0, min(1, t))
        return CGFloat(1 - pow(1 - clamped, 1.55))
    }

    /// 使用无重复洗牌队列铺满所有格子，最大限度避免重复与相邻撞图
    private func reseedTilesNonRepeating() {
        let poolCount = displayImages.count
        let effectivePool = max(poolCount, fallbackPalettes.count)
        var filled: [Int] = []
        filled.reserveCapacity(totalCells)

        while filled.count < totalCells {
            var deck = Array(0..<effectivePool).shuffled()
            // 避免上一轮末尾与本轮开头重复
            if let last = filled.last, deck.count > 1, deck.first == last {
                deck.swapAt(0, deck.count - 1)
            }
            filled.append(contentsOf: deck)
        }
        tileIndices = Array(filled.prefix(totalCells))
    }

    /// 仅替换成当前屏幕上未出现（或最少出现）的海报，避免重复
    private func swapUniqueTiles(count: Int) {
        let poolCount = displayImages.count
        guard poolCount > 1, !tileIndices.isEmpty else { return }

        var counts = Array(repeating: 0, count: poolCount)
        for idx in tileIndices {
            counts[idx % poolCount] += 1
        }
        let minCount = counts.min() ?? 0
        var candidates = (0..<poolCount).filter { counts[$0] == minCount }.shuffled()
        var candidateCursor = 0

        let positions = Array(0..<tileIndices.count).shuffled().prefix(count)
        for pos in positions {
            if candidateCursor >= candidates.count {
                let nextMin = counts.min() ?? 0
                candidates = (0..<poolCount).filter { counts[$0] == nextMin }.shuffled()
                candidateCursor = 0
            }
            let oldIdx = tileIndices[pos] % poolCount
            let newIdx = candidates[candidateCursor]
            candidateCursor += 1
            if newIdx == oldIdx { continue }
            counts[oldIdx] = max(0, counts[oldIdx] - 1)
            counts[newIdx] += 1
            tileIndices[pos] = newIdx
        }
    }

    @ViewBuilder
    private func posterTile(cellIndex: Int, width: CGFloat, height: CGFloat) -> some View {
        let idx = cellIndex < tileIndices.count ? tileIndices[cellIndex] : cellIndex
        let imgs = displayImages

        if !imgs.isEmpty {
            Image(uiImage: imgs[idx % imgs.count])
                .resizable()
                .scaledToFill()
                .frame(width: width, height: height)
                .clipShape(RoundedRectangle(cornerRadius: 2.5, style: .continuous))
                .transition(.opacity)
        } else {
            let pal = fallbackPalettes[idx % fallbackPalettes.count]
            RoundedRectangle(cornerRadius: 2.5, style: .continuous)
                .fill(LinearGradient(colors: pal, startPoint: .topLeading, endPoint: .bottomTrailing))
                .frame(width: width, height: height)
                .overlay(
                    RoundedRectangle(cornerRadius: 2.5, style: .continuous)
                        .strokeBorder(Color.white.opacity(0.06), lineWidth: 0.5)
                )
        }
    }

    private func finish() {
        guard !dismissed else { return }
        dismissed = true
        SplashHaptics.shared.stopSequence()
        eventTask?.cancel()
        onFinish()
    }

    /// 独立于缩放曲线的换图与回退震动节奏（主震动由 CoreHaptics 精准驱动）
    private func startEventLoop() {
        eventTask = Task { @MainActor in
            let schedule: [(delayMs: UInt64, swaps: Int)] = [
                (550, 5), (550, 6), (500, 8), (480, 10), (440, 12),
                (400, 14), (380, 16), (360, 18), (340, 20), (320, 22),
                (300, 24), (280, 26), (280, 26), (260, 28), (260, 28),
                (250, 30), (250, 30), (240, 32), (240, 32), (240, 30),
                (240, 28), (260, 24), (300, 20), (360, 16), (420, 12),
            ]

            for step in schedule {
                try? await Task.sleep(nanoseconds: step.delayMs * 1_000_000)
                guard !Task.isCancelled else { return }
                withAnimation(.easeInOut(duration: 0.28)) {
                    swapUniqueTiles(count: step.swaps)
                }
                if hapticsEnabled && !usingCoreHaptics {
                    SplashHaptics.shared.fallbackPulse(strong: false)
                }
            }

            // 品牌名出现时（如果 CoreHaptics 未启用，用重击回退）
            let waitForBrand = max(0.0, 11.95 - Date().timeIntervalSince(startDate))
            if waitForBrand > 0 {
                try? await Task.sleep(nanoseconds: UInt64(waitForBrand * 1_000_000_000))
            }
            guard !Task.isCancelled else { return }
            if hapticsEnabled && !usingCoreHaptics {
                SplashHaptics.shared.fallbackPulse(strong: true)
            }

            // 自动收尾进入主界面
            let remaining = max(0.8, totalDuration - Date().timeIntervalSince(startDate))
            try? await Task.sleep(nanoseconds: UInt64(remaining * 1_000_000_000))
            guard !Task.isCancelled else { return }
            finish()
        }
    }
}
