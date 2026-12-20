//
//  EvoEngineService.swift
//  Pocket Evo
//

import Foundation
import WebKit
import Combine
import CryptoKit

@MainActor
final class EvoEngineService: ObservableObject {
    static let shared = EvoEngineService()

    @Published var isReady = false
    @Published var sites: [EvoSite] = []
    @Published var presets: [EvoPreset] = []
    @Published var servers: [EvoDownloaderServer] = []
    @Published var logs: [EvoLogEntry] = []
    @Published var catalogTotal = 0

    @Published var mediaGroups: [EvoMediaGroup] = []
    @Published var searchErrors: [EvoSearchError] = []
    @Published var isSearching = false
    @Published var searchProgress: (done: Int, total: Int) = (0, 0)
    @Published var searchResultSavedAt: Date?
    @Published var isShowingCachedSearch = false
    @Published var lastSearchKeyword = ""

    static let searchCacheTTL: TimeInterval = 24 * 60 * 60
    private let lastSearchKeywordKey = "reelEvo.lastSearchKeyword"
    private let lastSearchSiteIdsKey = "reelEvo.lastSearchSiteIds"
    private var lastSearchSiteIds: [String]?

    @Published var isReadingSites = false
    @Published var readProgress: (done: Int, total: Int) = (0, 0)

    @Published var toastMessage: String?
    @Published var errorMessage: String?
    @Published var hideTabBar = false
    @Published var showSplash = false

    private weak var webView: WKWebView?
    private var pendingCalls: [String: CheckedContinuation<Data, Error>] = [:]
    private let decoder = JSONDecoder()

    private init() {
        restoreLastSearchFromCache()
    }

    func attach(webView: WKWebView) {
        self.webView = webView
    }

    func handleBridgeMessage(_ body: Any) {
        guard let dict = body as? [String: Any] else { return }
        if let event = dict["event"] as? String {
            let payload = dict["payload"] as? [String: Any] ?? [:]
            switch event {
            case "engineReady":
                isReady = true
                Task { await bootstrap() }
            case "searchProgress":
                searchProgress = (payload["done"] as? Int ?? 0, payload["total"] as? Int ?? 0)
            case "readProgress":
                readProgress = (payload["done"] as? Int ?? 0, payload["total"] as? Int ?? 0)
            case "logUpdated":
                if let rawLogs = payload["logs"],
                   let data = try? JSONSerialization.data(withJSONObject: rawLogs),
                   let parsed = try? decoder.decode([EvoLogEntry].self, from: data) {
                    logs = parsed
                }
            default:
                break
            }
            return
        }

        guard let id = dict["id"] as? String,
              let cont = pendingCalls.removeValue(forKey: id) else { return }
        let ok = dict["ok"] as? Bool ?? false
        if ok {
            let rawData = dict["data"] ?? NSNull()
            if JSONSerialization.isValidJSONObject(rawData),
               let json = try? JSONSerialization.data(withJSONObject: rawData) {
                cont.resume(returning: json)
            } else if let str = rawData as? String, let data = str.data(using: .utf8) {
                cont.resume(returning: data)
            } else {
                cont.resume(returning: Data("{}".utf8))
            }
        } else {
            let errText = (dict["error"] as? String) ?? "未知错误"
            cont.resume(throwing: NSError(domain: "PocketEvo", code: 1, userInfo: [NSLocalizedDescriptionKey: errText]))
        }
    }

    private func callRaw(_ method: String, params: [String: Any] = [:]) async throws -> Data {
        guard let webView = webView else {
            throw NSError(domain: "PocketEvo", code: 2, userInfo: [NSLocalizedDescriptionKey: "引擎未初始化"])
        }
        let callId = UUID().uuidString
        let paramsData = try JSONSerialization.data(withJSONObject: params)
        let paramsJson = String(data: paramsData, encoding: .utf8) ?? "{}"

        return try await withCheckedThrowingContinuation { continuation in
            pendingCalls[callId] = continuation
            webView.callAsyncJavaScript(
                "if (!window.__EVO_ENGINE__) { throw new Error('引擎尚未就绪'); } window.__EVO_ENGINE__.call(id, method, paramsJson);",
                arguments: [
                    "id": callId,
                    "method": method,
                    "paramsJson": paramsJson,
                ],
                in: nil,
                in: .page
            ) { [weak self] result in
                if case .failure(let err) = result {
                    let nsErr = err as NSError
                    let jsMsg = (nsErr.userInfo["WKJavaScriptExceptionMessage"] as? String) ?? err.localizedDescription
                    let wrapped = NSError(domain: "PocketEvo", code: nsErr.code, userInfo: [NSLocalizedDescriptionKey: jsMsg])
                    Task { @MainActor in
                        if let c = self?.pendingCalls.removeValue(forKey: callId) {
                            c.resume(throwing: wrapped)
                        }
                    }
                }
            }
        }
    }

    private func call<T: Decodable>(_ method: String, params: [String: Any] = [:], as type: T.Type) async throws -> T {
        let data = try await callRaw(method, params: params)
        return try decoder.decode(T.self, from: data)
    }

    func showToast(_ msg: String) {
        toastMessage = msg
        Task {
            try? await Task.sleep(nanoseconds: 2_600_000_000)
            if toastMessage == msg { toastMessage = nil }
        }
    }

    func bootstrap() async {
        struct BootstrapPayload: Decodable {
            var sites: [EvoSite]
            var presets: [EvoPreset]
            var servers: [EvoDownloaderServer]
            var logs: [EvoLogEntry]
            var catalogTotal: Int
        }
        do {
            let res = try await call("bootstrap", as: BootstrapPayload.self)
            sites = res.sites
            presets = res.presets
            servers = res.servers
            logs = res.logs
            catalogTotal = res.catalogTotal
        } catch {
            errorMessage = error.localizedDescription
        }
    }

    private var searchCacheDir: URL {
        let base = FileManager.default.urls(for: .cachesDirectory, in: .userDomainMask).first
            ?? FileManager.default.temporaryDirectory
        let dir = base.appendingPathComponent("ReelEvoSearchCache", isDirectory: true)
        if !FileManager.default.fileExists(atPath: dir.path) {
            try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        }
        return dir
    }

    private func searchCacheURL(keyword: String, siteIds: [String]?) -> URL {
        let normQ = keyword.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        let scope = siteIds.map { $0.sorted().joined(separator: ",") } ?? "__ALL__"
        let rawKey = "\(normQ)||\(scope)"
        let digest = SHA256.hash(data: Data(rawKey.utf8))
            .map { String(format: "%02x", $0) }
            .joined()
        return searchCacheDir.appendingPathComponent("\(digest).json")
    }

    private func persistLastSearchMeta(keyword: String, siteIds: [String]?) {
        lastSearchKeyword = keyword
        lastSearchSiteIds = siteIds
        UserDefaults.standard.set(keyword, forKey: lastSearchKeywordKey)
        if let siteIds {
            UserDefaults.standard.set(siteIds, forKey: lastSearchSiteIdsKey)
        } else {
            UserDefaults.standard.removeObject(forKey: lastSearchSiteIdsKey)
        }
    }

    private func restoreLastSearchFromCache() {
        guard let q = UserDefaults.standard.string(forKey: lastSearchKeywordKey)?
            .trimmingCharacters(in: .whitespacesAndNewlines),
              !q.isEmpty else { return }
        let savedSiteIds = UserDefaults.standard.stringArray(forKey: lastSearchSiteIdsKey)
        let cacheURL = searchCacheURL(keyword: q, siteIds: savedSiteIds)
        struct SearchPayload: Decodable {
            var groups: [EvoMediaGroup]
            var errors: [EvoSearchError]
        }
        guard let attrs = try? FileManager.default.attributesOfItem(atPath: cacheURL.path),
              let mtime = attrs[.modificationDate] as? Date,
              let cachedData = try? Data(contentsOf: cacheURL),
              let cached = try? decoder.decode(SearchPayload.self, from: cachedData),
              !cached.groups.isEmpty else { return }
        lastSearchKeyword = q
        lastSearchSiteIds = savedSiteIds
        mediaGroups = cached.groups
        searchErrors = cached.errors
        searchResultSavedAt = mtime
        isShowingCachedSearch = true
    }

    func search(keyword: String, siteIds: [String]?, forceRefresh: Bool = false) async {
        let q = keyword.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !q.isEmpty else { return }

        struct SearchPayload: Decodable {
            var groups: [EvoMediaGroup]
            var errors: [EvoSearchError]
        }

        let cacheURL = searchCacheURL(keyword: q, siteIds: siteIds)
        persistLastSearchMeta(keyword: q, siteIds: siteIds)

        if !forceRefresh,
           let attrs = try? FileManager.default.attributesOfItem(atPath: cacheURL.path),
           let mtime = attrs[.modificationDate] as? Date,
           Date().timeIntervalSince(mtime) < Self.searchCacheTTL,
           let cachedData = try? Data(contentsOf: cacheURL),
           let cached = try? decoder.decode(SearchPayload.self, from: cachedData) {
            mediaGroups = cached.groups
            searchErrors = cached.errors
            searchResultSavedAt = mtime
            isShowingCachedSearch = true
            isSearching = false
            return
        }

        isSearching = true
        searchProgress = (0, siteIds?.count ?? sites.filter(\.enabled).count)
        searchErrors = []
        do {
            var params: [String: Any] = ["keyword": q]
            if let siteIds { params["siteIds"] = siteIds }
            let rawData = try await callRaw("search", params: params)
            let res = try decoder.decode(SearchPayload.self, from: rawData)
            mediaGroups = res.groups
            searchErrors = res.errors
            searchResultSavedAt = Date()
            isShowingCachedSearch = false
            if !res.groups.isEmpty || res.errors.isEmpty {
                try? rawData.write(to: cacheURL, options: .atomic)
            }
        } catch {
            errorMessage = error.localizedDescription
        }
        isSearching = false
    }

    func refreshLastSearch() async {
        let q = lastSearchKeyword.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !q.isEmpty else { return }
        await search(keyword: q, siteIds: lastSearchSiteIds, forceRefresh: true)
    }

    func readSite(_ siteId: String) async {
        struct ReadRes: Decodable { var site: EvoSite; var ok: Bool; var error: String? }
        do {
            let res = try await call("readSite", params: ["siteId": siteId], as: ReadRes.self)
            if let idx = sites.firstIndex(where: { $0.id == siteId }) {
                sites[idx] = res.site
            }
            showToast(res.ok ? "\(res.site.name) 读取成功" : "\(res.site.name): \(res.error ?? "失败")")
        } catch {
            errorMessage = error.localizedDescription
        }
    }

    func readAllSites(onlyStale: Bool) async {
        guard !isReadingSites else { return }
        isReadingSites = true
        readProgress = (0, sites.filter(\.enabled).count)
        struct ReadAllRes: Decodable { var sites: [EvoSite]; var okCount: Int; var total: Int }
        do {
            let res = try await call("readAllSites", params: ["onlyStale": onlyStale], as: ReadAllRes.self)
            sites = res.sites
            showToast("读取完成：成功 \(res.okCount)/\(res.total)")
        } catch {
            errorMessage = error.localizedDescription
        }
        isReadingSites = false
    }

    func toggleSite(_ siteId: String, enabled: Bool) async {
        do {
            sites = try await call("toggleSite", params: ["siteId": siteId, "enabled": enabled], as: [EvoSite].self)
        } catch {
            errorMessage = error.localizedDescription
        }
    }

    func deleteSite(_ siteId: String) async {
        do {
            sites = try await call("deleteSite", params: ["siteId": siteId], as: [EvoSite].self)
            showToast("已删除站点")
        } catch {
            errorMessage = error.localizedDescription
        }
    }

    func saveSite(_ dict: [String: Any]) async -> Bool {
        do {
            sites = try await call("saveSite", params: ["site": dict], as: [EvoSite].self)
            showToast("已保存站点")
            return true
        } catch {
            errorMessage = error.localizedDescription
            return false
        }
    }

    func savePresets(_ next: [EvoPreset]) async {
        presets = next
        if let data = try? JSONEncoder().encode(next),
           let arr = try? JSONSerialization.jsonObject(with: data) {
            _ = try? await callRaw("savePresets", params: ["presets": arr])
        }
    }

    func pushTorrent(hit: EvoHit, serverId: String, savePath: String) async -> Bool {
        guard let url = hit.downloadUrl ?? Optional(hit.link) else { return false }
        do {
            let _ = try await callRaw("pushTorrent", params: [
                "serverId": serverId,
                "savePath": savePath,
                "url": url,
                "siteId": hit.siteId,
                "title": hit.title,
            ])
            showToast("已推送到下载器")
            return true
        } catch {
            errorMessage = error.localizedDescription
            return false
        }
    }

    func saveServers(_ next: [EvoDownloaderServer]) async {
        servers = next
        if let data = try? JSONEncoder().encode(next),
           let arr = try? JSONSerialization.jsonObject(with: data) {
            _ = try? await callRaw("saveServers", params: ["servers": arr])
            showToast("已保存下载器配置")
        }
    }

    func testDownloader(_ server: EvoDownloaderServer) async {
        struct TestRes: Decodable {
            var ok: Bool?
            var message: String?
            var error: String?
        }
        guard let data = try? JSONEncoder().encode(server),
              let dict = try? JSONSerialization.jsonObject(with: data) else { return }
        do {
            let res = try await call("testDownloader", params: ["server": dict], as: TestRes.self)
            let msg = res.message ?? res.error ?? (res.ok == true ? "已连接" : "无响应")
            showToast(res.ok == true ? "连接成功：\(msg)" : "连接失败：\(msg)")
        } catch {
            errorMessage = error.localizedDescription
        }
    }

    func listCatalog(query: String) async -> [EvoCatalogRecord] {
        (try? await call("listCatalog", params: ["query": query], as: [EvoCatalogRecord].self)) ?? []
    }

    func addCustomCatalog(name: String, host: String, schema: String, tags: String) async -> Bool {
        do {
            _ = try await callRaw("addCustomCatalog", params: ["name": name, "host": host, "schema": schema, "tags": tags])
            showToast("已加入站点清单")
            return true
        } catch {
            errorMessage = error.localizedDescription
            return false
        }
    }

    func probeAndImport(ids: [String]) async {
        struct ProbeRes: Decodable { var sites: [EvoSite]; var imported: Int }
        do {
            let res = try await call("probeAndImport", params: ["ids": ids], as: ProbeRes.self)
            sites = res.sites
            showToast("探测完成，新导入 \(res.imported) 个站点")
        } catch {
            errorMessage = error.localizedDescription
        }
    }

    func clearLogs() async {
        logs = (try? await call("clearLogs", as: [EvoLogEntry].self)) ?? []
        showToast("日志已清空")
    }

    func getApiKeys() async -> EvoApiKeys {
        (try? await call("getApiKeys", as: EvoApiKeys.self)) ?? EvoApiKeys(tmdbKey: "", omdbKey: "")
    }

    func saveApiKeys(tmdbKey: String, omdbKey: String) async {
        do {
            _ = try await callRaw("saveApiKeys", params: ["tmdbKey": tmdbKey, "omdbKey": omdbKey])
            showToast("API 密钥已保存")
        } catch {
            errorMessage = error.localizedDescription
        }
    }

    static let detailCacheTTL: TimeInterval = 3 * 24 * 60 * 60      // 3 天
    static let reviewCacheTTL: TimeInterval = 14 * 24 * 60 * 60     // 14 天

    enum CacheScope {
        case search
        case detail
        case splash
        case all
    }

    struct CacheStats {
        var searchBytes: Int64 = 0
        var detailBytes: Int64 = 0
        var splashBytes: Int64 = 0
        var totalBytes: Int64 { searchBytes + detailBytes + splashBytes }
    }

    private var detailCacheDir: URL {
        let base = FileManager.default.urls(for: .cachesDirectory, in: .userDomainMask).first
            ?? FileManager.default.temporaryDirectory
        let dir = base.appendingPathComponent("ReelEvoDetailCache", isDirectory: true)
        if !FileManager.default.fileExists(atPath: dir.path) {
            try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        }
        return dir
    }

    private var splashCacheDir: URL {
        let base = FileManager.default.urls(for: .cachesDirectory, in: .userDomainMask).first
            ?? FileManager.default.temporaryDirectory
        return base.appendingPathComponent("ReelEvoSplash", isDirectory: true)
    }

    private func cacheHash(_ raw: String) -> String {
        SHA256.hash(data: Data(raw.utf8)).map { String(format: "%02x", $0) }.joined()
    }

    private func detailCacheURL(for group: EvoMediaGroup) -> URL {
        let rawKey: String
        if let iid = group.imdbId?.trimmingCharacters(in: .whitespacesAndNewlines), !iid.isEmpty {
            rawKey = "imdb:\(iid.lowercased())"
        } else if let did = group.doubanId?.trimmingCharacters(in: .whitespacesAndNewlines), !did.isEmpty {
            rawKey = "douban:\(did)"
        } else {
            let t = group.title.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
            let y = group.year ?? ""
            let mt = group.mediaType ?? ""
            rawKey = "title:\(t)|\(y)|\(mt)"
        }
        return detailCacheDir.appendingPathComponent("detail_\(cacheHash(rawKey)).json")
    }

    private func reviewCacheURL(id: String) -> URL {
        return detailCacheDir.appendingPathComponent("review_\(cacheHash(id)).json")
    }

    private func trimDetailCacheIfNeeded(prefix: String, maxFiles: Int) {
        let fm = FileManager.default
        guard let urls = try? fm.contentsOfDirectory(
            at: detailCacheDir,
            includingPropertiesForKeys: [.contentModificationDateKey],
            options: [.skipsHiddenFiles]
        ) else { return }
        let matched = urls.filter { $0.lastPathComponent.hasPrefix(prefix) }
        guard matched.count > maxFiles else { return }
        let sorted = matched.sorted { lhs, rhs in
            let ld = (try? lhs.resourceValues(forKeys: [.contentModificationDateKey]).contentModificationDate) ?? .distantPast
            let rd = (try? rhs.resourceValues(forKeys: [.contentModificationDateKey]).contentModificationDate) ?? .distantPast
            return ld < rd
        }
        for file in sorted.prefix(matched.count - maxFiles) {
            try? fm.removeItem(at: file)
        }
    }

    /// 读取本地缓存的影片详情（不发网络请求，用于秒开）
    func loadCachedMediaDetail(group: EvoMediaGroup) -> (detail: EvoMediaDetail, isStale: Bool)? {
        let url = detailCacheURL(for: group)
        guard let attrs = try? FileManager.default.attributesOfItem(atPath: url.path),
              let mtime = attrs[.modificationDate] as? Date,
              let data = try? Data(contentsOf: url),
              let detail = try? decoder.decode(EvoMediaDetail.self, from: data) else {
            return nil
        }
        let isStale = Date().timeIntervalSince(mtime) >= Self.detailCacheTTL
        return (detail, isStale)
    }

    /// 拉取影片详情：支持 Stale-While-Revalidate（先读缓存，过期后台静默刷新；下拉可强制刷新）
    func fetchMediaDetail(
        group: EvoMediaGroup,
        forceRefresh: Bool = false,
        onFresh: ((EvoMediaDetail) -> Void)? = nil
    ) async -> EvoMediaDetail? {
        let cacheURL = detailCacheURL(for: group)

        if !forceRefresh, let cached = loadCachedMediaDetail(group: group) {
            if cached.isStale {
                Task { [weak self] in
                    guard let self else { return }
                    if let fresh = await self.fetchMediaDetailFromNetwork(group: group, cacheURL: cacheURL) {
                        onFresh?(fresh)
                    }
                }
            }
            return cached.detail
        }

        if let fresh = await fetchMediaDetailFromNetwork(group: group, cacheURL: cacheURL) {
            return fresh
        }
        // 网络失败时兜底返回旧缓存，避免白屏
        return loadCachedMediaDetail(group: group)?.detail
    }

    private func fetchMediaDetailFromNetwork(group: EvoMediaGroup, cacheURL: URL) async -> EvoMediaDetail? {
        var params: [String: Any] = ["title": group.title]
        if let y = group.year { params["year"] = y }
        if let mt = group.mediaType { params["mediaType"] = mt }
        if let did = group.doubanId { params["doubanId"] = did }
        if let iid = group.imdbId { params["imdbId"] = iid }
        do {
            let rawData = try await callRaw("fetchMediaDetail", params: params)
            let detail = try decoder.decode(EvoMediaDetail.self, from: rawData)
            try? rawData.write(to: cacheURL, options: .atomic)
            trimDetailCacheIfNeeded(prefix: "detail_", maxFiles: 150)
            return detail
        } catch {
            print("[ReelEvo] fetchMediaDetail failed: \(error.localizedDescription)")
            return nil
        }
    }

    func fetchDoubanReviewFull(id: String, forceRefresh: Bool = false) async -> EvoDoubanReviewFull? {
        let cacheURL = reviewCacheURL(id: id)
        if !forceRefresh,
           let attrs = try? FileManager.default.attributesOfItem(atPath: cacheURL.path),
           let mtime = attrs[.modificationDate] as? Date,
           Date().timeIntervalSince(mtime) < Self.reviewCacheTTL,
           let cachedData = try? Data(contentsOf: cacheURL),
           let cached = try? decoder.decode(EvoDoubanReviewFull.self, from: cachedData) {
            return cached
        }
        do {
            let rawData = try await callRaw("fetchDoubanReviewFull", params: ["id": id])
            let full = try decoder.decode(EvoDoubanReviewFull.self, from: rawData)
            try? rawData.write(to: cacheURL, options: .atomic)
            trimDetailCacheIfNeeded(prefix: "review_", maxFiles: 200)
            return full
        } catch {
            // 失败兜底旧缓存
            if let cachedData = try? Data(contentsOf: cacheURL),
               let cached = try? decoder.decode(EvoDoubanReviewFull.self, from: cachedData) {
                return cached
            }
            return nil
        }
    }

    private func directorySize(at url: URL) -> Int64 {
        let fm = FileManager.default
        guard let items = try? fm.contentsOfDirectory(
            at: url,
            includingPropertiesForKeys: [.fileSizeKey, .isRegularFileKey],
            options: [.skipsHiddenFiles]
        ) else { return 0 }
        var total: Int64 = 0
        for item in items {
            if let vals = try? item.resourceValues(forKeys: [.fileSizeKey, .isRegularFileKey]),
               vals.isRegularFile == true,
               let size = vals.fileSize {
                total += Int64(size)
            }
        }
        return total
    }

    func cacheStats() -> CacheStats {
        CacheStats(
            searchBytes: directorySize(at: searchCacheDir),
            detailBytes: directorySize(at: detailCacheDir),
            splashBytes: directorySize(at: splashCacheDir)
        )
    }

    func clearCache(_ scope: CacheScope) {
        let fm = FileManager.default
        if scope == .search || scope == .all {
            try? fm.removeItem(at: searchCacheDir)
            UserDefaults.standard.removeObject(forKey: lastSearchKeywordKey)
            UserDefaults.standard.removeObject(forKey: lastSearchSiteIdsKey)
            lastSearchKeyword = ""
            lastSearchSiteIds = nil
            searchResultSavedAt = nil
            isShowingCachedSearch = false
            mediaGroups = []
            searchErrors = []
        }
        if scope == .detail || scope == .all {
            try? fm.removeItem(at: detailCacheDir)
        }
        if scope == .splash || scope == .all {
            try? fm.removeItem(at: splashCacheDir)
            SplashPosterStore.shared.clearCache()
        }
    }

    func fetchSplashPosters() async -> [String] {
        (try? await call("fetchSplashPosters", as: [String].self)) ?? []
    }

    func exportBackup() async -> String? {
        let data = try? await callRaw("exportBackup")
        return data.flatMap { String(data: $0, encoding: .utf8) }
    }

    func importBackup(_ raw: String, password: String? = nil) async -> Bool {
        struct ImportRes: Decodable {
            var needsPassword: Bool?
            var sites: [EvoSite]?
            var servers: [EvoDownloaderServer]?
            var presets: [EvoPreset]?
            var added: Int?
        }
        do {
            var params: [String: Any] = ["raw": raw]
            if let password { params["password"] = password }
            let res = try await call("importBackup", params: params, as: ImportRes.self)
            if res.needsPassword == true {
                return false
            }
            if let s = res.sites { sites = s }
            if let d = res.servers { servers = d }
            if let p = res.presets { presets = p }
            showToast("恢复成功，新增 \(res.added ?? 0) 个站点")
            return true
        } catch {
            errorMessage = error.localizedDescription
            return true
        }
    }
}
