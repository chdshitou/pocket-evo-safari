//
//  DownloadersView.swift
//  ReelEvo
//

import SwiftUI

struct DownloadersTabView: View {
    @ObservedObject var engine: EvoEngineService
    @State private var editingServer: EvoDownloaderServer?
    @State private var showNew = false

    private func setDefault(_ target: EvoDownloaderServer) {
        let next = engine.servers.map { srv -> EvoDownloaderServer in
            var copy = srv
            copy.isDefault = (srv.id == target.id)
            return copy
        }
        ReelEvoHaptics.light()
        Task { await engine.saveServers(next) }
    }

    var body: some View {
        NavigationStack {
            ZStack {
                ReelEvoBackdrop()
                ScrollView {
                    if engine.servers.isEmpty {
                        VStack(spacing: 12) {
                            Image(systemName: "externaldrive.badge.plus")
                                .font(.system(size: 42))
                                .foregroundStyle(.secondary)
                            Text("暂未配置下载器")
                                .font(.headline)
                            Text("点击右上角 + 添加 qBittorrent、Transmission 或 Aria2")
                                .font(.caption)
                                .foregroundStyle(.secondary)
                                .multilineTextAlignment(.center)
                        }
                        .glassCard(cornerRadius: 20, padding: 28)
                        .padding(.horizontal, 16)
                        .padding(.top, 24)
                    } else {
                        LazyVStack(spacing: 12) {
                            ForEach(engine.servers) { srv in
                                DownloaderGlassCard(
                                    server: srv,
                                    onTest: { Task { await engine.testDownloader(srv) } },
                                    onDefault: { setDefault(srv) },
                                    onEdit: { editingServer = srv },
                                    onDelete: {
                                        let next = engine.servers.filter { $0.id != srv.id }
                                        Task { await engine.saveServers(next) }
                                        ReelEvoHaptics.warning()
                                    }
                                )
                            }
                        }
                        .padding(.horizontal, 16)
                        .padding(.top, 4)
                        .padding(.bottom, 96)
                    }
                }
            }
            .navigationTitle("下载器")
            .toolbar {
                ToolbarItem(placement: .topBarTrailing) {
                    Button {
                        ReelEvoHaptics.light()
                        showNew = true
                    } label: {
                        Image(systemName: "plus")
                            .font(.subheadline.weight(.bold))
                            .frame(width: 32, height: 32)
                            .foregroundStyle(.primary)
                            .glassChrome(tint: ReelEvoTheme.accent)
                    }
                }
            }
            .sheet(item: $editingServer) { srv in
                DownloaderEditSheet(engine: engine, existing: srv)
                    .presentationDragIndicator(.visible)
            }
            .sheet(isPresented: $showNew) {
                DownloaderEditSheet(engine: engine, existing: nil)
                    .presentationDragIndicator(.visible)
            }
        }
    }
}

struct DownloaderGlassCard: View {
    let server: EvoDownloaderServer
    let onTest: () -> Void
    let onDefault: () -> Void
    let onEdit: () -> Void
    let onDelete: () -> Void

    private var kindIcon: String {
        switch server.kind.lowercased() {
        case "qbittorrent": return "arrow.down.circle.fill"
        case "transmission": return "arrow.triangle.2.circlepath.circle.fill"
        default: return "bolt.circle.fill"
        }
    }

    private var kindColor: Color {
        switch server.kind.lowercased() {
        case "qbittorrent": return ReelEvoTheme.info
        case "transmission": return ReelEvoTheme.accent
        default: return ReelEvoTheme.amber
        }
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            HStack(spacing: 12) {
                Image(systemName: kindIcon)
                    .font(.system(size: 32))
                    .foregroundStyle(kindColor)

                VStack(alignment: .leading, spacing: 3) {
                    HStack(spacing: 6) {
                        Text(server.name).font(.headline)
                        if server.isDefault == true {
                            ReelEvoPill(text: "默认", color: ReelEvoTheme.accent, filled: true)
                        }
                    }
                    Text(server.url)
                        .font(.caption.monospaced())
                        .foregroundStyle(.secondary)
                        .lineLimit(1)
                }
                Spacer()
                ReelEvoPill(text: server.kind.uppercased())
            }

            HStack(spacing: 8) {
                cardButton(title: "测试连接", icon: "antenna.radiowaves.left.and.right", tint: ReelEvoTheme.info, action: onTest)
                cardButton(
                    title: server.isDefault == true ? "已默认" : "设为默认",
                    icon: server.isDefault == true ? "checkmark.circle.fill" : "star",
                    tint: ReelEvoTheme.amber,
                    disabled: server.isDefault == true,
                    action: onDefault
                )
                cardButton(title: "编辑", icon: "slider.horizontal.3", tint: .primary, action: onEdit)
            }
        }
        .glassCard(cornerRadius: 18, padding: 14)
        .contextMenu {
            Button(action: onTest) { Label("测试连接", systemImage: "antenna.radiowaves.left.and.right") }
            if server.isDefault != true {
                Button(action: onDefault) { Label("设为默认", systemImage: "star") }
            }
            Button(action: onEdit) { Label("编辑", systemImage: "pencil") }
            Button(role: .destructive, action: onDelete) { Label("删除下载器", systemImage: "trash") }
        }
    }

    private func cardButton(title: String, icon: String, tint: Color, disabled: Bool = false, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            HStack(spacing: 4) {
                Image(systemName: icon).font(.caption2)
                Text(title).font(.caption.weight(.semibold))
            }
            .frame(maxWidth: .infinity)
            .frame(height: 36)
            .background(Color.secondary.opacity(disabled ? 0.06 : 0.14), in: RoundedRectangle(cornerRadius: 10, style: .continuous))
            .foregroundStyle(disabled ? .secondary : tint)
        }
        .buttonStyle(.plain)
        .disabled(disabled)
    }
}

struct DownloaderEditSheet: View {
    @ObservedObject var engine: EvoEngineService
    let existing: EvoDownloaderServer?
    @Environment(\.dismiss) private var dismiss
    @State private var name = ""
    @State private var kind = "qbittorrent"
    @State private var url = "http://"
    @State private var username = ""
    @State private var password = ""
    @State private var isDefault = false

    var body: some View {
        NavigationStack {
            Form {
                Section("服务器") {
                    TextField("名称", text: $name)
                    Picker("类型", selection: $kind) {
                        Text("qBittorrent").tag("qbittorrent")
                        Text("Transmission").tag("transmission")
                        Text("Aria2").tag("aria2")
                    }
                    TextField("地址", text: $url).keyboardType(.URL).autocapitalization(.none)
                }
                Section("认证") {
                    TextField("用户名", text: $username).autocapitalization(.none)
                    SecureField("密码 / Secret", text: $password)
                    Toggle("设为默认", isOn: $isDefault)
                }
            }
            .navigationTitle(existing == nil ? "添加下载器" : "编辑下载器")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) { Button("取消") { dismiss() } }
                ToolbarItem(placement: .confirmationAction) {
                    Button("保存") {
                        let id = existing?.id ?? UUID().uuidString
                        let updated = EvoDownloaderServer(
                            id: id,
                            name: name,
                            kind: kind,
                            url: url,
                            username: username.isEmpty ? nil : username,
                            password: password.isEmpty ? nil : password,
                            isDefault: isDefault,
                            directories: existing?.directories
                        )
                        var next = engine.servers.map { srv -> EvoDownloaderServer in
                            var copy = srv
                            if isDefault { copy.isDefault = false }
                            return copy
                        }
                        if let idx = next.firstIndex(where: { $0.id == id }) {
                            next[idx] = updated
                        } else {
                            next.append(updated)
                        }
                        Task {
                            await engine.saveServers(next)
                            ReelEvoHaptics.success()
                            dismiss()
                        }
                    }
                    .disabled(name.trimmingCharacters(in: .whitespaces).isEmpty || url.trimmingCharacters(in: .whitespaces).isEmpty)
                }
            }
            .onAppear {
                if let existing {
                    name = existing.name
                    kind = existing.kind
                    url = existing.url
                    username = existing.username ?? ""
                    password = existing.password ?? ""
                    isDefault = existing.isDefault ?? false
                }
            }
        }
    }
}
