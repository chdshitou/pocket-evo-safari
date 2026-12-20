//
//  SettingsView.swift
//  ReelEvo
//

import SwiftUI
import UniformTypeIdentifiers

struct SettingsTabView: View {
    @ObservedObject var engine: EvoEngineService
    @Binding var appearanceRaw: String
    @AppStorage("reelEvo.splashMode") private var splashModeRaw = SplashMode.always.rawValue
    @AppStorage("reelEvo.splashHaptics") private var splashHaptics = true
    @State private var showExporter = false
    @State private var showImporter = false
    @State private var backupDoc: BackupTextDocument?
    @State private var pendingEncryptedRaw: String?
    @State private var backupPassword = ""
    @State private var tmdbKey = ""
    @State private var omdbKey = ""
    @State private var savingKeys = false
    @State private var cacheStats = EvoEngineService.CacheStats()

    var body: some View {
        NavigationStack {
            ZStack {
                ReelEvoBackdrop()
                ScrollView {
                    VStack(spacing: 14) {
                        appearanceCard
                        splashCard
                        apiKeysCard
                        toolsCard
                        cacheCard
                        backupCard
                        aboutCard
                    }
                    .padding(.horizontal, 16)
                    .padding(.top, 4)
                    .padding(.bottom, 96)
                }
            }
            .navigationTitle("设置")
            .task {
                cacheStats = engine.cacheStats()
                let keys = await engine.getApiKeys()
                tmdbKey = keys.tmdbKey
                omdbKey = keys.omdbKey
            }
            .onAppear {
                cacheStats = engine.cacheStats()
            }
            .fileExporter(
                isPresented: $showExporter,
                document: backupDoc,
                contentType: .json,
                defaultFilename: "reelevo-backup.json"
            ) { _ in }
            .sheet(isPresented: $showImporter) {
                BackupDocumentPicker { url in
                    showImporter = false
                    if let raw = try? String(contentsOf: url, encoding: .utf8) {
                        Task {
                            let done = await engine.importBackup(raw)
                            if !done {
                                pendingEncryptedRaw = raw
                                backupPassword = ""
                            }
                        }
                    } else {
                        engine.errorMessage = "无法读取所选文件"
                    }
                } onCancel: {
                    showImporter = false
                }
            }
            .alert("输入备份密码", isPresented: Binding(
                get: { pendingEncryptedRaw != nil },
                set: { if !$0 { pendingEncryptedRaw = nil } }
            )) {
                SecureField("备份密码", text: $backupPassword)
                Button("取消", role: .cancel) { pendingEncryptedRaw = nil }
                Button("恢复") {
                    if let raw = pendingEncryptedRaw {
                        let pwd = backupPassword
                        pendingEncryptedRaw = nil
                        Task { _ = await engine.importBackup(raw, password: pwd) }
                    }
                }
            }
        }
    }

    private var appearanceCard: some View {
        VStack(alignment: .leading, spacing: 12) {
            Label("外观主题", systemImage: "paintpalette.fill")
                .font(.subheadline.weight(.semibold))
                .foregroundStyle(ReelEvoTheme.accent)

            HStack(spacing: 10) {
                RoundedRectangle(cornerRadius: 10, style: .continuous)
                    .fill(ReelEvoTheme.accent.opacity(0.20))
                    .frame(width: 44, height: 44)
                    .overlay(Image(systemName: "film.fill").foregroundStyle(ReelEvoTheme.accent))
                VStack(alignment: .leading, spacing: 2) {
                    Text("ReelEvo · 影院毛玻璃")
                        .font(.subheadline.bold())
                    Text("实时切换系统浅色 / 深色质感")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }
                Spacer()
            }
            .padding(10)
            .background(Color.secondary.opacity(0.08), in: RoundedRectangle(cornerRadius: 12, style: .continuous))

            Picker("主题模式", selection: $appearanceRaw) {
                ForEach(EvoAppearance.allCases) { mode in
                    Text(mode.label).tag(mode.rawValue)
                }
            }
            .pickerStyle(.segmented)
        }
        .glassCard(cornerRadius: 18, padding: 14)
    }

    private var splashCard: some View {
        VStack(alignment: .leading, spacing: 10) {
            Label("开屏动画", systemImage: "film.stack.fill")
                .font(.subheadline.weight(.semibold))
                .foregroundStyle(ReelEvoTheme.accent)

            Picker("显示频率", selection: $splashModeRaw) {
                ForEach(SplashMode.allCases) { mode in
                    Text(mode.label).tag(mode.rawValue)
                }
            }
            .pickerStyle(.segmented)

            Toggle(isOn: $splashHaptics) {
                Text("开屏震动反馈")
                    .font(.subheadline)
            }
            .tint(ReelEvoTheme.accent)

            Button {
                ReelEvoHaptics.light()
                withAnimation(.easeInOut(duration: 0.35)) {
                    engine.showSplash = true
                }
            } label: {
                Label("重播开屏动画", systemImage: "play.circle.fill")
                    .font(.subheadline.weight(.semibold))
                    .frame(maxWidth: .infinity)
                    .frame(height: 40)
                    .foregroundStyle(ReelEvoTheme.accent)
                    .glassChrome(tint: ReelEvoTheme.accent)
            }
            .buttonStyle(.plain)
        }
        .glassCard(cornerRadius: 18, padding: 14)
    }

    private var apiKeysCard: some View {
        VStack(alignment: .leading, spacing: 10) {
            Label("媒体元数据 API", systemImage: "key.fill")
                .font(.subheadline.weight(.semibold))
                .foregroundStyle(ReelEvoTheme.amber)

            Text("用于补全海报、背景图、演职员及 IMDb/TMDB 评分；豆瓣信息与短评无需配置。")
                .font(.caption)
                .foregroundStyle(.secondary)

            VStack(spacing: 8) {
                SecretApiKeyField(placeholder: "TMDB API Key（可选）", text: $tmdbKey)
                SecretApiKeyField(placeholder: "OMDb API Key（可选）", text: $omdbKey)
            }

            Button {
                savingKeys = true
                Task {
                    await engine.saveApiKeys(tmdbKey: tmdbKey, omdbKey: omdbKey)
                    savingKeys = false
                }
            } label: {
                HStack(spacing: 6) {
                    if savingKeys { ProgressView().controlSize(.small) }
                    Text("保存 API 密钥")
                        .font(.subheadline.weight(.semibold))
                }
                .frame(maxWidth: .infinity)
                .frame(height: 40)
                .background(ReelEvoTheme.amber.opacity(0.18), in: RoundedRectangle(cornerRadius: 12, style: .continuous))
                .foregroundStyle(ReelEvoTheme.amber)
            }
            .buttonStyle(.plain)
            .disabled(savingKeys)
        }
        .glassCard(cornerRadius: 18, padding: 14)
    }

    private var toolsCard: some View {
        VStack(alignment: .leading, spacing: 10) {
            Label("工具与诊断", systemImage: "stethoscope")
                .font(.subheadline.weight(.semibold))
                .foregroundStyle(ReelEvoTheme.info)

            NavigationLink {
                LogsView(engine: engine)
            } label: {
                HStack {
                    Image(systemName: "doc.text.magnifyingglass")
                        .foregroundStyle(ReelEvoTheme.info)
                    Text("运行日志")
                        .font(.subheadline.weight(.medium))
                        .foregroundStyle(.primary)
                    Spacer()
                    Text("\(engine.logs.count)")
                        .font(.caption.monospacedDigit())
                        .foregroundStyle(.secondary)
                    Image(systemName: "chevron.right")
                        .font(.caption2.weight(.semibold))
                        .foregroundStyle(.tertiary)
                }
                .padding(.vertical, 6)
            }
            .buttonStyle(.plain)
        }
        .glassCard(cornerRadius: 18, padding: 14)
    }

    private func formatBytes(_ bytes: Int64) -> String {
        if bytes <= 0 { return "0 KB" }
        let formatter = ByteCountFormatter()
        formatter.allowedUnits = [.useKB, .useMB, .useGB]
        formatter.countStyle = .file
        return formatter.string(fromByteCount: bytes)
    }

    private func clearCacheScope(_ scope: EvoEngineService.CacheScope, label: String) {
        ReelEvoHaptics.warning()
        engine.clearCache(scope)
        cacheStats = engine.cacheStats()
        engine.showToast("已清理\(label)")
    }

    private var cacheCard: some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack {
                Label("缓存管理", systemImage: "internaldrive.fill")
                    .font(.subheadline.weight(.semibold))
                    .foregroundStyle(ReelEvoTheme.amber)
                Spacer()
                Text("共 \(formatBytes(cacheStats.totalBytes))")
                    .font(.caption.monospacedDigit().weight(.medium))
                    .foregroundStyle(.secondary)
            }

            VStack(spacing: 0) {
                cacheRow(title: "搜索结果缓存", subtitle: "24 小时有效", bytes: cacheStats.searchBytes) {
                    clearCacheScope(.search, label: "搜索结果缓存")
                }
                Divider().opacity(0.4)
                cacheRow(title: "影片详情与长评", subtitle: "详情 3 天 / 长评 14 天", bytes: cacheStats.detailBytes) {
                    clearCacheScope(.detail, label: "影片详情与长评缓存")
                }
                Divider().opacity(0.4)
                cacheRow(title: "开屏海报缓存", subtitle: "最多 220 张", bytes: cacheStats.splashBytes) {
                    clearCacheScope(.splash, label: "开屏海报缓存")
                }
            }

            Button {
                clearCacheScope(.all, label: "全部缓存")
            } label: {
                Label("清理全部缓存", systemImage: "trash")
                    .font(.subheadline.weight(.semibold))
                    .frame(maxWidth: .infinity)
                    .frame(height: 42)
                    .background(Color.red.opacity(0.14), in: RoundedRectangle(cornerRadius: 12, style: .continuous))
                    .foregroundStyle(.red)
            }
            .buttonStyle(.plain)
            .disabled(cacheStats.totalBytes == 0)
            .opacity(cacheStats.totalBytes == 0 ? 0.5 : 1)
        }
        .glassCard(cornerRadius: 18, padding: 14)
    }

    private func cacheRow(title: String, subtitle: String, bytes: Int64, onClear: @escaping () -> Void) -> some View {
        HStack(spacing: 10) {
            VStack(alignment: .leading, spacing: 2) {
                Text(title)
                    .font(.subheadline.weight(.medium))
                    .foregroundStyle(.primary)
                Text(subtitle)
                    .font(.caption2)
                    .foregroundStyle(.secondary)
            }
            Spacer()
            Text(formatBytes(bytes))
                .font(.caption.monospacedDigit())
                .foregroundStyle(.secondary)
            Button("清理", action: onClear)
                .font(.caption.weight(.semibold))
                .padding(.horizontal, 10)
                .padding(.vertical, 5)
                .background(Color.secondary.opacity(0.14), in: Capsule())
                .foregroundStyle(bytes > 0 ? Color.primary : Color.secondary)
                .buttonStyle(.plain)
                .disabled(bytes == 0)
        }
        .padding(.vertical, 8)
    }

    private var backupCard: some View {
        VStack(alignment: .leading, spacing: 10) {
            Label("备份与恢复", systemImage: "arrow.left.arrow.right.circle.fill")
                .font(.subheadline.weight(.semibold))
                .foregroundStyle(ReelEvoTheme.upload)

            HStack(spacing: 10) {
                Button {
                    Task {
                        if let raw = await engine.exportBackup() {
                            backupDoc = BackupTextDocument(text: raw)
                            showExporter = true
                        }
                    }
                } label: {
                    Label("导出备份", systemImage: "square.and.arrow.up")
                        .font(.subheadline.weight(.semibold))
                        .frame(maxWidth: .infinity)
                        .frame(height: 44)
                        .background(ReelEvoTheme.accent.opacity(0.16), in: RoundedRectangle(cornerRadius: 12, style: .continuous))
                        .foregroundStyle(ReelEvoTheme.accent)
                }
                .buttonStyle(.plain)

                Button {
                    showImporter = true
                } label: {
                    Label("恢复备份", systemImage: "square.and.arrow.down")
                        .font(.subheadline.weight(.semibold))
                        .frame(maxWidth: .infinity)
                        .frame(height: 44)
                        .background(Color.secondary.opacity(0.14), in: RoundedRectangle(cornerRadius: 12, style: .continuous))
                        .foregroundStyle(.primary)
                }
                .buttonStyle(.plain)
            }
        }
        .glassCard(cornerRadius: 18, padding: 14)
    }

    private var aboutCard: some View {
        HStack {
            Label("版本", systemImage: "info.circle")
                .font(.subheadline.weight(.medium))
            Spacer()
            Text(Bundle.main.infoDictionary?["CFBundleShortVersionString"] as? String ?? "1.0.43")
                .font(.subheadline.monospacedDigit())
                .foregroundStyle(.secondary)
        }
        .glassCard(cornerRadius: 18, padding: 14)
    }
}

struct BackupTextDocument: FileDocument {
    static var readableContentTypes: [UTType] { [.json, .plainText] }
    var text: String
    init(text: String) { self.text = text }
    init(configuration: ReadConfiguration) throws {
        text = configuration.file.regularFileContents.flatMap { String(data: $0, encoding: .utf8) } ?? ""
    }
    func fileWrapper(configuration: WriteConfiguration) throws -> FileWrapper {
        FileWrapper(regularFileWithContents: Data(text.utf8))
    }
}

struct LogsView: View {
    @ObservedObject var engine: EvoEngineService
    @State private var filter = "all"
    @State private var searchText = ""
    @State private var expandedIds: Set<String> = []

    private var visibleLogs: [EvoLogEntry] {
        engine.logs.filter { entry in
            switch filter {
            case "error": if entry.level != "error" && entry.level != "warn" { return false }
            case "info": if entry.level != "info" { return false }
            case "debug": if entry.level != "debug" { return false }
            default: break
            }
            let q = searchText.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
            if !q.isEmpty {
                return entry.message.lowercased().contains(q)
                    || (entry.detail?.lowercased().contains(q) ?? false)
            }
            return true
        }
    }

    private var exportText: String {
        visibleLogs.map { entry in
            let head = "[\(entry.formattedTime)] [\(entry.level.uppercased())] [\(entry.scope)] \(entry.message)"
            if let detail = entry.detail, !detail.isEmpty { return "\(head)\n  \(detail)" }
            return head
        }.joined(separator: "\n")
    }

    var body: some View {
        ZStack {
            ReelEvoBackdrop()
            VStack(spacing: 10) {
                Picker("筛选", selection: $filter) {
                    Text("全部").tag("all")
                    Text("仅异常").tag("error")
                    Text("Info").tag("info")
                    Text("Debug").tag("debug")
                }
                .pickerStyle(.segmented)
                .padding(.horizontal, 16)

                ScrollView {
                    LazyVStack(spacing: 8) {
                        ForEach(visibleLogs) { entry in
                            logCard(entry)
                        }
                    }
                    .padding(.horizontal, 16)
                    .padding(.bottom, 20)
                }
            }
            .padding(.top, 6)
        }
        .navigationTitle("运行日志")
        .searchable(text: $searchText, prompt: "筛选关键词")
        .toolbar {
            ToolbarItemGroup(placement: .topBarTrailing) {
                if !visibleLogs.isEmpty {
                    ShareLink(item: exportText) {
                        Image(systemName: "square.and.arrow.up")
                    }
                }
                Button("清空", role: .destructive) {
                    Task { await engine.clearLogs() }
                }
            }
        }
    }

    private func logCard(_ entry: EvoLogEntry) -> some View {
        let color: Color = entry.level == "error" ? .red : entry.level == "warn" ? ReelEvoTheme.amber : entry.level == "debug" ? .gray : ReelEvoTheme.info
        let isExpanded = expandedIds.contains(entry.id)
        return VStack(alignment: .leading, spacing: 6) {
            HStack {
                ReelEvoPill(text: entry.level.uppercased(), color: color, filled: true)
                Text(entry.scope)
                    .font(.caption2)
                    .foregroundStyle(.secondary)
                Spacer()
                Text(entry.formattedTime)
                    .font(.caption2.monospacedDigit())
                    .foregroundStyle(.secondary)
            }
            Text(entry.message)
                .font(.footnote.weight(.medium))
                .foregroundStyle(.primary)
            if let detail = entry.detail, !detail.isEmpty {
                Text(detail)
                    .font(.caption2.monospaced())
                    .foregroundStyle(.secondary)
                    .lineLimit(isExpanded ? nil : 2)
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .glassCard(cornerRadius: 14, padding: 12)
        .onTapGesture {
            if entry.detail != nil {
                withAnimation(.spring()) {
                    if isExpanded { expandedIds.remove(entry.id) }
                    else { expandedIds.insert(entry.id) }
                }
            }
        }
    }
}

struct BackupDocumentPicker: UIViewControllerRepresentable {
    let onPick: (URL) -> Void
    let onCancel: () -> Void

    func makeCoordinator() -> Coordinator { Coordinator(onPick: onPick, onCancel: onCancel) }

    func makeUIViewController(context: Context) -> UIDocumentPickerViewController {
        let picker = UIDocumentPickerViewController(
            forOpeningContentTypes: [.item, .data, .content, .json, .plainText],
            asCopy: true
        )
        picker.delegate = context.coordinator
        picker.allowsMultipleSelection = false
        return picker
    }

    func updateUIViewController(_ uiViewController: UIDocumentPickerViewController, context: Context) {}

    final class Coordinator: NSObject, UIDocumentPickerDelegate {
        let onPick: (URL) -> Void
        let onCancel: () -> Void

        init(onPick: @escaping (URL) -> Void, onCancel: @escaping () -> Void) {
            self.onPick = onPick
            self.onCancel = onCancel
        }

        func documentPicker(_ controller: UIDocumentPickerViewController, didPickDocumentsAt urls: [URL]) {
            if let first = urls.first { onPick(first) }
            else { onCancel() }
        }

        func documentPickerWasCancelled(_ controller: UIDocumentPickerViewController) {
            onCancel()
        }
    }
}

/// 隐藏输入 API Key，并支持右侧眼睛按钮切换明文/密文
struct SecretApiKeyField: View {
    let placeholder: String
    @Binding var text: String
    @State private var isRevealed = false

    var body: some View {
        HStack(spacing: 8) {
            Group {
                if isRevealed {
                    TextField(placeholder, text: $text)
                } else {
                    SecureField(placeholder, text: $text)
                }
            }
            .textInputAutocapitalization(.never)
            .autocorrectionDisabled()
            .font(.footnote.monospaced())

            Button {
                isRevealed.toggle()
            } label: {
                Image(systemName: isRevealed ? "eye.slash" : "eye")
                    .font(.subheadline)
                    .foregroundStyle(.secondary)
                    .frame(width: 28, height: 28)
            }
            .buttonStyle(.plain)
        }
        .padding(.horizontal, 10)
        .padding(.vertical, 7)
        .background(Color.secondary.opacity(0.10), in: RoundedRectangle(cornerRadius: 10, style: .continuous))
    }
}
