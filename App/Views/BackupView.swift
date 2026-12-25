import OhoCore
import SwiftUI
import UniformTypeIdentifiers

// MARK: - BackupView

/// Backup & restore screen supporting full app data (`.ohobackup`) and favorites-only (`.ohofavorites`).
public struct BackupView: View {
    @EnvironmentObject private var container: OhoAppContainer

    public let favoritesOnly: Bool

    @State private var viewModel: BackupViewModel?
    @State private var isBusy: Bool = false
    @State private var busyMessage: String = "正在处理..."

    @State private var showExportPasswordSheet: Bool = false
    @State private var pendingExportKind: BackupKind = .app
    @State private var exportPassword: String = ""
    @State private var exportConfirmPassword: String = ""

    @State private var showFileImporter: Bool = false
    @State private var pendingImportKind: BackupKind = .app
    @State private var pendingImportData: Data?
    @State private var importPassword: String = ""
    @State private var showImportPasswordSheet: Bool = false

    @State private var inspectedSummary: BackupSummary?
    @State private var showRestoreSummarySheet: Bool = false
    @State private var showOverwriteConfirm: Bool = false

    @State private var shareURL: URL?
    @State private var showShareSheet: Bool = false

    private static let backupUTTypes: [UTType] = [.data]

    public init(favoritesOnly: Bool = false) {
        self.favoritesOnly = favoritesOnly
    }

    public var body: some View {
        ZStack {
            List {
                if !favoritesOnly {
                    Section {
                        Button {
                            pendingExportKind = .app
                            exportPassword = ""
                            exportConfirmPassword = ""
                            showExportPasswordSheet = true
                        } label: {
                            Label("导出 App 数据", systemImage: "square.and.arrow.up")
                        }

                        Button {
                            pendingImportKind = .app
                            showFileImporter = true
                        } label: {
                            Label("导入 App 数据", systemImage: "square.and.arrow.down")
                        }
                    } header: {
                        Text("完整备份 (.ohobackup)")
                    } footer: {
                        Text("使用 8–1024 位密码加密导出，包含收藏、历史、追更、漫画源及设置。")
                    }
                }

                Section {
                    Button {
                        pendingExportKind = .favorites
                        Task { await exportFavorites() }
                    } label: {
                        Label("导出全部本地收藏", systemImage: "star.square.on.square")
                    }

                    Button {
                        pendingImportKind = .favorites
                        showFileImporter = true
                    } label: {
                        Label("导入本地收藏", systemImage: "square.and.arrow.down.on.square")
                    }
                } header: {
                    Text("收藏备份 (.ohofavorites)")
                } footer: {
                    Text("仅包含本地收藏夹、收藏列表和图片收藏元数据。")
                }
            }
            .listStyle(.insetGrouped)
            .disabled(isBusy)

            if isBusy {
                VStack(spacing: 12) {
                    ProgressView()
                        .controlSize(.large)
                    Text(busyMessage)
                        .font(.subheadline.weight(.medium))
                        .foregroundStyle(.primary)
                }
                .padding(24)
                .background(.regularMaterial, in: RoundedRectangle(cornerRadius: 16))
            }
        }
        .navigationTitle(favoritesOnly ? "收藏导入导出" : "备份与恢复")
        .interactiveDismissDisabled(isBusy)
        .task {
            if viewModel == nil {
                viewModel = BackupViewModel(
                    backupRepository: container.backupRepository,
                    backupCoordinator: container.backupCoordinator
                )
            }
        }
        .sheet(isPresented: $showExportPasswordSheet) {
            NavigationStack {
                Form {
                    Section {
                        SecureField("输入密码（8–1024 个字符）", text: $exportPassword)
                        SecureField("确认密码", text: $exportConfirmPassword)
                    } header: {
                        Text("设置备份加密密码")
                    } footer: {
                        Text("请妥善保存密码。没有密码将无法解密恢复此备份。")
                    }
                }
                .navigationTitle("导出密码")
                .navigationBarTitleDisplayMode(.inline)
                .toolbar {
                    ToolbarItem(placement: .cancellationAction) {
                        Button("取消") { showExportPasswordSheet = false }
                    }
                    ToolbarItem(placement: .confirmationAction) {
                        Button("导出") {
                            let password = exportPassword
                            showExportPasswordSheet = false
                            Task { await exportAppData(password: password) }
                        }
                        .disabled(!isValidExportPassword)
                    }
                }
            }
        }
        .sheet(isPresented: $showImportPasswordSheet) {
            NavigationStack {
                Form {
                    Section {
                        SecureField("输入备份密码", text: $importPassword)
                    } header: {
                        Text("需要解密密码")
                    }
                }
                .navigationTitle("解锁备份")
                .navigationBarTitleDisplayMode(.inline)
                .toolbar {
                    ToolbarItem(placement: .cancellationAction) {
                        Button("取消") {
                            showImportPasswordSheet = false
                            pendingImportData = nil
                        }
                    }
                    ToolbarItem(placement: .confirmationAction) {
                        Button("继续") {
                            let pwd = importPassword
                            showImportPasswordSheet = false
                            if let data = pendingImportData {
                                Task { await inspectImport(data: data, password: pwd) }
                            }
                        }
                        .disabled(importPassword.isEmpty)
                    }
                }
            }
        }
        .sheet(isPresented: $showRestoreSummarySheet) {
            if let summary = inspectedSummary {
                restoreSummarySheet(summary)
            }
        }
        .sheet(isPresented: $showShareSheet) {
            if let shareURL {
                BackupShareSheet(url: shareURL)
            }
        }
        .documentPicker(
            isPresented: $showFileImporter,
            contentTypes: Self.backupUTTypes,
            asCopy: true,
            allowsMultipleSelection: false,
            onPick: { urls in
                guard let url = urls.first else { return }
                Task { await handleImportFile(.success(url)) }
            }
        )
        .alert("确认覆盖恢复？", isPresented: $showOverwriteConfirm) {
            Button("覆盖恢复", role: .destructive) {
                if let data = pendingImportData {
                    Task {
                        await executeRestore(
                            data: data,
                            password: pendingImportKind == .app ? importPassword : nil,
                            mode: .overwrite
                        )
                    }
                }
            }
            Button("取消", role: .cancel) {}
        } message: {
            Text("覆盖恢复将清空当前对应的本地数据，并替换为备份文件中的内容。此操作无法撤销。")
        }
    }

    private var isValidExportPassword: Bool {
        let count = exportPassword.count
        return count >= 8 && count <= 1024 && exportPassword == exportConfirmPassword
    }

    @ViewBuilder
    private func restoreSummarySheet(_ summary: BackupSummary) -> some View {
        NavigationStack {
            List {
                Section("备份内容概览") {
                    LabeledContent("类型", value: summary.kind == .app ? "完整备份" : "仅收藏")
                    LabeledContent("导出时间", value: summary.exportedAt.formatted(date: .abbreviated, time: .shortened))
                    LabeledContent("收藏漫画", value: "\(summary.comics)")
                    LabeledContent("收藏夹", value: "\(summary.lists)")
                    LabeledContent("图片收藏", value: "\(summary.imageFavorites)")
                    if summary.kind == .app {
                        LabeledContent("漫画源", value: "\(summary.sources)")
                        LabeledContent("阅读历史", value: "\(summary.history)")
                        LabeledContent("稍后再看", value: "\(summary.readLater)")
                        LabeledContent("追更", value: "\(summary.following)")
                        LabeledContent("设置项", value: "\(summary.settings)")
                    }
                }

                Section {
                    Button {
                        showRestoreSummarySheet = false
                        if let data = pendingImportData {
                            Task {
                                await executeRestore(
                                    data: data,
                                    password: summary.kind == .app ? importPassword : nil,
                                    mode: .merge
                                )
                            }
                        }
                    } label: {
                        Label("合并导入", systemImage: "arrow.triangle.merge")
                    }

                    Button(role: .destructive) {
                        showRestoreSummarySheet = false
                        showOverwriteConfirm = true
                    } label: {
                        DestructiveLabel("覆盖恢复", systemImage: "exclamationmark.arrow.triangle.2.circlepath")
                    }
                    .tint(.red)
                } footer: {
                    Text("「合并导入」保留本地已有数据并补充新项；「覆盖恢复」将替换为备份内容。")
                }
            }
            .listStyle(.insetGrouped)
            .navigationTitle("恢复预览")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("取消") {
                        showRestoreSummarySheet = false
                        pendingImportData = nil
                        inspectedSummary = nil
                    }
                }
            }
        }
    }

    private func exportAppData(password: String) async {
        guard let viewModel else { return }
        isBusy = true
        busyMessage = "正在加密导出..."
        defer { isBusy = false }
        let data: Data
        do {
            data = try await viewModel.exportBackup(
                kind: .app,
                password: password
            )
        } catch {
            container.notifications.error("\(error)", logToAppLog: false)
            return
        }
        do {
            let url = try DocumentPickerIO.writeTemporaryExport(
                data: data,
                filename: "oho-backup-\(timestampString()).ohobackup"
            )
            shareURL = url
            showShareSheet = true
            container.notifications.success("备份文件已生成")
        } catch {
            await container.appLog.error(
                tag: "backup",
                message: "Write exported backup file failed",
                fields: ["kind": "app"],
                error: "\(error)",
                deduplicate: false
            )
            container.notifications.error("\(error)", logToAppLog: false)
        }
    }

    private func exportFavorites() async {
        guard let viewModel else { return }
        isBusy = true
        busyMessage = "正在导出收藏..."
        defer { isBusy = false }
        let data: Data
        do {
            data = try await viewModel.exportBackup(
                kind: .favorites,
                password: nil
            )
        } catch {
            container.notifications.error("\(error)", logToAppLog: false)
            return
        }
        do {
            let url = try DocumentPickerIO.writeTemporaryExport(
                data: data,
                filename: "oho-favorites-\(timestampString()).ohofavorites"
            )
            shareURL = url
            showShareSheet = true
            container.notifications.success("收藏备份已生成")
        } catch {
            await container.appLog.error(
                tag: "backup",
                message: "Write exported backup file failed",
                fields: ["kind": "favorites"],
                error: "\(error)",
                deduplicate: false
            )
            container.notifications.error("\(error)", logToAppLog: false)
        }
    }

    private func handleImportFile(_ result: Result<URL, Error>) async {
        switch result {
        case .failure(let error):
            await container.appLog.error(
                tag: "backup",
                message: "Pick backup file failed",
                error: "\(error)",
                deduplicate: false
            )
            container.notifications.error("\(error)", logToAppLog: false)
        case .success(let url):
            let data: Data
            do {
                data = try DocumentPickerIO.readSecurityScopedData(from: url)
            } catch {
                await container.appLog.error(
                    tag: "backup",
                    message: "Read backup file failed",
                    error: "\(error)",
                    deduplicate: false
                )
                container.notifications.error("\(error)", logToAppLog: false)
                return
            }
            pendingImportData = data
            importPassword = ""
            let ext = url.pathExtension.lowercased()
            if BackupEncryption.isEncrypted(data) || pendingImportKind == .app || ext == "ohobackup" {
                if BackupEncryption.isEncrypted(data) {
                    pendingImportKind = .app
                    showImportPasswordSheet = true
                } else {
                    await inspectImport(data: data, password: nil)
                }
            } else {
                await inspectImport(data: data, password: nil)
            }
        }
    }

    private func inspectImport(data: Data, password: String?) async {
        guard let viewModel else { return }
        isBusy = true
        busyMessage = "正在读取备份..."
        defer { isBusy = false }
        do {
            let summary = try await viewModel.inspectBackup(
                data: data,
                password: password
            )
            inspectedSummary = summary
            showRestoreSummarySheet = true
        } catch {
            container.notifications.error("\(error)", logToAppLog: false)
        }
    }

    private func executeRestore(data: Data, password: String?, mode: BackupRestoreMode) async {
        guard let viewModel else { return }
        isBusy = true
        busyMessage = mode == .merge ? "正在合并恢复..." : "正在覆盖恢复..."
        defer { isBusy = false }
        do {
            let summary = try await viewModel.restoreBackup(
                data: data,
                password: password,
                mode: mode
            )
            await container.annotations.refresh()
            pendingImportData = nil
            inspectedSummary = nil
            container.notifications.success("恢复完成：\(summary.comics) 本收藏漫画")
        } catch {
            container.notifications.error("\(error)", logToAppLog: false)
        }
    }

    private func timestampString() -> String {
        let formatter = DateFormatter()
        formatter.dateFormat = "yyyyMMdd-HHmmss"
        return formatter.string(from: Date())
    }
}

private struct BackupShareSheet: UIViewControllerRepresentable {
    let url: URL

    func makeUIViewController(context: Context) -> UIActivityViewController {
        UIActivityViewController(activityItems: [url], applicationActivities: nil)
    }

    func updateUIViewController(_ uiViewController: UIActivityViewController, context: Context) {}
}
