//
//  SitesView.swift
//  ReelEvo
//

import SwiftUI

struct SitesTabView: View {
    @ObservedObject var engine: EvoEngineService
    @State private var query = ""
    @State private var showAddSheet = false

    private var filteredSites: [EvoSite] {
        let q = query.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        guard !q.isEmpty else { return engine.sites }
        return engine.sites.filter {
            $0.name.lowercased().contains(q) || $0.address.lowercased().contains(q)
        }
    }

    private var totalUploaded: Double {
        engine.sites.reduce(0) { $0 + ReelEvoSizeParser.bytes(from: $1.stats?.uploaded) }
    }

    private var totalDownloaded: Double {
        engine.sites.reduce(0) { $0 + ReelEvoSizeParser.bytes(from: $1.stats?.downloaded) }
    }

    private var totalSeeding: Int {
        engine.sites.reduce(0) { $0 + ($1.stats?.seedingCount ?? 0) }
    }

    private var healthyCount: Int {
        engine.sites.filter { $0.enabled && $0.lastRead?.ok == true }.count
    }

    var body: some View {
        NavigationStack {
            ZStack {
                ReelEvoBackdrop()
                ScrollView {
                    VStack(spacing: 12) {
                        dashboardCard
                        if engine.isReadingSites {
                            HStack(spacing: 10) {
                                ProgressView().controlSize(.small)
                                Text("正在后台读取 \(engine.readProgress.done)/\(max(1, engine.readProgress.total)) 个站点…")
                                    .font(.subheadline.monospacedDigit())
                                Spacer()
                            }
                            .glassCard(cornerRadius: 14, padding: 12)
                            .padding(.horizontal, 16)
                        }
                        LazyVStack(spacing: 10) {
                            ForEach(filteredSites) { site in
                                NavigationLink(value: site) {
                                    SiteGlassCard(site: site) {
                                        Task { await engine.readSite(site.id) }
                                    } onToggle: {
                                        Task { await engine.toggleSite(site.id, enabled: !site.enabled) }
                                    } onDelete: {
                                        Task { await engine.deleteSite(site.id) }
                                    }
                                }
                                .buttonStyle(.plain)
                            }
                        }
                        .padding(.horizontal, 16)
                    }
                    .padding(.top, 4)
                    .padding(.bottom, 96)
                }
                .refreshable {
                    await engine.readAllSites(onlyStale: false)
                }
            }
            .navigationTitle("站点管理")
            .navigationDestination(for: EvoSite.self) { site in
                SiteDetailView(engine: engine, siteId: site.id)
            }
            .searchable(text: $query, prompt: "搜索站点名称或域名")
            .toolbar {
                ToolbarItemGroup(placement: .topBarTrailing) {
                    Menu {
                        Button { Task { await engine.readAllSites(onlyStale: false) } } label: {
                            Label("一键读取全部", systemImage: "arrow.clockwise")
                        }
                        Button { Task { await engine.readAllSites(onlyStale: true) } } label: {
                            Label("仅补读待更新", systemImage: "clock.arrow.circlepath")
                        }
                    } label: {
                        Image(systemName: "arrow.clockwise")
                            .font(.subheadline.weight(.semibold))
                            .frame(width: 32, height: 32)
                            .foregroundStyle(.primary)
                            .glassChrome()
                    }
                    .disabled(engine.isReadingSites)

                    Button {
                        ReelEvoHaptics.light()
                        showAddSheet = true
                    } label: {
                        Image(systemName: "plus")
                            .font(.subheadline.weight(.bold))
                            .frame(width: 32, height: 32)
                            .foregroundStyle(.primary)
                            .glassChrome(tint: ReelEvoTheme.accent)
                    }
                }
            }
            .sheet(isPresented: $showAddSheet) {
                AddSiteSheet(engine: engine)
                    .presentationDragIndicator(.visible)
            }
        }
    }

    private var dashboardCard: some View {
        LazyVGrid(columns: [GridItem(.flexible(), spacing: 10), GridItem(.flexible(), spacing: 10)], spacing: 10) {
            kpiBox(title: "总上传", value: ReelEvoSizeParser.format(totalUploaded), icon: "arrow.up.circle.fill", color: ReelEvoTheme.upload)
            kpiBox(title: "总下载", value: ReelEvoSizeParser.format(totalDownloaded), icon: "arrow.down.circle.fill", color: ReelEvoTheme.download)
            kpiBox(title: "总做种", value: "\(totalSeeding)", icon: "leaf.circle.fill", color: ReelEvoTheme.info)
            kpiBox(title: "在线 / 启用", value: "\(healthyCount) / \(engine.sites.filter(\.enabled).count)", icon: "checkmark.shield.fill", color: ReelEvoTheme.amber)
        }
        .padding(.horizontal, 16)
    }

    private func kpiBox(title: String, value: String, icon: String, color: Color) -> some View {
        HStack(spacing: 10) {
            Image(systemName: icon)
                .font(.title2)
                .foregroundStyle(color)
            VStack(alignment: .leading, spacing: 2) {
                Text(value)
                    .font(.subheadline.bold().monospacedDigit())
                    .lineLimit(1)
                Text(title)
                    .font(.caption2)
                    .foregroundStyle(.secondary)
            }
            Spacer(minLength: 0)
        }
        .glassCard(cornerRadius: 16, padding: 12)
    }
}

struct SiteFaviconView: View {
    let address: String
    let name: String
    var fallbackColor: Color = ReelEvoTheme.accent
    var size: CGFloat = 38
    var cornerRadius: CGFloat = 10

    private var faviconURL: URL? {
        guard let url = URL(string: address),
              let scheme = url.scheme,
              let host = url.host else { return nil }
        let port = url.port.map { ":\($0)" } ?? ""
        return URL(string: "\(scheme)://\(host)\(port)/favicon.ico")
    }

    var body: some View {
        AsyncImage(url: faviconURL) { phase in
            switch phase {
            case .success(let image):
                image
                    .resizable()
                    .scaledToFit()
                    .padding(4)
                    .frame(width: size, height: size)
                    .background(Color.white.opacity(0.08))
                    .clipShape(RoundedRectangle(cornerRadius: cornerRadius, style: .continuous))
            default:
                ZStack {
                    RoundedRectangle(cornerRadius: cornerRadius, style: .continuous)
                        .fill(fallbackColor.opacity(0.18))
                        .frame(width: size, height: size)
                    Text(String(name.prefix(2)).uppercased())
                        .font(.system(size: max(10, size * 0.32), weight: .bold))
                        .foregroundStyle(fallbackColor)
                }
            }
        }
        .frame(width: size, height: size)
    }
}

struct SiteGlassCard: View {
    let site: EvoSite
    let onRead: () -> Void
    let onToggle: () -> Void
    let onDelete: () -> Void
    @State private var testing = false

    private var upBytes: Double { ReelEvoSizeParser.bytes(from: site.stats?.uploaded) }
    private var dnBytes: Double { ReelEvoSizeParser.bytes(from: site.stats?.downloaded) }
    private var upRatio: CGFloat {
        let total = upBytes + dnBytes
        guard total > 0 else { return 0 }
        return CGFloat(min(1, max(0, upBytes / total)))
    }

    private var statusColor: Color {
        if !site.enabled { return .gray }
        if site.lastRead?.ok == true { return ReelEvoTheme.upload }
        if site.lastRead?.ok == false { return .red }
        return ReelEvoTheme.amber
    }

    private var host: String {
        URL(string: site.address)?.host ?? site.address
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack(spacing: 10) {
                SiteFaviconView(address: site.address, name: site.name, fallbackColor: statusColor, size: 46, cornerRadius: 12)

                VStack(alignment: .leading, spacing: 2) {
                    HStack(spacing: 6) {
                        Text(site.name)
                            .font(.subheadline.bold())
                        ReelEvoStatusDot(color: statusColor, size: 7)
                        if !site.enabled {
                            ReelEvoPill(text: "已停用")
                        }
                    }
                    Text(host)
                        .font(.caption2)
                        .foregroundStyle(.secondary)
                        .lineLimit(1)
                }

                Spacer()

                Button {
                    guard !testing else { return }
                    ReelEvoHaptics.light()
                    testing = true
                    onRead()
                    DispatchQueue.main.asyncAfter(deadline: .now() + 1.5) {
                        testing = false
                    }
                } label: {
                    HStack(spacing: 4) {
                        if testing {
                            ProgressView()
                                .controlSize(.mini)
                        } else {
                            Image(systemName: "antenna.radiowaves.left.and.right")
                                .font(.system(size: 10.5, weight: .semibold))
                        }
                        Text("测试")
                            .font(.caption2.weight(.semibold))
                    }
                    .padding(.horizontal, 10)
                    .padding(.vertical, 6)
                    .foregroundStyle(.primary)
                    .glassChrome()
                }
                .buttonStyle(.plain)
            }

            // 上传/下载比例条
            GeometryReader { geo in
                ZStack(alignment: .leading) {
                    Capsule()
                        .fill(dnBytes > 0 ? ReelEvoTheme.download.opacity(0.35) : Color.secondary.opacity(0.15))
                        .frame(height: 5)
                    Capsule()
                        .fill(ReelEvoTheme.upload)
                        .frame(width: max(0, geo.size.width * upRatio), height: 5)
                }
            }
            .frame(height: 5)

            HStack(spacing: 10) {
                Label(site.stats?.uploaded ?? "—", systemImage: "arrow.up")
                    .foregroundStyle(ReelEvoTheme.upload)
                Label(site.stats?.downloaded ?? "—", systemImage: "arrow.down")
                    .foregroundStyle(ReelEvoTheme.download)
                Spacer(minLength: 4)
                if let ratio = site.stats?.ratio, !ratio.isEmpty {
                    Text("分享率 \(ratio)")
                        .foregroundStyle(ReelEvoTheme.info)
                }
                if let seed = site.stats?.seedingCount {
                    Text("做种 \(seed)")
                        .foregroundStyle(.secondary)
                }
            }
            .font(.caption2.monospacedDigit().weight(.medium))
            .lineLimit(1)

            if let last = site.lastRead, !last.ok {
                Text(last.message)
                    .font(.caption2)
                    .foregroundStyle(.red)
                    .lineLimit(1)
            }
        }
        .opacity(site.enabled ? 1 : 0.65)
        .glassCard(cornerRadius: 18, padding: 14)
        .contextMenu {
            Button(action: onRead) { Label("立即读取", systemImage: "arrow.clockwise") }
            Button(action: onToggle) { Label(site.enabled ? "停用站点" : "启用站点", systemImage: "power") }
            Button(role: .destructive, action: onDelete) { Label("删除站点", systemImage: "trash") }
        }
    }
}

struct SiteDetailView: View {
    @ObservedObject var engine: EvoEngineService
    let siteId: String
    @Environment(\.dismiss) private var dismiss
    @State private var reading = false
    @State private var confirmDelete = false

    private var site: EvoSite? {
        engine.sites.first(where: { $0.id == siteId })
    }

    private func statusColor(for site: EvoSite) -> Color {
        if !site.enabled { return .gray }
        if site.lastRead?.ok == true { return ReelEvoTheme.upload }
        if site.lastRead?.ok == false { return .red }
        return ReelEvoTheme.amber
    }

    private func statusText(for site: EvoSite) -> String {
        if !site.enabled { return "已停用" }
        if site.lastRead?.ok == true { return "连接正常" }
        if site.lastRead?.ok == false { return "读取异常" }
        return "待读取"
    }

    private func formattedTime(_ ts: Double?) -> String {
        guard let ts, ts > 0 else { return "—" }
        let seconds = ts > 1_000_000_000_000 ? ts / 1000.0 : ts
        let df = DateFormatter()
        df.dateFormat = "MM-dd HH:mm"
        return df.string(from: Date(timeIntervalSince1970: seconds))
    }

    var body: some View {
        ZStack {
            ReelEvoBackdrop()
            if let site {
                ScrollView {
                    VStack(spacing: 14) {
                        headerCard(site)
                        statsGrid(site)
                        accountCard(site)
                        statusCard(site)
                        actionButtons(site)
                    }
                    .padding(.horizontal, 16)
                    .padding(.top, 8)
                    .padding(.bottom, 32)
                }
                .navigationTitle(site.name)
                .navigationBarTitleDisplayMode(.inline)
                .onAppear {
                    withAnimation(.easeInOut(duration: 0.22)) { engine.hideTabBar = true }
                }
                .onDisappear {
                    withAnimation(.easeInOut(duration: 0.22)) { engine.hideTabBar = false }
                }
                .confirmationDialog("确定删除「\(site.name)」？", isPresented: $confirmDelete, titleVisibility: .visible) {
                    Button("删除站点", role: .destructive) {
                        Task {
                            await engine.deleteSite(site.id)
                            dismiss()
                        }
                    }
                    Button("取消", role: .cancel) {}
                }
            } else {
                Text("站点已删除")
                    .foregroundStyle(.secondary)
            }
        }
    }

    private func headerCard(_ site: EvoSite) -> some View {
        let color = statusColor(for: site)
        let host = URL(string: site.address)?.host ?? site.address
        return HStack(spacing: 14) {
            SiteFaviconView(address: site.address, name: site.name, fallbackColor: color, size: 56, cornerRadius: 14)
            VStack(alignment: .leading, spacing: 5) {
                HStack(spacing: 6) {
                    Text(site.name)
                        .font(.title3.bold())
                        .lineLimit(1)
                    ReelEvoStatusDot(color: color, size: 8)
                }
                Text(host)
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .lineLimit(1)
                HStack(spacing: 6) {
                    ReelEvoPill(text: statusText(for: site), color: color, filled: true)
                    ReelEvoPill(text: site.architecture.uppercased(), color: ReelEvoTheme.info, filled: false)
                }
            }
            Spacer(minLength: 0)
        }
        .glassCard(cornerRadius: 20, padding: 16)
    }

    private func statsGrid(_ site: EvoSite) -> some View {
        let stats = site.stats
        return LazyVGrid(columns: [GridItem(.flexible(), spacing: 10), GridItem(.flexible(), spacing: 10)], spacing: 10) {
            detailStatBox(title: "上传量", value: stats?.uploaded ?? "—", icon: "arrow.up.circle.fill", color: ReelEvoTheme.upload)
            detailStatBox(title: "下载量", value: stats?.downloaded ?? "—", icon: "arrow.down.circle.fill", color: ReelEvoTheme.download)
            detailStatBox(title: "分享率", value: stats?.ratio ?? "—", icon: "chart.pie.fill", color: ReelEvoTheme.info)
            detailStatBox(title: "魔力 / 积分", value: stats?.bonus ?? "—", icon: "sparkles", color: ReelEvoTheme.amber)
            detailStatBox(title: "做种数", value: stats?.seedingCount.map(String.init) ?? "—", icon: "leaf.circle.fill", color: ReelEvoTheme.upload)
            detailStatBox(title: "做种体积", value: stats?.seedingVolume ?? "—", icon: "internaldrive.fill", color: ReelEvoTheme.accent)
        }
    }

    private func detailStatBox(title: String, value: String, icon: String, color: Color) -> some View {
        VStack(alignment: .leading, spacing: 6) {
            HStack(spacing: 6) {
                Image(systemName: icon)
                    .font(.subheadline)
                    .foregroundStyle(color)
                Text(title)
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }
            Text(value)
                .font(.headline.monospacedDigit())
                .lineLimit(1)
                .minimumScaleFactor(0.75)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .glassCard(cornerRadius: 16, padding: 13)
    }

    private func accountCard(_ site: EvoSite) -> some View {
        VStack(alignment: .leading, spacing: 10) {
            Text("账号信息")
                .font(.subheadline.weight(.semibold))
            infoRow(label: "用户名", value: site.stats?.username ?? "—")
            infoRow(label: "等级", value: site.stats?.level ?? "—")
            infoRow(label: "UID", value: site.stats?.userId ?? "—")
            if let tags = site.tags, !tags.isEmpty {
                HStack(alignment: .top) {
                    Text("标签")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                    Spacer()
                    Text(tags.joined(separator: " · "))
                        .font(.caption.weight(.medium))
                        .multilineTextAlignment(.trailing)
                }
            }
        }
        .glassCard(cornerRadius: 18, padding: 14)
    }

    private func statusCard(_ site: EvoSite) -> some View {
        VStack(alignment: .leading, spacing: 8) {
            Text("上次读取状态")
                .font(.subheadline.weight(.semibold))
            infoRow(label: "时间", value: formattedTime(site.lastRead?.at))
            if let msg = site.lastRead?.message, !msg.isEmpty {
                Text(msg)
                    .font(.caption)
                    .foregroundStyle(site.lastRead?.ok == true ? Color.secondary : Color.red)
            } else {
                Text("尚未读取")
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }
        }
        .glassCard(cornerRadius: 18, padding: 14)
    }

    private func infoRow(label: String, value: String) -> some View {
        HStack {
            Text(label)
                .font(.caption)
                .foregroundStyle(.secondary)
            Spacer()
            Text(value)
                .font(.subheadline.weight(.medium).monospacedDigit())
                .lineLimit(1)
        }
    }

    private func actionButtons(_ site: EvoSite) -> some View {
        VStack(spacing: 10) {
            Button {
                reading = true
                ReelEvoHaptics.light()
                Task {
                    await engine.readSite(site.id)
                    reading = false
                }
            } label: {
                HStack(spacing: 8) {
                    if reading { ProgressView().controlSize(.small) } else { Image(systemName: "arrow.clockwise") }
                    Text("立即读取")
                        .fontWeight(.semibold)
                }
                .frame(maxWidth: .infinity)
                .padding(.vertical, 12)
                .background(ReelEvoTheme.accent.opacity(0.18), in: RoundedRectangle(cornerRadius: 14, style: .continuous))
                .foregroundStyle(ReelEvoTheme.accent)
            }
            .buttonStyle(.plain)
            .disabled(reading)

            HStack(spacing: 10) {
                Button {
                    ReelEvoHaptics.light()
                    Task { await engine.toggleSite(site.id, enabled: !site.enabled) }
                } label: {
                    Label(site.enabled ? "停用站点" : "启用站点", systemImage: "power")
                        .font(.subheadline.weight(.medium))
                        .frame(maxWidth: .infinity)
                        .padding(.vertical, 11)
                        .background(Color.secondary.opacity(0.14), in: RoundedRectangle(cornerRadius: 14, style: .continuous))
                        .foregroundStyle(.primary)
                }
                .buttonStyle(.plain)

                Button {
                    confirmDelete = true
                } label: {
                    Label("删除站点", systemImage: "trash")
                        .font(.subheadline.weight(.medium))
                        .frame(maxWidth: .infinity)
                        .padding(.vertical, 11)
                        .background(Color.red.opacity(0.14), in: RoundedRectangle(cornerRadius: 14, style: .continuous))
                        .foregroundStyle(.red)
                }
                .buttonStyle(.plain)
            }
        }
    }
}

struct AddSiteSheet: View {
    @ObservedObject var engine: EvoEngineService
    @Environment(\.dismiss) private var dismiss
    @State private var mode = 0

    // 手动添加
    @State private var name = ""
    @State private var address = "https://"
    @State private var architecture = "nexusphp"
    @State private var cookie = ""

    // 探测清单
    @State private var catalogQuery = ""
    @State private var catalog: [EvoCatalogRecord] = []
    @State private var pickedIds: Set<String> = []
    @State private var probing = false

    // 维护清单
    @State private var cName = ""
    @State private var cHost = ""
    @State private var cSchema = "NexusPHP"
    @State private var cTags = ""

    var body: some View {
        NavigationStack {
            VStack(spacing: 0) {
                Picker("模式", selection: $mode) {
                    Text("手动添加").tag(0)
                    Text("全站探测").tag(1)
                    Text("维护清单").tag(2)
                }
                .pickerStyle(.segmented)
                .padding()

                if mode == 0 {
                    manualForm
                } else if mode == 1 {
                    probeList
                } else {
                    catalogMaintainForm
                }
            }
            .navigationTitle("添加站点")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("关闭") { dismiss() }
                }
                if mode == 0 {
                    ToolbarItem(placement: .confirmationAction) {
                        Button("保存") {
                            Task {
                                let ok = await engine.saveSite([
                                    "name": name,
                                    "address": address,
                                    "architecture": architecture,
                                    "cookie": cookie,
                                ])
                                if ok {
                                    ReelEvoHaptics.success()
                                    dismiss()
                                }
                            }
                        }
                        .disabled(name.trimmingCharacters(in: .whitespaces).isEmpty || address.trimmingCharacters(in: .whitespaces).isEmpty)
                    }
                } else if mode == 1 {
                    ToolbarItem(placement: .confirmationAction) {
                        Button {
                            probing = true
                            Task {
                                await engine.probeAndImport(ids: Array(pickedIds))
                                probing = false
                                dismiss()
                            }
                        } label: {
                            if probing { ProgressView() } else { Text("探测(\(pickedIds.count))") }
                        }
                        .disabled(pickedIds.isEmpty || probing)
                    }
                } else {
                    ToolbarItem(placement: .confirmationAction) {
                        Button("保存") {
                            Task {
                                let ok = await engine.addCustomCatalog(name: cName, host: cHost, schema: cSchema, tags: cTags)
                                if ok {
                                    cName = ""; cHost = ""; cTags = ""
                                    mode = 1
                                    catalog = await engine.listCatalog(query: catalogQuery)
                                }
                            }
                        }
                        .disabled(cName.trimmingCharacters(in: .whitespaces).isEmpty || cHost.trimmingCharacters(in: .whitespaces).isEmpty)
                    }
                }
            }
            .task {
                if catalog.isEmpty {
                    catalog = await engine.listCatalog(query: "")
                }
            }
        }
    }

    private var manualForm: some View {
        Form {
            Section("基本信息") {
                TextField("站点名称", text: $name)
                TextField("站点地址 (https://...)", text: $address)
                    .keyboardType(.URL)
                    .autocapitalization(.none)
                Picker("架构", selection: $architecture) {
                    Text("NexusPHP / TBDev").tag("nexusphp")
                    Text("Gazelle").tag("gazelle")
                    Text("UNIT3D").tag("unit3d")
                    Text("BtiTracker").tag("btitracker")
                    Text("M-Team").tag("mtorrent")
                    Text("KaraGarga").tag("karagarga")
                }
            }
            Section("登录凭据") {
                TextEditor(text: $cookie)
                    .frame(minHeight: 96)
                    .autocapitalization(.none)
            }
        }
    }

    private var probeList: some View {
        VStack(spacing: 0) {
            TextField("筛选名称或域名", text: $catalogQuery)
                .textFieldStyle(.roundedBorder)
                .padding(.horizontal)
                .padding(.bottom, 8)
                .onChange(of: catalogQuery) { q in
                    Task { catalog = await engine.listCatalog(query: q) }
                }
            List(catalog) { rec in
                Button {
                    if pickedIds.contains(rec.id) { pickedIds.remove(rec.id) }
                    else { pickedIds.insert(rec.id) }
                } label: {
                    HStack {
                        Image(systemName: pickedIds.contains(rec.id) ? "checkmark.circle.fill" : "circle")
                            .foregroundStyle(pickedIds.contains(rec.id) ? ReelEvoTheme.accent : .secondary)
                        VStack(alignment: .leading, spacing: 2) {
                            Text(rec.name).font(.subheadline.weight(.medium)).foregroundStyle(.primary)
                            Text(rec.hosts.joined(separator: " / ")).font(.caption2).foregroundStyle(.secondary)
                        }
                        Spacer()
                        ReelEvoPill(text: rec.schema)
                    }
                }
            }
            .listStyle(.plain)
        }
    }

    private var catalogMaintainForm: some View {
        Form {
            Section("添加站点到清单") {
                TextField("名称（如 BlueBird）", text: $cName)
                TextField("域名（如 bluebird-hd.org）", text: $cHost)
                    .keyboardType(.URL)
                    .autocapitalization(.none)
                Picker("架构", selection: $cSchema) {
                    Text("NexusPHP / TBDev").tag("NexusPHP")
                    Text("Gazelle").tag("Gazelle")
                    Text("UNIT3D").tag("UNIT3D")
                    Text("BtiTracker").tag("BtiTracker")
                }
                TextField("标签（逗号分隔）", text: $cTags)
            }
        }
    }
}
