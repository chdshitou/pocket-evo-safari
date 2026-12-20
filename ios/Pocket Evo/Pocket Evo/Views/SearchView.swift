//
//  SearchView.swift
//  ReelEvo
//

import SwiftUI
import SafariServices
import UniformTypeIdentifiers

struct SearchTabView: View {
    @ObservedObject var engine: EvoEngineService
    @AppStorage("reelEvo.searchHistory") private var historyRaw = "[]"
    @AppStorage("reelEvo.selectedSiteIds") private var selectedSiteIdsRaw = ""
    @State private var keyword = ""
    @State private var selectedPresetId: String? = nil
    @State private var showSitePicker = false
    @State private var draggingPreset: EvoPreset?
    @State private var renamingPreset: EvoPreset?
    @State private var renameText = ""
    @State private var creatingPreset = false
    @State private var newPresetName = ""

    private var savedManualSiteIds: Set<String>? {
        guard !selectedSiteIdsRaw.isEmpty,
              let data = selectedSiteIdsRaw.data(using: .utf8),
              let ids = try? JSONDecoder().decode([String].self, from: data) else {
            return nil
        }
        return Set(ids)
    }

    private func persistManualSiteIds(_ ids: Set<String>?) {
        guard let ids else {
            selectedSiteIdsRaw = ""
            return
        }
        if let data = try? JSONEncoder().encode(Array(ids)),
           let str = String(data: data, encoding: .utf8) {
            selectedSiteIdsRaw = str
        }
    }

    private var history: [String] {
        (try? JSONDecoder().decode([String].self, from: Data(historyRaw.utf8))) ?? []
    }

    private var filteredHistory: [String] {
        let q = keyword.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        guard !q.isEmpty else { return history }
        return history.filter { $0.lowercased().contains(q) }
    }

    private func recordHistory(_ q: String) {
        let trimmed = q.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return }
        var next = history.filter { $0.caseInsensitiveCompare(trimmed) != .orderedSame }
        next.insert(trimmed, at: 0)
        if next.count > 12 { next = Array(next.prefix(12)) }
        if let data = try? JSONEncoder().encode(next), let str = String(data: data, encoding: .utf8) {
            historyRaw = str
        }
    }

    private func clearHistory() {
        historyRaw = "[]"
    }

    private var enabledSites: [EvoSite] {
        engine.sites.filter(\.enabled)
    }

    private var activeSiteIds: [String]? {
        if let manual = savedManualSiteIds {
            let valid = Set(enabledSites.map(\.id))
            let filtered = manual.intersection(valid)
            return filtered.isEmpty ? nil : Array(filtered)
        }
        guard let pid = selectedPresetId,
              let preset = engine.presets.first(where: { $0.id == pid }) else { return nil }
        return preset.siteIds
    }

    private var activeSiteCount: Int {
        activeSiteIds?.count ?? enabledSites.count
    }

    private func runSearch(_ raw: String? = nil, forceRefresh: Bool = false) {
        let q = (raw ?? keyword).trimmingCharacters(in: .whitespacesAndNewlines)
        guard !q.isEmpty else { return }
        keyword = q
        recordHistory(q)
        ReelEvoHaptics.light()
        Task { await engine.search(keyword: q, siteIds: activeSiteIds, forceRefresh: forceRefresh) }
    }

    var body: some View {
        NavigationStack {
            ZStack {
                ReelEvoBackdrop()
                ScrollView {
                    VStack(spacing: 14) {
                        presetBar
                        if engine.isSearching {
                            searchProgressBanner
                        }
                        if engine.mediaGroups.isEmpty && !engine.isSearching {
                            emptyDashboard
                        } else {
                            if !engine.isSearching, engine.searchResultSavedAt != nil {
                                cacheStatusBanner
                            }
                            if !engine.searchErrors.isEmpty {
                                errorDisclosure
                            }
                            LazyVStack(spacing: 16) {
                                ForEach(engine.mediaGroups) { group in
                                    VStack(spacing: 10) {
                                        NavigationLink(value: group) {
                                            MediaHeroCard(group: group)
                                        }
                                        .buttonStyle(.plain)

                                        InlineGroupResourcesView(
                                            engine: engine,
                                            group: group,
                                            defaultExpanded: engine.mediaGroups.count == 1
                                        )
                                    }
                                }
                            }
                            .padding(.horizontal, 16)
                        }
                    }
                    .padding(.top, 4)
                    .padding(.bottom, 96)
                }
                .refreshable {
                    let q = keyword.trimmingCharacters(in: .whitespacesAndNewlines)
                    if !q.isEmpty {
                        ReelEvoHaptics.light()
                        await engine.search(keyword: q, siteIds: activeSiteIds, forceRefresh: true)
                    } else if !engine.lastSearchKeyword.isEmpty {
                        ReelEvoHaptics.light()
                        await engine.refreshLastSearch()
                    }
                }
            }
            .navigationTitle("聚合搜索")
            .searchable(text: $keyword, placement: .navigationBarDrawer(displayMode: .always), prompt: "搜索电影、剧集、关键词")
            .searchSuggestions {
                if !filteredHistory.isEmpty {
                    ForEach(filteredHistory, id: \.self) { item in
                        Button {
                            runSearch(item)
                        } label: {
                            Label(item, systemImage: "clock")
                        }
                        .searchCompletion(item)
                    }
                    Button(role: .destructive) {
                        clearHistory()
                    } label: {
                        Label("清空搜索历史", systemImage: "trash")
                    }
                }
            }
            .onSubmit(of: .search) { runSearch() }
            .toolbar {
                ToolbarItem(placement: .topBarTrailing) {
                    Button {
                        ReelEvoHaptics.light()
                        showSitePicker = true
                    } label: {
                        HStack(spacing: 4) {
                            Image(systemName: "line.3.horizontal.decrease")
                                .font(.caption.weight(.bold))
                            Text("\(activeSiteCount)/\(enabledSites.count)")
                                .font(.caption.monospacedDigit().weight(.semibold))
                        }
                        .padding(.horizontal, 10)
                        .padding(.vertical, 6)
                        .foregroundStyle(.primary)
                        .glassChrome()
                    }
                    .buttonStyle(.plain)
                }
            }
            .sheet(isPresented: $showSitePicker) {
                SearchSitePickerSheet(
                    enabledSites: enabledSites,
                    selectedIds: Binding(
                        get: {
                            if let manual = savedManualSiteIds { return manual }
                            if let activeSiteIds { return Set(activeSiteIds) }
                            return Set(enabledSites.map(\.id))
                        },
                        set: { next in
                            selectedPresetId = nil
                            if next.count == enabledSites.count {
                                persistManualSiteIds(nil)
                            } else {
                                persistManualSiteIds(next)
                            }
                        }
                    )
                )
                .presentationDetents([.medium, .large])
                .presentationDragIndicator(.visible)
            }
            .navigationDestination(for: EvoMediaGroup.self) { group in
                MediaDetailView(engine: engine, group: group)
            }
            .alert("重命名分组", isPresented: Binding(
                get: { renamingPreset != nil },
                set: { if !$0 { renamingPreset = nil } }
            )) {
                TextField("分组名称", text: $renameText)
                Button("取消", role: .cancel) { renamingPreset = nil }
                Button("确定") {
                    if let target = renamingPreset {
                        let trimmed = renameText.trimmingCharacters(in: .whitespacesAndNewlines)
                        if !trimmed.isEmpty {
                            let next = engine.presets.map { $0.id == target.id ? EvoPreset(id: $0.id, name: trimmed, siteIds: $0.siteIds) : $0 }
                            Task { await engine.savePresets(next) }
                        }
                    }
                    renamingPreset = nil
                }
            }
            .alert("新建分组", isPresented: $creatingPreset) {
                TextField("如 电影 / 剧集", text: $newPresetName)
                Button("取消", role: .cancel) { newPresetName = "" }
                Button("保存") {
                    let name = newPresetName.trimmingCharacters(in: .whitespacesAndNewlines)
                    if !name.isEmpty {
                        let created = EvoPreset(id: UUID().uuidString, name: name, siteIds: enabledSites.map(\.id))
                        Task { await engine.savePresets(engine.presets + [created]) }
                        ReelEvoHaptics.success()
                    }
                    newPresetName = ""
                }
            } message: {
                Text("将当前已启用的 \(enabledSites.count) 个站点保存为新分组")
            }
        }
    }

    private var presetBar: some View {
        ScrollView(.horizontal, showsIndicators: false) {
            HStack(spacing: 6) {
                presetChip(title: "全部", count: enabledSites.count, selected: selectedPresetId == nil && savedManualSiteIds == nil) {
                    ReelEvoHaptics.light()
                    selectedPresetId = nil
                    persistManualSiteIds(nil)
                }
                ForEach(engine.presets) { preset in
                    presetChip(title: preset.name, count: preset.siteIds.count, selected: selectedPresetId == preset.id && savedManualSiteIds == nil) {
                        ReelEvoHaptics.light()
                        selectedPresetId = preset.id
                        persistManualSiteIds(nil)
                    }
                    .onDrag {
                        draggingPreset = preset
                        return NSItemProvider(object: preset.id as NSString)
                    }
                    .onDrop(of: [.text], delegate: PresetDropDelegate(
                        item: preset,
                        presets: $engine.presets,
                        dragging: $draggingPreset,
                        onCommit: { next in Task { await engine.savePresets(next) } }
                    ))
                    .contextMenu {
                        Button {
                            renameText = preset.name
                            renamingPreset = preset
                        } label: {
                            Label("重命名", systemImage: "pencil")
                        }
                        if let idx = engine.presets.firstIndex(where: { $0.id == preset.id }) {
                            if idx > 0 {
                                Button {
                                    var next = engine.presets
                                    next.swapAt(idx, idx - 1)
                                    Task { await engine.savePresets(next) }
                                } label: {
                                    Label("左移一位", systemImage: "arrow.left")
                                }
                            }
                            if idx < engine.presets.count - 1 {
                                Button {
                                    var next = engine.presets
                                    next.swapAt(idx, idx + 1)
                                    Task { await engine.savePresets(next) }
                                } label: {
                                    Label("右移一位", systemImage: "arrow.right")
                                }
                            }
                        }
                        Button(role: .destructive) {
                            let next = engine.presets.filter { $0.id != preset.id }
                            if selectedPresetId == preset.id { selectedPresetId = nil }
                            Task { await engine.savePresets(next) }
                            ReelEvoHaptics.warning()
                        } label: {
                            Label("删除分组", systemImage: "trash")
                        }
                    }
                }
                Button {
                    creatingPreset = true
                } label: {
                    Label("新建", systemImage: "plus")
                        .font(.caption.weight(.medium))
                        .padding(.horizontal, 10)
                        .padding(.vertical, 5)
                        .background(.ultraThinMaterial, in: Capsule())
                        .overlay(Capsule().strokeBorder(Color.white.opacity(0.14), lineWidth: 0.7))
                }
                .buttonStyle(.plain)
            }
            .padding(.horizontal, 16)
        }
    }

    private func presetChip(title: String, count: Int, selected: Bool, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            HStack(spacing: 4) {
                Text(title)
                Text("\(count)")
                    .font(.caption2.monospacedDigit())
                    .foregroundStyle(selected ? ReelEvoTheme.accent.opacity(0.85) : .secondary)
            }
            .font(.caption.weight(selected ? .semibold : .regular))
            .padding(.horizontal, 10)
            .padding(.vertical, 5)
            .background(selected ? AnyShapeStyle(ReelEvoTheme.accent.opacity(0.16)) : AnyShapeStyle(.ultraThinMaterial), in: Capsule())
            .overlay(
                Capsule()
                    .strokeBorder(selected ? ReelEvoTheme.accent.opacity(0.9) : Color.white.opacity(0.12), lineWidth: selected ? 1.1 : 0.7)
            )
            .foregroundStyle(selected ? ReelEvoTheme.accent : .primary)
        }
        .buttonStyle(.plain)
    }

    private var searchProgressBanner: some View {
        HStack(spacing: 10) {
            ProgressView()
                .controlSize(.small)
            Text("正在检索 \(engine.searchProgress.done)/\(max(1, engine.searchProgress.total)) 个站点…")
                .font(.subheadline.monospacedDigit())
            Spacer()
        }
        .glassCard(cornerRadius: 14, padding: 12)
        .padding(.horizontal, 16)
    }

    private var cacheStatusBanner: some View {
        HStack(spacing: 8) {
            Image(systemName: engine.isShowingCachedSearch ? "clock.arrow.circlepath" : "checkmark.circle")
                .font(.caption.weight(.semibold))
                .foregroundStyle(engine.isShowingCachedSearch ? ReelEvoTheme.amber : Color.green)
            Text(cacheStatusText)
                .font(.caption.monospacedDigit())
                .foregroundStyle(.secondary)
                .lineLimit(1)
            Spacer(minLength: 6)
            Button {
                ReelEvoHaptics.light()
                Task { await engine.refreshLastSearch() }
            } label: {
                HStack(spacing: 4) {
                    Image(systemName: "arrow.clockwise")
                        .font(.caption2.weight(.bold))
                    Text("刷新")
                        .font(.caption.weight(.semibold))
                }
                .padding(.horizontal, 10)
                .padding(.vertical, 5)
                .foregroundStyle(ReelEvoTheme.accent)
                .background(ReelEvoTheme.accent.opacity(0.14), in: Capsule())
                .overlay(Capsule().strokeBorder(ReelEvoTheme.accent.opacity(0.35), lineWidth: 0.7))
            }
            .buttonStyle(.plain)
        }
        .padding(.horizontal, 16)
    }

    private var cacheStatusText: String {
        guard let savedAt = engine.searchResultSavedAt else { return "" }
        let elapsed = max(0, Date().timeIntervalSince(savedAt))
        let age: String
        if elapsed < 60 {
            age = "刚刚"
        } else if elapsed < 3600 {
            age = "\(Int(elapsed / 60)) 分钟前"
        } else {
            age = "\(Int(elapsed / 3600)) 小时前"
        }
        let label = engine.lastSearchKeyword.isEmpty ? "" : "「\(engine.lastSearchKeyword)」· "
        return engine.isShowingCachedSearch ? "\(label)本地缓存 · \(age)" : "\(label)已更新 · \(age)"
    }

    private var errorDisclosure: some View {
        DisclosureGroup("部分站点请求失败（\(engine.searchErrors.count)）") {
            VStack(spacing: 6) {
                ForEach(engine.searchErrors) { err in
                    HStack {
                        Text(err.siteName).font(.caption.weight(.semibold))
                        Spacer()
                        Text(err.message).font(.caption).foregroundStyle(.secondary).lineLimit(1)
                    }
                }
            }
            .padding(.top, 6)
        }
        .font(.footnote.weight(.medium))
        .foregroundStyle(ReelEvoTheme.amber)
        .glassCard(cornerRadius: 14, padding: 12)
        .padding(.horizontal, 16)
    }

    private var emptyDashboard: some View {
        VStack(spacing: 10) {
            Image(systemName: "magnifyingglass")
                .font(.system(size: 30, weight: .light))
                .foregroundStyle(.tertiary)
                .padding(.top, 52)
            Text("点击上方搜索框输入片名，自动展示最近搜索")
                .font(.caption)
                .foregroundStyle(.secondary)
            Text("点右上角筛选站点 · 长按分组可重命名/删除或拖动排序")
                .font(.caption2)
                .foregroundStyle(.tertiary)
        }
        .padding(.horizontal, 16)
    }
}

struct SearchSitePickerSheet: View {
    let enabledSites: [EvoSite]
    @Binding var selectedIds: Set<String>
    @Environment(\.dismiss) private var dismiss
    @State private var filterText = ""

    private var filtered: [EvoSite] {
        let q = filterText.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        guard !q.isEmpty else { return enabledSites }
        return enabledSites.filter {
            $0.name.lowercased().contains(q) || $0.address.lowercased().contains(q)
        }
    }

    var body: some View {
        NavigationStack {
            ZStack {
                ReelEvoBackdrop()
                ScrollView {
                    VStack(spacing: 12) {
                        HStack(spacing: 10) {
                            Button {
                                ReelEvoHaptics.light()
                                selectedIds = Set(enabledSites.map(\.id))
                            } label: {
                                Text("全选")
                                    .font(.caption.weight(.semibold))
                                    .padding(.horizontal, 14)
                                    .padding(.vertical, 7)
                                    .foregroundStyle(.primary)
                                    .glassChrome(tint: ReelEvoTheme.accent)
                            }
                            .buttonStyle(.plain)

                            Button {
                                ReelEvoHaptics.light()
                                selectedIds = []
                            } label: {
                                Text("清空")
                                    .font(.caption.weight(.semibold))
                                    .padding(.horizontal, 14)
                                    .padding(.vertical, 7)
                                    .foregroundStyle(.primary)
                                    .glassChrome()
                            }
                            .buttonStyle(.plain)

                            Spacer()

                            Text("已选 \(selectedIds.count)/\(enabledSites.count)")
                                .font(.caption.monospacedDigit().weight(.medium))
                                .foregroundStyle(.primary.opacity(0.78))
                        }
                        .padding(.horizontal, 16)
                        .padding(.top, 4)

                        VStack(spacing: 0) {
                            ForEach(Array(filtered.enumerated()), id: \.element.id) { idx, site in
                                let checked = selectedIds.contains(site.id)
                                Button {
                                    ReelEvoHaptics.light()
                                    if checked { selectedIds.remove(site.id) } else { selectedIds.insert(site.id) }
                                } label: {
                                    HStack(spacing: 12) {
                                        SiteFaviconView(address: site.address, name: site.name, size: 28, cornerRadius: 7)
                                        VStack(alignment: .leading, spacing: 2) {
                                            Text(site.name)
                                                .font(.subheadline.weight(.semibold))
                                                .foregroundStyle(.primary)
                                            Text(URL(string: site.address)?.host ?? site.address)
                                                .font(.caption2)
                                                .foregroundStyle(.primary.opacity(0.62))
                                                .lineLimit(1)
                                        }
                                        Spacer()
                                        Image(systemName: checked ? "checkmark.circle.fill" : "circle")
                                            .font(.title3)
                                            .foregroundStyle(checked ? ReelEvoTheme.accent : .primary.opacity(0.38))
                                    }
                                    .padding(.vertical, 10)
                                    .contentShape(Rectangle())
                                }
                                .buttonStyle(.plain)

                                if idx < filtered.count - 1 {
                                    Divider().opacity(0.45)
                                }
                            }
                        }
                        .glassCard(cornerRadius: 18, padding: 14)
                        .padding(.horizontal, 16)
                    }
                    .padding(.bottom, 24)
                }
            }
            .searchable(text: $filterText, prompt: "筛选站点名称或域名")
            .navigationTitle("选择搜索站点")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .confirmationAction) {
                    Button("完成") { dismiss() }
                        .fontWeight(.semibold)
                }
            }
        }
    }
}

private struct FlowChipGrid<Content: View>: View {
    let items: [String]
    let content: (String) -> Content

    var body: some View {
        LazyVGrid(columns: [GridItem(.adaptive(minimum: 84), spacing: 8)], alignment: .leading, spacing: 8) {
            ForEach(items, id: \.self) { item in
                content(item)
            }
        }
    }
}

private struct PresetDropDelegate: DropDelegate {
    let item: EvoPreset
    @Binding var presets: [EvoPreset]
    @Binding var dragging: EvoPreset?
    let onCommit: ([EvoPreset]) -> Void

    func performDrop(info: DropInfo) -> Bool {
        dragging = nil
        onCommit(presets)
        return true
    }

    func dropEntered(info: DropInfo) {
        guard let dragging, dragging.id != item.id,
              let from = presets.firstIndex(where: { $0.id == dragging.id }),
              let to = presets.firstIndex(where: { $0.id == item.id }) else { return }
        withAnimation(.easeInOut(duration: 0.2)) {
            presets.move(fromOffsets: IndexSet(integer: from), toOffset: to > from ? to + 1 : to)
        }
    }
}

/// 支持豆瓣防盗链 Referer 的远程图片组件（带内存缓存）
struct RemoteImageView: View {
    let urlString: String?
    var placeholderIcon: String = "film"
    var contentMode: ContentMode = .fill
    var onImageLoaded: ((UIImage) -> Void)? = nil

    @State private var uiImage: UIImage?
    @State private var loadedKey = ""

    var body: some View {
        ZStack {
            if let uiImage {
                Image(uiImage: uiImage)
                    .resizable()
                    .aspectRatio(contentMode: contentMode)
            } else {
                LinearGradient(
                    colors: [Color.secondary.opacity(0.20), Color.secondary.opacity(0.08)],
                    startPoint: .top, endPoint: .bottom
                )
                Image(systemName: placeholderIcon)
                    .font(.body)
                    .foregroundStyle(.secondary)
            }
        }
        .task(id: urlString ?? "") {
            guard let raw = urlString?.trimmingCharacters(in: .whitespacesAndNewlines),
                  !raw.isEmpty,
                  let url = URL(string: raw) else {
                uiImage = nil
                loadedKey = ""
                return
            }
            if loadedKey == raw && uiImage != nil { return }
            if let cached = RemoteImageCache.shared.object(forKey: raw as NSString) {
                uiImage = cached
                loadedKey = raw
                onImageLoaded?(cached)
                return
            }
            var req = URLRequest(url: url, cachePolicy: .returnCacheDataElseLoad, timeoutInterval: 12)
            req.setValue("Mozilla/5.0 (iPhone; CPU iPhone OS 17_0 like Mac OS X) AppleWebKit/605.1.15 (KHTML, like Gecko) Version/17.0 Mobile/15E148 Safari/604.1", forHTTPHeaderField: "User-Agent")
            let host = url.host?.lowercased() ?? ""
            if host.contains("doubanio.com") || host.contains("douban.com") {
                req.setValue("https://movie.douban.com/", forHTTPHeaderField: "Referer")
            }
            if let (data, resp) = try? await URLSession.shared.data(for: req),
               let http = resp as? HTTPURLResponse,
               (200...299).contains(http.statusCode),
               let img = UIImage(data: data) {
                RemoteImageCache.shared.setObject(img, forKey: raw as NSString)
                uiImage = img
                loadedKey = raw
                onImageLoaded?(img)
            }
        }
    }
}

private extension UIImage {
    /// 快速抽取图片平均主色（1x1 下采样），用于详情页背景与渐变无缝融合
    func dominantTintColor(isDark: Bool) -> Color? {
        guard let cg = self.cgImage else { return nil }
        var pixel: [UInt8] = [0, 0, 0, 0]
        guard let ctx = CGContext(
            data: &pixel,
            width: 1,
            height: 1,
            bitsPerComponent: 8,
            bytesPerRow: 4,
            space: CGColorSpaceCreateDeviceRGB(),
            bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue
        ) else { return nil }
        ctx.interpolationQuality = .low
        ctx.draw(cg, in: CGRect(x: 0, y: 0, width: 1, height: 1))
        let r = Double(pixel[0]) / 255.0
        let g = Double(pixel[1]) / 255.0
        let b = Double(pixel[2]) / 255.0
        if isDark {
            // 暗色模式：压低亮度，营造统一影院氛围底色
            return Color(red: r * 0.28 + 0.03, green: g * 0.28 + 0.03, blue: b * 0.28 + 0.04)
        } else {
            // 浅色模式：柔化提亮，保持文字清晰高对比
            return Color(red: r * 0.14 + 0.84, green: g * 0.14 + 0.84, blue: b * 0.14 + 0.85)
        }
    }
}

private final class RemoteImageCache {
    static let shared: NSCache<NSString, UIImage> = {
        let c = NSCache<NSString, UIImage>()
        c.countLimit = 180
        return c
    }()
}

/// 精简紧凑评分标签
struct CompactRatingBadge: View {
    let label: String
    let score: String
    let bg: Color
    let fg: Color

    var body: some View {
        HStack(spacing: 2.5) {
            Text(label)
                .font(.system(size: 7.5, weight: .heavy))
                .padding(.horizontal, 3.5)
                .padding(.vertical, 1)
                .background(bg, in: RoundedRectangle(cornerRadius: 3, style: .continuous))
                .foregroundStyle(fg)
            Text(score)
                .font(.system(size: 10.5, weight: .bold).monospacedDigit())
                .foregroundStyle(.primary)
        }
    }
}

/// 多平台精简评分栏（豆瓣、IMDb、TMDB、RT 影评人/观众、MTC 影评人/用户）
struct CompactRatingsStrip: View {
    var douban: String? = nil
    var imdb: String? = nil
    var tmdb: String? = nil
    var rtCritics: String? = nil
    var rtAudience: String? = nil
    var mtcCritic: String? = nil
    var mtcUser: String? = nil
    var doubanUrl: String? = nil
    var imdbUrl: String? = nil
    var tmdbUrl: String? = nil
    var rtUrl: String? = nil
    var mtcUrl: String? = nil
    var centered: Bool = false
    var onOpenUrl: ((URL) -> Void)? = nil

    private var hasAny: Bool {
        [douban, imdb, tmdb, rtCritics, rtAudience, mtcCritic, mtcUser].contains { ($0 ?? "").isEmpty == false }
    }

    private func mtcColor(_ raw: String) -> Color {
        let val = Double(raw) ?? 0
        if val >= 61 { return Color(red: 0.25, green: 0.72, blue: 0.30) }
        if val >= 40 { return Color(red: 0.96, green: 0.72, blue: 0.14) }
        return Color(red: 0.88, green: 0.26, blue: 0.24)
    }

    @ViewBuilder
    private func linkWrap<Content: View>(_ urlString: String?, @ViewBuilder content: () -> Content) -> some View {
        if let onOpenUrl, let raw = urlString, !raw.isEmpty, let url = URL(string: raw) {
            Button {
                ReelEvoHaptics.light()
                onOpenUrl(url)
            } label: {
                content()
            }
            .buttonStyle(.plain)
        } else {
            content()
        }
    }

    var body: some View {
        if hasAny {
            ScrollView(.horizontal, showsIndicators: false) {
                HStack(spacing: 9) {
                    if let db = douban, !db.isEmpty {
                        linkWrap(doubanUrl) {
                            CompactRatingBadge(label: "豆", score: db, bg: Color(red: 0.17, green: 0.65, blue: 0.25), fg: .white)
                        }
                    }
                    if let im = imdb, !im.isEmpty {
                        linkWrap(imdbUrl) {
                            CompactRatingBadge(label: "IMDb", score: im, bg: Color(red: 0.96, green: 0.77, blue: 0.09), fg: .black)
                        }
                    }
                    if let tm = tmdb, !tm.isEmpty {
                        linkWrap(tmdbUrl) {
                            CompactRatingBadge(label: "TMDB", score: tm, bg: Color(red: 0.05, green: 0.37, blue: 0.42), fg: .white)
                        }
                    }
                    if let rtc = rtCritics, !rtc.isEmpty {
                        linkWrap(rtUrl) {
                            iconScore(icon: "circle.fill", iconColor: Color(red: 0.92, green: 0.22, blue: 0.18), score: rtc)
                        }
                    }
                    if let rta = rtAudience, !rta.isEmpty {
                        linkWrap(rtUrl) {
                            iconScore(icon: "popcorn.fill", iconColor: Color(red: 0.96, green: 0.65, blue: 0.12), score: rta)
                        }
                    }
                    if let mc = mtcCritic, !mc.isEmpty {
                        linkWrap(mtcUrl) {
                            CompactRatingBadge(label: "M", score: mc, bg: mtcColor(mc), fg: .white)
                        }
                    }
                    if let mu = mtcUser, !mu.isEmpty {
                        linkWrap(mtcUrl) {
                            HStack(spacing: 3) {
                                Image(systemName: "person.circle.fill")
                                    .font(.system(size: 10.5))
                                    .foregroundStyle(Color(red: 0.25, green: 0.72, blue: 0.30))
                                Text(mu)
                                    .font(.system(size: 10.5, weight: .bold).monospacedDigit())
                                    .foregroundStyle(.primary)
                            }
                        }
                    }
                }
                .frame(minWidth: centered ? UIScreen.main.bounds.width - 32 : nil)
            }
        }
    }

    private func iconScore(icon: String, iconColor: Color, score: String) -> some View {
        HStack(spacing: 3) {
            Image(systemName: icon)
                .font(.system(size: 9.5))
                .foregroundStyle(iconColor)
            Text(score)
                .font(.system(size: 10.5, weight: .bold).monospacedDigit())
                .foregroundStyle(.primary)
        }
    }
}

/// 精简影视卡片：海报、片名、年份、类型、多平台小评分与自适应剧情简介（无「查看详情」指引）
struct MediaHeroCard: View {
    let group: EvoMediaGroup

    private var doubanScore: String? { group.doubanRating }
    private var genreLine: String {
        var parts: [String] = []
        if let mt = group.mediaType, !mt.isEmpty { parts.append(mt) }
        if let gs = group.genres, !gs.isEmpty { parts.append(contentsOf: gs.prefix(3)) }
        return parts.joined(separator: " · ")
    }

    var body: some View {
        HStack(alignment: .top, spacing: 12) {
            RemoteImageView(urlString: group.poster, placeholderIcon: "film", contentMode: .fill)
                .frame(width: 84, height: 122)
                .clipShape(RoundedRectangle(cornerRadius: 11, style: .continuous))
                .shadow(color: .black.opacity(0.24), radius: 6, y: 3)

            VStack(alignment: .leading, spacing: 6) {
                HStack(alignment: .firstTextBaseline, spacing: 6) {
                    Text(group.title)
                        .font(.subheadline.weight(.bold))
                        .foregroundStyle(.primary)
                        .lineLimit(2)
                    if let year = group.year, !year.isEmpty {
                        Text(year)
                            .font(.caption2.monospacedDigit())
                            .foregroundStyle(.secondary)
                    }
                }

                if !genreLine.isEmpty {
                    Text(genreLine)
                        .font(.caption2)
                        .foregroundStyle(.secondary)
                        .lineLimit(1)
                }

                CompactRatingsStrip(
                    douban: doubanScore,
                    imdb: group.imdbRating
                )

                if let overview = group.overview, !overview.isEmpty {
                    Text(overview)
                        .font(.caption2)
                        .foregroundStyle(.secondary)
                        .lineLimit(3)
                        .lineSpacing(2)
                }

                Spacer(minLength: 0)
            }
            .frame(maxWidth: .infinity, minHeight: 122, alignment: .topLeading)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .glassCard(cornerRadius: 16, padding: 12)
    }
}

/// 搜索结果页内嵌的资源列表（位于对应影视卡片正下方，与 Web 端保持整合体验）
struct InlineGroupResourcesView: View {
    @ObservedObject var engine: EvoEngineService
    let group: EvoMediaGroup
    let defaultExpanded: Bool

    @State private var selectedResolution = "全部"
    @State private var onlyFree = false
    @State private var sortMode: HitSort = .seeders
    @State private var showAll = false
    @State private var collapsedSectionKeys: Set<String> = []
    @State private var pushingHit: EvoHit?

    enum HitSort: String, CaseIterable {
        case seeders = "做种数"
        case size = "体积"
    }

    private var resolutions: [String] {
        let vals = Set(group.hits.compactMap(\.resolution).filter { !$0.isEmpty })
        return ["全部"] + vals.sorted()
    }

    private var filteredHits: [EvoHit] {
        group.hits.filter { hit in
            if selectedResolution != "全部" && hit.resolution != selectedResolution { return false }
            if onlyFree && !(hit.tags ?? []).contains(where: { $0.localizedCaseInsensitiveContains("free") || $0.contains("免费") }) { return false }
            return true
        }
        .sorted {
            switch sortMode {
            case .seeders: return $0.seederInt > $1.seederInt
            case .size: return ReelEvoSizeParser.bytes(from: $0.size) > ReelEvoSizeParser.bytes(from: $1.size)
            }
        }
    }

    private var visibleHits: [EvoHit] {
        if defaultExpanded || showAll { return filteredHits }
        return Array(filteredHits.prefix(6))
    }

    private func resolutionRank(_ res: String) -> Int {
        switch res.uppercased() {
        case "4320P", "8K": return 0
        case "2160P", "4K": return 1
        case "1080P", "1080I": return 2
        case "720P": return 3
        case "576P", "480P": return 4
        default: return 5
        }
    }

    private func sourceRank(_ src: String) -> Int {
        switch src.uppercased() {
        case "REMUX": return 0
        case "BLURAY": return 1
        case "WEB-DL": return 2
        case "WEBRIP": return 3
        case "HDTV": return 4
        default: return 5
        }
    }

    private func bucketSource(for hit: EvoHit) -> String {
        let upper = hit.title.uppercased()
        if upper.contains("REMUX") { return "REMUX" }
        if upper.contains("BLURAY") || upper.contains("BLU-RAY") { return "BluRay" }
        if upper.contains("WEB-DL") || upper.contains("WEBDL") { return "WEB-DL" }
        if upper.contains("WEBRIP") { return "WEBRip" }
        if upper.contains("HDTV") { return "HDTV" }
        if let src = hit.source, !src.isEmpty { return src }
        return "其他"
    }

    private var groupedSections: [(key: String, resolution: String, source: String, hits: [EvoHit])] {
        var map: [String: (resolution: String, source: String, hits: [EvoHit])] = [:]
        for hit in visibleHits {
            let res = (hit.resolution?.isEmpty == false ? hit.resolution! : "其他")
            let src = bucketSource(for: hit)
            let k = "\(res)|\(src)"
            if var existing = map[k] {
                existing.hits.append(hit)
                map[k] = existing
            } else {
                map[k] = (res, src, [hit])
            }
        }
        return map.map { (key: $0.key, resolution: $0.value.resolution, source: $0.value.source, hits: $0.value.hits) }
            .sorted { a, b in
                let ra = resolutionRank(a.resolution)
                let rb = resolutionRank(b.resolution)
                if ra != rb { return ra < rb }
                let sa = sourceRank(a.source)
                let sb = sourceRank(b.source)
                if sa != sb { return sa < sb }
                return a.hits.count > b.hits.count
            }
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            ScrollView(.horizontal, showsIndicators: false) {
                HStack(spacing: 6) {
                    Text("\(filteredHits.count) 条资源")
                        .font(.caption2.monospacedDigit().weight(.semibold))
                        .foregroundStyle(.secondary)
                        .padding(.trailing, 2)

                    ForEach(resolutions, id: \.self) { res in
                        Button(res) {
                            selectedResolution = res
                        }
                        .font(.caption2.weight(selectedResolution == res ? .semibold : .regular))
                        .padding(.horizontal, 9)
                        .padding(.vertical, 5)
                        .background(selectedResolution == res ? ReelEvoTheme.accent.opacity(0.20) : Color.secondary.opacity(0.14), in: Capsule())
                        .foregroundStyle(selectedResolution == res ? ReelEvoTheme.accent : .primary)
                        .buttonStyle(.plain)
                    }

                    Button {
                        onlyFree.toggle()
                    } label: {
                        Text("仅免费")
                            .font(.caption2.weight(onlyFree ? .semibold : .regular))
                            .padding(.horizontal, 9)
                            .padding(.vertical, 5)
                            .background(onlyFree ? ReelEvoTheme.upload.opacity(0.22) : Color.secondary.opacity(0.14), in: Capsule())
                            .foregroundStyle(onlyFree ? ReelEvoTheme.upload : .primary)
                    }
                    .buttonStyle(.plain)

                    Menu {
                        ForEach(HitSort.allCases, id: \.self) { mode in
                            Button {
                                sortMode = mode
                            } label: {
                                Label("按\(mode.rawValue)", systemImage: sortMode == mode ? "checkmark" : "")
                            }
                        }
                    } label: {
                        Label(sortMode.rawValue, systemImage: "arrow.up.arrow.down")
                            .font(.caption2.weight(.medium))
                            .padding(.horizontal, 9)
                            .padding(.vertical, 5)
                            .background(.ultraThinMaterial, in: Capsule())
                    }
                }
            }

            if !groupedSections.isEmpty {
                VStack(spacing: 0) {
                    ForEach(Array(groupedSections.enumerated()), id: \.element.key) { sIdx, section in
                        let isCollapsed = collapsedSectionKeys.contains(section.key)
                        Button {
                            ReelEvoHaptics.light()
                            withAnimation(.easeInOut(duration: 0.2)) {
                                if isCollapsed {
                                    collapsedSectionKeys.remove(section.key)
                                } else {
                                    collapsedSectionKeys.insert(section.key)
                                }
                            }
                        } label: {
                            HStack(spacing: 6) {
                                Text(section.resolution)
                                    .font(.system(size: 10, weight: .bold))
                                    .padding(.horizontal, 6)
                                    .padding(.vertical, 2)
                                    .background(ReelEvoTheme.info.opacity(0.18), in: Capsule())
                                    .foregroundStyle(ReelEvoTheme.info)
                                Text(section.source)
                                    .font(.system(size: 10, weight: .semibold))
                                    .padding(.horizontal, 6)
                                    .padding(.vertical, 2)
                                    .background(Color.purple.opacity(0.16), in: Capsule())
                                    .foregroundStyle(Color.purple)
                                Spacer()
                                Text("\(section.hits.count) 条")
                                    .font(.system(size: 10).monospacedDigit())
                                    .foregroundStyle(.secondary)
                                Image(systemName: isCollapsed ? "chevron.right" : "chevron.down")
                                    .font(.system(size: 10, weight: .semibold))
                                    .foregroundStyle(.secondary)
                            }
                            .padding(.top, sIdx == 0 ? 0 : 10)
                            .padding(.bottom, 6)
                            .contentShape(Rectangle())
                        }
                        .buttonStyle(.plain)

                        if !isCollapsed {
                            ForEach(Array(section.hits.enumerated()), id: \.element.id) { idx, hit in
                                Button {
                                    ReelEvoHaptics.light()
                                    pushingHit = hit
                                } label: {
                                    TorrentHitRow(
                                        hit: hit,
                                        siteAddress: engine.sites.first(where: { $0.id == hit.siteId })?.address
                                    )
                                }
                                .buttonStyle(.plain)

                                if idx < section.hits.count - 1 {
                                    Divider()
                                        .opacity(0.45)
                                }
                            }
                        }

                        if sIdx < groupedSections.count - 1 {
                            Divider()
                                .opacity(isCollapsed ? 0.35 : 0.6)
                        }
                    }
                }
                .frame(maxWidth: .infinity, alignment: .leading)
                .glassCard(cornerRadius: 16, padding: 12)
            }

            if !defaultExpanded && filteredHits.count > 6 {
                Button {
                    withAnimation(.spring()) { showAll.toggle() }
                } label: {
                    HStack(spacing: 4) {
                        Text(showAll ? "收起资源" : "展开全部 \(filteredHits.count) 条资源")
                        Image(systemName: showAll ? "chevron.up" : "chevron.down")
                    }
                    .font(.caption.weight(.medium))
                    .foregroundStyle(ReelEvoTheme.accent)
                    .frame(maxWidth: .infinity)
                    .padding(.vertical, 8)
                    .background(ReelEvoTheme.accent.opacity(0.10), in: RoundedRectangle(cornerRadius: 12, style: .continuous))
                }
                .buttonStyle(.plain)
            }
        }
        .sheet(item: $pushingHit) { hit in
            PushTorrentSheet(engine: engine, hit: hit, group: group)
                .presentationDetents([.medium, .large])
                .presentationDragIndicator(.visible)
        }
    }
}

struct TorrentHitRow: View {
    let hit: EvoHit
    let siteAddress: String?

    private var hasChineseSub: Bool {
        let joined = "\(hit.title) \(hit.subtitle ?? "") \((hit.tags ?? []).joined(separator: " "))"
        return joined.contains("中字")
            || joined.contains("字幕")
            || joined.contains("简繁")
            || joined.contains("双语")
            || joined.localizedCaseInsensitiveContains("chi")
            || joined.localizedCaseInsensitiveContains("chs")
            || joined.localizedCaseInsensitiveContains("cht")
    }

    private var promoBadge: String? {
        for tag in hit.tags ?? [] {
            let lower = tag.lowercased()
            if lower.contains("2xfree") || tag.contains("2x免费") { return "2xFree" }
            if lower == "free" || lower.contains("free") || tag.contains("免费") { return "Free" }
            if tag.contains("50%") { return "50%" }
            if tag.contains("30%") { return "30%" }
            if tag.contains("70%") { return "70%" }
        }
        return nil
    }

    private var sourceTag: String? {
        let upper = hit.title.uppercased()
        if upper.contains("REMUX") { return "REMUX" }
        if upper.contains("BLURAY") || upper.contains("BLU-RAY") { return "BluRay" }
        if upper.contains("WEB-DL") || upper.contains("WEBDL") { return "WEB-DL" }
        if upper.contains("WEBRIP") { return "WEBRip" }
        if upper.contains("HDTV") { return "HDTV" }
        return hit.source
    }

    private var releaseGroup: String? {
        let cleaned = hit.title.trimmingCharacters(in: .whitespacesAndNewlines)
        guard let dash = cleaned.lastIndex(of: "-") else { return nil }
        let candidate = String(cleaned[cleaned.index(after: dash)...])
            .trimmingCharacters(in: CharacterSet(charactersIn: " []()@"))
            .split(separator: " ")
            .first.map(String.init) ?? ""
        guard candidate.count >= 2, candidate.count <= 18,
              candidate.range(of: "^[A-Za-z0-9@._]+$", options: .regularExpression) != nil else {
            return nil
        }
        let lower = candidate.lowercased()
        if ["dl", "ray", "rip", "hd", "tv", "10", "264", "265"].contains(lower) { return nil }
        return candidate
    }

    private var formattedPublishedAt: String? {
        guard let raw = hit.publishedAt?.trimmingCharacters(in: .whitespacesAndNewlines), !raw.isEmpty else {
            return nil
        }
        if raw.count >= 10, raw.contains("-") {
            return String(raw.prefix(10))
        }
        return raw
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 5) {
            HStack(spacing: 4) {
                HStack(spacing: 4) {
                    if let siteAddress, !siteAddress.isEmpty {
                        SiteFaviconView(address: siteAddress, name: hit.siteName, size: 18, cornerRadius: 4)
                    }
                    Text(hit.siteName)
                        .font(.system(size: 10, weight: .bold))
                        .foregroundStyle(ReelEvoTheme.accent)
                        .lineLimit(1)
                }
                .padding(.horizontal, 6)
                .padding(.vertical, 2)
                .background(ReelEvoTheme.accent.opacity(0.14), in: Capsule())

                if let promo = promoBadge {
                    tinyBadge(promo, color: ReelEvoTheme.upload)
                }
                if let res = hit.resolution, !res.isEmpty {
                    tinyBadge(res, color: ReelEvoTheme.info)
                }
                if let src = sourceTag, !src.isEmpty {
                    tinyBadge(src, color: .purple)
                }
                if let grp = releaseGroup {
                    tinyBadge(grp, color: .secondary)
                }
                if hasChineseSub {
                    tinyBadge("中字", color: ReelEvoTheme.amber)
                }

                Spacer(minLength: 4)
            }

            Text(hit.title)
                .font(.caption.weight(.medium))
                .foregroundStyle(.primary)
                .lineLimit(2)

            if let subText = hit.subtitleText?.trimmingCharacters(in: .whitespacesAndNewlines), !subText.isEmpty {
                Text(subText)
                    .font(.caption2)
                    .foregroundStyle(.secondary)
                    .lineLimit(2)
            }

            HStack(spacing: 10) {
                if let size = hit.size, !size.isEmpty {
                    Label(size, systemImage: "internaldrive")
                        .foregroundStyle(.secondary)
                }
                Label("\(hit.seederInt)", systemImage: "arrow.up")
                    .foregroundStyle(ReelEvoTheme.upload)
                if let leech = hit.leechers, !leech.isEmpty, leech != "0" {
                    Label(leech, systemImage: "arrow.down")
                        .foregroundStyle(ReelEvoTheme.download)
                }
                Spacer(minLength: 4)
                if let pub = formattedPublishedAt {
                    Text(pub)
                        .foregroundStyle(.tertiary)
                }
            }
            .font(.system(size: 10.5, weight: .medium).monospacedDigit())
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(.vertical, 9)
        .contentShape(Rectangle())
    }

    private func tinyBadge(_ text: String, color: Color) -> some View {
        Text(text)
            .font(.system(size: 9.5, weight: .semibold))
            .padding(.horizontal, 5)
            .padding(.vertical, 1.5)
            .background(color.opacity(0.16), in: RoundedRectangle(cornerRadius: 4, style: .continuous))
            .foregroundStyle(color)
            .lineLimit(1)
    }
}

/// Rex 风格影视详情页（超大沉浸式背景图、TMDB Logo 片名、紧凑元信息/评分条、演职员 + 豆瓣短评/长评全文阅读）
struct MediaDetailView: View {
    @ObservedObject var engine: EvoEngineService
    @Environment(\.colorScheme) private var colorScheme
    let group: EvoMediaGroup
    @State private var detail: EvoMediaDetail?
    @State private var loading = true
    @State private var overviewExpanded = false
    @State private var commentTab = 0
    @State private var readingReview: EvoDoubanReview?
    @State private var backdropImage: UIImage?
    @State private var openingRatingURL: IdentifiableURL?

    private var ambientColor: Color {
        if let tint = backdropImage?.dominantTintColor(isDark: colorScheme == .dark) {
            return tint
        }
        return Color(UIColor.systemBackground)
    }

    private var displayTitle: String { detail?.title ?? group.title }
    private var displayTagline: String? { detail?.tagline }
    private var displayYear: String? { detail?.year ?? group.year }
    private var displayReleaseDate: String? {
        guard let raw = detail?.releaseDate, !raw.isEmpty else { return displayYear }
        let parts = raw.split(separator: "-")
        if parts.count == 3 {
            return "\(parts[0])年\(parts[1])月\(parts[2])日"
        }
        return raw
    }
    private var displayCountries: String? {
        guard let c = detail?.countries, !c.isEmpty else { return nil }
        return c.prefix(2).joined(separator: "/")
    }
    private var displayType: String? { detail?.mediaType ?? group.mediaType }
    private var displayRuntime: String? { detail?.runtime }
    private var displayPoster: String? { detail?.poster ?? group.poster }
    private var displayBackdrop: String? { detail?.backdrop ?? group.backdrop ?? displayPoster }
    private var displayLogoUrl: String? { detail?.logoUrl }
    private var displayOverview: String? {
        if let o = detail?.overview, !o.isEmpty { return o }
        return group.overview
    }
    private var displayGenres: [String] {
        if let g = detail?.genres, !g.isEmpty { return g }
        return group.genres ?? []
    }
    private var imdbScore: String? { detail?.imdbRating ?? group.imdbRating }
    private var tmdbScore: String? { detail?.tmdbRating ?? group.tmdbRating }
    private var doubanScore: String? { detail?.doubanRating ?? group.doubanRating }
    private var rtCriticsScore: String? { detail?.rtCritics ?? group.rtCritics }
    private var rtAudienceScore: String? { detail?.rtAudience ?? group.rtAudience }
    private var mtcCriticScore: String? { detail?.mtcCritic ?? group.mtcCritic }
    private var mtcUserScore: String? { detail?.mtcUser ?? group.mtcUser }
    private var casts: [EvoCastMember] { detail?.casts ?? [] }
    private var comments: [EvoDoubanComment] { detail?.comments ?? [] }
    private var reviews: [EvoDoubanReview] { detail?.reviews ?? [] }

    private var metaParts: [String] {
        [displayReleaseDate, displayCountries, displayRuntime ?? displayType].compactMap { $0 }.filter { !$0.isEmpty }
    }

    private var heroHeight: CGFloat {
        let h = UIScreen.main.bounds.height * 0.62
        return min(max(h, 460), 580)
    }

    private var doubanLink: String? {
        detail?.doubanUrl ?? group.doubanId.map { "https://movie.douban.com/subject/\($0)/" }
    }
    private var imdbLink: String? {
        detail?.imdbUrl ?? group.imdbId.map { "https://www.imdb.com/title/\($0)/" }
    }
    private var tmdbLink: String? { detail?.tmdbUrl }
    private var rtLink: String? { detail?.rtUrl }
    private var mtcLink: String? { detail?.mtcUrl }

    var body: some View {
        ZStack {
            ambientColor
                .ignoresSafeArea()
                .animation(.easeInOut(duration: 0.35), value: backdropImage != nil)
            ScrollView {
                VStack(alignment: .leading, spacing: 16) {
                    heroHeader
                    if let overview = displayOverview, !overview.isEmpty {
                        overviewSection(overview)
                    }
                    CompactRatingsStrip(
                        douban: doubanScore,
                        imdb: imdbScore,
                        tmdb: tmdbScore,
                        rtCritics: rtCriticsScore,
                        rtAudience: rtAudienceScore,
                        mtcCritic: mtcCriticScore,
                        mtcUser: mtcUserScore,
                        doubanUrl: doubanLink,
                        imdbUrl: imdbLink,
                        tmdbUrl: tmdbLink,
                        rtUrl: rtLink,
                        mtcUrl: mtcLink,
                        centered: true,
                        onOpenUrl: { url in openingRatingURL = IdentifiableURL(url: url) }
                    )
                    .padding(.horizontal, 16)
                    if !displayGenres.isEmpty {
                        ScrollView(.horizontal, showsIndicators: false) {
                            HStack(spacing: 8) {
                                ForEach(displayGenres, id: \.self) { g in
                                    Text(g)
                                        .font(.caption.weight(.medium))
                                        .padding(.horizontal, 12)
                                        .padding(.vertical, 5)
                                        .background(Color.secondary.opacity(0.14), in: Capsule())
                                }
                            }
                            .frame(minWidth: UIScreen.main.bounds.width - 32)
                            .padding(.horizontal, 16)
                        }
                    }
                    if !casts.isEmpty {
                        castSection
                    }
                    commentsSection
                }
                .padding(.bottom, 36)
            }
            .ignoresSafeArea(edges: .top)
            .refreshable {
                ReelEvoHaptics.light()
                if let fresh = await engine.fetchMediaDetail(group: group, forceRefresh: true) {
                    withAnimation(.easeInOut(duration: 0.25)) {
                        detail = fresh
                    }
                }
            }
        }
        .navigationTitle("")
        .navigationBarTitleDisplayMode(.inline)
        .toolbarBackground(.hidden, for: .navigationBar)
        .onAppear {
            withAnimation(.easeInOut(duration: 0.22)) { engine.hideTabBar = true }
        }
        .onDisappear {
            withAnimation(.easeInOut(duration: 0.22)) { engine.hideTabBar = false }
        }
        .task {
            if let cached = engine.loadCachedMediaDetail(group: group) {
                detail = cached.detail
                loading = false
                if cached.isStale {
                    _ = await engine.fetchMediaDetail(group: group, forceRefresh: false) { fresh in
                        withAnimation(.easeInOut(duration: 0.25)) {
                            detail = fresh
                        }
                    }
                }
                return
            }
            loading = true
            detail = await engine.fetchMediaDetail(group: group)
            loading = false
        }
        .sheet(item: $readingReview) { review in
            DoubanReviewReaderSheet(engine: engine, review: review)
                .presentationDragIndicator(.visible)
        }
        .sheet(item: $openingRatingURL) { item in
            SafariWebSheet(url: item.url)
                .ignoresSafeArea()
        }
    }

    private var heroHeader: some View {
        ZStack(alignment: .bottom) {
            GeometryReader { geo in
                RemoteImageView(
                    urlString: displayBackdrop,
                    placeholderIcon: "film",
                    contentMode: .fill,
                    onImageLoaded: { img in
                        if backdropImage == nil {
                            backdropImage = img
                        }
                    }
                )
                .frame(width: geo.size.width, height: heroHeight)
                .clipped()
            }
            .frame(height: heroHeight)
            .overlay(
                LinearGradient(
                    stops: [
                        .init(color: Color.black.opacity(0.24), location: 0.0),
                        .init(color: Color.clear, location: 0.30),
                        .init(color: ambientColor.opacity(0.45), location: 0.68),
                        .init(color: ambientColor.opacity(0.90), location: 0.88),
                        .init(color: ambientColor, location: 1.0),
                    ],
                    startPoint: .top,
                    endPoint: .bottom
                )
            )

            VStack(spacing: 10) {
                if let logoUrl = displayLogoUrl, !logoUrl.isEmpty {
                    RemoteImageView(urlString: logoUrl, placeholderIcon: "film", contentMode: .fit)
                        .frame(maxWidth: 260, maxHeight: 96)
                        .shadow(color: .black.opacity(0.35), radius: 10, y: 4)
                        .padding(.horizontal, 24)
                } else {
                    Text(displayTitle)
                        .font(.system(size: 32, weight: .bold))
                        .multilineTextAlignment(.center)
                        .foregroundStyle(.primary)
                        .padding(.horizontal, 24)
                }

                if let tagline = displayTagline, !tagline.isEmpty {
                    Text(tagline)
                        .font(.subheadline)
                        .foregroundStyle(.secondary)
                        .multilineTextAlignment(.center)
                        .padding(.horizontal, 28)
                }

                if !metaParts.isEmpty {
                    Text(metaParts.joined(separator: "  ·  "))
                        .font(.caption.monospacedDigit())
                        .foregroundStyle(.secondary)
                        .multilineTextAlignment(.center)
                        .padding(.horizontal, 20)
                }
            }
            .padding(.bottom, 12)
        }
    }

    private func overviewSection(_ overview: String) -> some View {
        ExpandableOverviewText(text: overview, isExpanded: $overviewExpanded)
            .padding(.horizontal, 20)
    }

    private var castSection: some View {
        VStack(alignment: .leading, spacing: 10) {
            Text("演职员")
                .font(.subheadline.weight(.bold))
                .padding(.horizontal, 16)

            ScrollView(.horizontal, showsIndicators: false) {
                HStack(alignment: .top, spacing: 12) {
                    ForEach(casts) { person in
                        VStack(spacing: 5) {
                            RemoteImageView(urlString: person.avatar, placeholderIcon: "person.fill", contentMode: .fill)
                                .frame(width: 64, height: 64)
                                .clipShape(Circle())

                            Text(person.name)
                                .font(.caption2.weight(.medium))
                                .lineLimit(1)
                                .frame(width: 70)

                            if let role = person.role, !role.isEmpty {
                                Text(role)
                                    .font(.system(size: 10))
                                    .foregroundStyle(.secondary)
                                    .lineLimit(1)
                                    .frame(width: 70)
                            }
                        }
                    }
                }
                .padding(.horizontal, 16)
            }
        }
    }

    private var commentsSection: some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack {
                Text("豆瓣评论")
                    .font(.subheadline.weight(.bold))
                Spacer()
                if loading {
                    ProgressView().controlSize(.small)
                }
            }
            .padding(.horizontal, 16)

            Picker("评论类型", selection: $commentTab) {
                Text("短评 (\(comments.count))").tag(0)
                Text("长评 (\(reviews.count))").tag(1)
            }
            .pickerStyle(.segmented)
            .padding(.horizontal, 16)

            if commentTab == 0 {
                if comments.isEmpty && !loading {
                    emptyCommentBox("暂无豆瓣短评")
                } else if !comments.isEmpty {
                    VStack(spacing: 0) {
                        ForEach(Array(comments.enumerated()), id: \.element.id) { idx, item in
                            VStack(alignment: .leading, spacing: 7) {
                                commentAuthorRow(name: item.author, avatar: item.avatar, rating: item.rating, time: item.time, votes: item.voteCount)
                                Text(item.comment)
                                    .font(.footnote)
                                    .foregroundStyle(.primary)
                                    .lineSpacing(3)
                            }
                            .padding(.vertical, 11)
                            if idx < comments.count - 1 {
                                Divider().opacity(0.45)
                            }
                        }
                    }
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .glassCard(cornerRadius: 16, padding: 14)
                    .padding(.horizontal, 16)
                }
            } else {
                if reviews.isEmpty && !loading {
                    emptyCommentBox("暂无豆瓣长评")
                } else if !reviews.isEmpty {
                    VStack(spacing: 0) {
                        ForEach(Array(reviews.enumerated()), id: \.element.id) { idx, item in
                            Button {
                                ReelEvoHaptics.light()
                                readingReview = item
                            } label: {
                                VStack(alignment: .leading, spacing: 6) {
                                    commentAuthorRow(name: item.author, avatar: item.avatar, rating: item.rating, time: item.time, votes: item.voteCount)
                                    Text(item.title)
                                        .font(.subheadline.weight(.semibold))
                                        .foregroundStyle(.primary)
                                        .lineLimit(1)
                                    Text(item.abstract)
                                        .font(.footnote)
                                        .foregroundStyle(.secondary)
                                        .lineLimit(2)
                                        .lineSpacing(2)
                                }
                                .padding(.vertical, 10)
                                .contentShape(Rectangle())
                            }
                            .buttonStyle(.plain)
                            if idx < reviews.count - 1 {
                                Divider().opacity(0.45)
                            }
                        }
                    }
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .glassCard(cornerRadius: 16, padding: 14)
                    .padding(.horizontal, 16)
                }
            }
        }
    }

    private func emptyCommentBox(_ text: String) -> some View {
        Text(text)
            .font(.caption)
            .foregroundStyle(.secondary)
            .frame(maxWidth: .infinity, alignment: .leading)
            .glassCard(cornerRadius: 16, padding: 14)
            .padding(.horizontal, 16)
    }

    private func commentAuthorRow(name: String, avatar: String?, rating: Double?, time: String?, votes: Int?) -> some View {
        HStack(spacing: 8) {
            RemoteImageView(urlString: avatar, placeholderIcon: "person.fill", contentMode: .fill)
                .frame(width: 28, height: 28)
                .clipShape(Circle())

            VStack(alignment: .leading, spacing: 1) {
                Text(name)
                    .font(.caption.weight(.semibold))
                HStack(spacing: 6) {
                    if let r = rating, r > 0 {
                        HStack(spacing: 1) {
                            ForEach(0..<min(5, Int(r.rounded())), id: \.self) { _ in
                                Image(systemName: "star.fill")
                                    .font(.system(size: 8))
                                    .foregroundStyle(ReelEvoTheme.amber)
                            }
                        }
                    }
                    if let t = time, !t.isEmpty {
                        Text(t)
                            .font(.caption2.monospacedDigit())
                            .foregroundStyle(.secondary)
                    }
                }
            }
            Spacer()
            if let votes, votes > 0 {
                Label("\(votes)", systemImage: "hand.thumbsup")
                    .font(.caption2.monospacedDigit())
                    .foregroundStyle(.secondary)
            }
        }
    }
}

/// 豆瓣长评原生阅读器弹窗（方案 A：App 内阅读 + 右上角唤起豆瓣 App / 内置网页）
struct DoubanReviewReaderSheet: View {
    @ObservedObject var engine: EvoEngineService
    let review: EvoDoubanReview
    @Environment(\.dismiss) private var dismiss
    @State private var full: EvoDoubanReviewFull?
    @State private var loading = true
    @State private var showSafari = false

    private var webURL: URL? {
        URL(string: full?.url ?? "https://movie.douban.com/review/\(review.id)/")
    }

    private func openInDouban() {
        let appURL = URL(string: "douban://douban.com/review/\(review.id)")
        if let appURL, UIApplication.shared.canOpenURL(appURL) {
            UIApplication.shared.open(appURL)
        } else {
            showSafari = true
        }
    }

    var body: some View {
        NavigationStack {
            ScrollView {
                VStack(alignment: .leading, spacing: 14) {
                    Text(full?.title ?? review.title)
                        .font(.title3.bold())
                        .foregroundStyle(.primary)

                    HStack(spacing: 10) {
                        RemoteImageView(urlString: full?.avatar ?? review.avatar, placeholderIcon: "person.fill", contentMode: .fill)
                            .frame(width: 32, height: 32)
                            .clipShape(Circle())
                        VStack(alignment: .leading, spacing: 2) {
                            Text(full?.author ?? review.author)
                                .font(.subheadline.weight(.semibold))
                            HStack(spacing: 6) {
                                if let r = full?.rating ?? review.rating, r > 0 {
                                    HStack(spacing: 1) {
                                        ForEach(0..<min(5, Int(r.rounded())), id: \.self) { _ in
                                            Image(systemName: "star.fill")
                                                .font(.system(size: 9))
                                                .foregroundStyle(ReelEvoTheme.amber)
                                        }
                                    }
                                }
                                if let t = full?.time ?? review.time, !t.isEmpty {
                                    Text(t)
                                        .font(.caption2.monospacedDigit())
                                        .foregroundStyle(.secondary)
                                }
                            }
                        }
                        Spacer()
                        if let votes = full?.voteCount ?? review.voteCount, votes > 0 {
                            Label("\(votes)", systemImage: "hand.thumbsup")
                                .font(.caption.monospacedDigit())
                                .foregroundStyle(.secondary)
                        }
                    }

                    Divider().opacity(0.5)

                    if loading {
                        HStack(spacing: 8) {
                            ProgressView().controlSize(.small)
                            Text("正在加载完整影评…")
                                .font(.caption)
                                .foregroundStyle(.secondary)
                        }
                        .padding(.vertical, 12)
                    } else {
                        Text(full?.content.isEmpty == false ? full!.content : review.abstract)
                            .font(.body)
                            .foregroundStyle(.primary)
                            .lineSpacing(6)
                            .textSelection(.enabled)
                    }
                }
                .padding(18)
            }
            .navigationTitle("精选影评")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("关闭") { dismiss() }
                }
                ToolbarItem(placement: .topBarTrailing) {
                    Menu {
                        Button {
                            openInDouban()
                        } label: {
                            Label("在豆瓣打开", systemImage: "arrow.up.right.square")
                        }
                        Button {
                            showSafari = true
                        } label: {
                            Label("在内置网页打开", systemImage: "safari")
                        }
                    } label: {
                        Image(systemName: "ellipsis.circle")
                    }
                }
            }
            .task {
                loading = true
                full = await engine.fetchDoubanReviewFull(id: review.id)
                loading = false
            }
            .sheet(isPresented: $showSafari) {
                if let url = webURL {
                    SafariWebSheet(url: url)
                        .ignoresSafeArea()
                }
            }
        }
    }
}

private struct ExpandableOverviewText: View {
    let text: String
    @Binding var isExpanded: Bool
    @State private var isTruncated = false

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            Text(text)
                .font(.footnote)
                .foregroundStyle(.secondary)
                .lineSpacing(4)
                .lineLimit(isExpanded ? nil : 3)
                .background(
                    GeometryReader { visibleGeo in
                        Text(text)
                            .font(.footnote)
                            .lineSpacing(4)
                            .fixedSize(horizontal: false, vertical: true)
                            .background(
                                GeometryReader { fullGeo in
                                    Color.clear
                                        .onAppear {
                                            isTruncated = fullGeo.size.height > visibleGeo.size.height + 1
                                        }
                                        .onChange(of: text) { _ in
                                            isTruncated = fullGeo.size.height > visibleGeo.size.height + 1
                                        }
                                }
                            )
                            .hidden()
                    }
                )

            if isTruncated || isExpanded {
                Button(isExpanded ? "收起" : "展开") {
                    withAnimation(.easeInOut(duration: 0.2)) { isExpanded.toggle() }
                }
                .font(.caption2.weight(.semibold))
                .foregroundStyle(ReelEvoTheme.accent)
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }
}

private struct IdentifiableURL: Identifiable {
    var id: String { url.absoluteString }
    let url: URL
}

private struct SafariWebSheet: UIViewControllerRepresentable {
    let url: URL
    func makeUIViewController(context: Context) -> SFSafariViewController {
        SFSafariViewController(url: url)
    }
    func updateUIViewController(_ uiViewController: SFSafariViewController, context: Context) {}
}

struct PushTorrentSheet: View {
    @ObservedObject var engine: EvoEngineService
    let hit: EvoHit
    var group: EvoMediaGroup? = nil
    @Environment(\.dismiss) private var dismiss
    @State private var selectedServerId = ""
    @State private var selectedPath = ""
    @State private var pushing = false

    private var selectedServer: EvoDownloaderServer? {
        engine.servers.first(where: { $0.id == selectedServerId })
            ?? engine.servers.first(where: { $0.isDefault == true })
            ?? engine.servers.first
    }

    private var siteAddress: String? {
        engine.sites.first(where: { $0.id == hit.siteId })?.address
    }

    private var hasChineseSub: Bool {
        let joined = "\(hit.title) \(hit.subtitle ?? "") \(hit.subtitleText ?? "") \((hit.tags ?? []).joined(separator: " "))"
        return joined.contains("中字")
            || joined.contains("字幕")
            || joined.contains("简繁")
            || joined.contains("双语")
            || joined.localizedCaseInsensitiveContains("chi")
            || joined.localizedCaseInsensitiveContains("chs")
            || joined.localizedCaseInsensitiveContains("cht")
    }

    private var promoBadge: String? {
        for tag in hit.tags ?? [] {
            let lower = tag.lowercased()
            if lower.contains("2xfree") || tag.contains("2x免费") { return "2xFree" }
            if lower == "free" || lower.contains("free") || tag.contains("免费") { return "Free" }
            if tag.contains("50%") { return "50%" }
            if tag.contains("30%") { return "30%" }
            if tag.contains("70%") { return "70%" }
        }
        return nil
    }

    private var sourceTag: String? {
        let upper = hit.title.uppercased()
        if upper.contains("REMUX") { return "REMUX" }
        if upper.contains("BLURAY") || upper.contains("BLU-RAY") { return "BluRay" }
        if upper.contains("WEB-DL") || upper.contains("WEBDL") { return "WEB-DL" }
        if upper.contains("WEBRIP") { return "WEBRip" }
        if upper.contains("HDTV") { return "HDTV" }
        return hit.source
    }

    var body: some View {
        ZStack {
            ReelEvoBackdrop()
            VStack(spacing: 14) {
                // 顶部栏：左侧圆形关闭按钮 + 居中标题「确认下载」
                ZStack {
                    Text("确认下载")
                        .font(.headline.weight(.bold))
                    HStack {
                        Button {
                            dismiss()
                        } label: {
                            Image(systemName: "xmark")
                                .font(.system(size: 13, weight: .bold))
                                .foregroundStyle(.primary)
                                .frame(width: 32, height: 32)
                                .glassChrome()
                        }
                        .buttonStyle(.plain)
                        Spacer()
                    }
                }
                .padding(.top, 14)

                ScrollView(showsIndicators: false) {
                    VStack(alignment: .leading, spacing: 14) {
                        // 资源预览卡片（MoviePilot-App 风格）
                        VStack(alignment: .leading, spacing: 10) {
                            if let group {
                                HStack(spacing: 10) {
                                    RemoteImageView(urlString: group.poster, placeholderIcon: "film", contentMode: .fill)
                                        .frame(width: 38, height: 54)
                                        .clipShape(RoundedRectangle(cornerRadius: 7, style: .continuous))
                                    VStack(alignment: .leading, spacing: 2) {
                                        Text(group.title)
                                            .font(.subheadline.weight(.bold))
                                            .lineLimit(1)
                                        let meta = [group.mediaType, group.year].compactMap { $0 }.filter { !$0.isEmpty }.joined(separator: " · ")
                                        if !meta.isEmpty {
                                            Text(meta)
                                                .font(.caption2.monospacedDigit())
                                                .foregroundStyle(.secondary)
                                        }
                                    }
                                    Spacer()
                                }
                            }

                            ScrollView(.horizontal, showsIndicators: false) {
                                HStack(spacing: 5) {
                                    HStack(spacing: 4) {
                                        if let siteAddress, !siteAddress.isEmpty {
                                            SiteFaviconView(address: siteAddress, name: hit.siteName, size: 17, cornerRadius: 4)
                                        }
                                        Text(hit.siteName)
                                            .font(.system(size: 10, weight: .bold))
                                            .foregroundStyle(ReelEvoTheme.accent)
                                    }
                                    .padding(.horizontal, 6)
                                    .padding(.vertical, 2)
                                    .background(ReelEvoTheme.accent.opacity(0.15), in: Capsule())

                                    if let promo = promoBadge {
                                        confirmPill(promo, color: ReelEvoTheme.upload)
                                    }
                                    if let res = hit.resolution, !res.isEmpty {
                                        confirmPill(res, color: ReelEvoTheme.info)
                                    }
                                    if let src = sourceTag, !src.isEmpty {
                                        confirmPill(src, color: .purple)
                                    }
                                    if hasChineseSub {
                                        confirmPill("中字", color: ReelEvoTheme.amber)
                                    }
                                }
                            }

                            Text(hit.title)
                                .font(.footnote.weight(.semibold))
                                .foregroundStyle(.primary)
                                .lineLimit(3)

                            if let subText = hit.subtitleText?.trimmingCharacters(in: .whitespacesAndNewlines), !subText.isEmpty {
                                Text(subText)
                                    .font(.caption2)
                                    .foregroundStyle(.secondary)
                                    .lineLimit(2)
                            }

                            HStack(spacing: 12) {
                                if let size = hit.size, !size.isEmpty {
                                    Label(size, systemImage: "internaldrive")
                                        .foregroundStyle(.secondary)
                                }
                                Label("做种 \(hit.seederInt)", systemImage: "arrow.up")
                                    .foregroundStyle(ReelEvoTheme.upload)
                                Spacer()
                                if let pub = hit.publishedAt, !pub.isEmpty {
                                    Text(String(pub.prefix(10)))
                                        .foregroundStyle(.tertiary)
                                }
                            }
                            .font(.caption2.monospacedDigit().weight(.medium))
                        }
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .glassCard(cornerRadius: 16, padding: 14)

                        // 下载配置
                        VStack(alignment: .leading, spacing: 8) {
                            Text("下载配置")
                                .font(.caption.weight(.semibold))
                                .foregroundStyle(.secondary)
                                .padding(.horizontal, 4)

                            if engine.servers.isEmpty {
                                Text("暂无下载器，请先在「下载」Tab 添加")
                                    .font(.footnote)
                                    .foregroundStyle(.secondary)
                                    .frame(maxWidth: .infinity, alignment: .leading)
                                    .glassCard(cornerRadius: 16, padding: 14)
                            } else {
                                VStack(spacing: 0) {
                                    HStack {
                                        Label("下载器", systemImage: "arrow.down.circle")
                                            .font(.subheadline)
                                            .foregroundStyle(.primary)
                                        Spacer()
                                        Picker("下载器", selection: $selectedServerId) {
                                            ForEach(engine.servers) { srv in
                                                Text(srv.name).tag(srv.id)
                                            }
                                        }
                                        .labelsHidden()
                                        .tint(ReelEvoTheme.accent)
                                    }
                                    .padding(.vertical, 6)

                                    Divider().opacity(0.45)

                                    if let dirs = selectedServer?.directories, !dirs.isEmpty {
                                        HStack {
                                            Label("保存目录", systemImage: "folder")
                                                .font(.subheadline)
                                                .foregroundStyle(.primary)
                                            Spacer()
                                            Picker("保存目录", selection: $selectedPath) {
                                                Text("默认目录").tag("")
                                                ForEach(dirs) { dir in
                                                    Text("\(dir.name) (\(dir.path))").tag(dir.path)
                                                }
                                            }
                                            .labelsHidden()
                                            .tint(ReelEvoTheme.accent)
                                        }
                                        .padding(.vertical, 6)
                                    } else {
                                        HStack(spacing: 10) {
                                            Label("保存路径", systemImage: "folder")
                                                .font(.subheadline)
                                                .foregroundStyle(.primary)
                                            TextField("可选，留空使用默认", text: $selectedPath)
                                                .font(.footnote)
                                                .multilineTextAlignment(.trailing)
                                        }
                                        .padding(.vertical, 6)
                                    }
                                }
                                .glassCard(cornerRadius: 16, padding: 12)
                            }
                        }
                    }
                    .padding(.bottom, 8)
                }

                // 底部全宽主操作按钮
                Button {
                    guard let srv = selectedServer else { return }
                    pushing = true
                    ReelEvoHaptics.light()
                    Task {
                        let ok = await engine.pushTorrent(hit: hit, serverId: srv.id, savePath: selectedPath)
                        pushing = false
                        if ok {
                            ReelEvoHaptics.success()
                            dismiss()
                        }
                    }
                } label: {
                    HStack(spacing: 8) {
                        if pushing {
                            ProgressView()
                                .tint(.white)
                                .controlSize(.small)
                        } else {
                            Image(systemName: "arrow.down.circle.fill")
                        }
                        Text(pushing ? "正在添加…" : "添加到下载")
                            .font(.subheadline.weight(.bold))
                    }
                    .frame(maxWidth: .infinity)
                    .frame(height: 48)
                    .background(selectedServer == nil ? Color.secondary.opacity(0.35) : ReelEvoTheme.accent, in: Capsule())
                    .foregroundStyle(.white)
                }
                .buttonStyle(.plain)
                .disabled(selectedServer == nil || pushing)
                .padding(.bottom, 12)
            }
            .padding(.horizontal, 16)
        }
        .onAppear {
            if let srv = selectedServer {
                selectedServerId = srv.id
                selectedPath = srv.directories?.first(where: { $0.isDefault == true })?.path ?? ""
            }
        }
    }

    private func confirmPill(_ text: String, color: Color) -> some View {
        Text(text)
            .font(.system(size: 10, weight: .semibold))
            .padding(.horizontal, 6)
            .padding(.vertical, 2)
            .background(color.opacity(0.18), in: Capsule())
            .foregroundStyle(color)
            .lineLimit(1)
    }
}
