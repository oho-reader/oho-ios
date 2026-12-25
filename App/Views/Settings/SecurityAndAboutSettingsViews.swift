import OhoCore
import SwiftUI

// MARK: - SecurityDiagnosticsView

public struct SecurityDiagnosticsView: View {
    @EnvironmentObject private var container: OhoAppContainer

    @State private var viewModel: SettingsViewModel?
    @State private var isAppLockEnabled: Bool = false
    @State private var lastError: String?

    public init() {}

    public var body: some View {
        List {
            Section {
                Toggle(
                    "应用锁（Face ID / 密码）",
                    isOn: Binding(
                        get: { isAppLockEnabled },
                        set: { enabled in
                            Task {
                                guard let viewModel else { return }
                                await viewModel.setAppLockEnabled(enabled)
                                isAppLockEnabled = await viewModel.isAppLockEnabled
                                lastError = await viewModel.lastAppLockError
                            }
                        }
                    ))
            } header: {
                Text("安全")
            } footer: {
                if let lastError, !lastError.isEmpty {
                    Text(lastError)
                        .foregroundStyle(.red)
                } else {
                    Text("开启后，返回应用时需要通过系统生物识别或设备密码解锁。")
                }
            }

            Section("诊断") {
                NavigationLink {
                    DiagnosticsView()
                } label: {
                    Label("诊断日志", systemImage: "doc.text.magnifyingglass")
                }
            }
        }
        .listStyle(.insetGrouped)
        .navigationTitle("安全与诊断")
        .navigationBarTitleDisplayMode(.inline)
        .task {
            if viewModel == nil {
                viewModel = makeSettingsViewModel(from: container)
            }
            if let viewModel {
                await viewModel.load()
                isAppLockEnabled = await viewModel.isAppLockEnabled
                lastError = await viewModel.lastAppLockError
            }
        }
    }
}

// MARK: - AboutView & AcknowledgementsView

public struct AboutView: View {
    @EnvironmentObject private var container: OhoAppContainer
    @Environment(\.openURL) private var openURL

    @State private var isCheckingUpdate = false
    @State private var availableUpdate: AppUpdateInfo?

    public init() {}

    private var shortVersion: String {
        Bundle.main.infoDictionary?["CFBundleShortVersionString"] as? String ?? "0.0.1"
    }

    private var appVersion: String {
        let build = Bundle.main.infoDictionary?["CFBundleVersion"] as? String ?? "1"
        return "\(shortVersion) (\(build))"
    }

    public var body: some View {
        List {
            Section {
                VStack(spacing: 10) {
                    RoundedRectangle(cornerRadius: 18)
                        .fill(TintShapeStyle.tint.opacity(0.15))
                        .frame(width: 72, height: 72)
                        .overlay {
                            Image(systemName: "book.pages.fill")
                                .font(.largeTitle)
                                .foregroundStyle(.tint)
                        }
                    Text("Oho")
                        .font(.title2.bold())
                    Text("版本 \(appVersion)")
                        .font(.subheadline)
                        .foregroundStyle(.secondary)
                }
                .frame(maxWidth: .infinity)
                .padding(.vertical, 12)
            }

            Section {
                Button {
                    Task { await checkForUpdates() }
                } label: {
                    HStack {
                        Label("检查更新", systemImage: "arrow.triangle.2.circlepath")
                        Spacer()
                        if isCheckingUpdate {
                            ProgressView()
                        }
                    }
                }
                .disabled(isCheckingUpdate)

                NavigationLink("开源许可与致谢") {
                    AcknowledgementsView()
                }
            }
        }
        .listStyle(.insetGrouped)
        .navigationTitle("关于")
        .navigationBarTitleDisplayMode(.inline)
        .alert(
            "发现新版本",
            isPresented: Binding(
                get: { availableUpdate != nil },
                set: { presented in
                    if !presented {
                        availableUpdate = nil
                    }
                }
            ),
            presenting: availableUpdate
        ) { update in
            Button("取消", role: .cancel) {
                availableUpdate = nil
            }
            Button("确定") {
                let url = update.releaseURL
                availableUpdate = nil
                openURL(url)
            }
        } message: { update in
            Text("当前版本 v\(update.currentVersion)，最新版本 v\(update.latestVersion)，是否前往 GitHub 最新版本页面？")
        }
    }

    private func checkForUpdates() async {
        guard !isCheckingUpdate else { return }
        isCheckingUpdate = true
        defer { isCheckingUpdate = false }

        do {
            let result = try await container.appUpdateService.checkForUpdates(currentVersion: shortVersion)
            switch result {
            case .updateAvailable(let info):
                availableUpdate = info
            case .upToDate:
                container.notifications.notify("当前已是最新版本", kind: .info)
            }
        } catch {
            container.notifications.error(error.localizedDescription, logToAppLog: false)
        }
    }
}

public struct AcknowledgementsView: View {
    private struct Acknowledgement: Identifiable {
        let id = UUID()
        let name: String
        let license: String
        let description: String
    }

    private let items: [Acknowledgement] = [
        Acknowledgement(
            name: "SwiftSoup",
            license: "MIT License",
            description: "用于解析和查询 HTML 文档的纯 Swift 解析器。"
        ),
        Acknowledgement(
            name: "Apple System Frameworks",
            license: "Apple SDK",
            description:
                "SwiftUI, SQLite3, JavaScriptCore, CryptoKit, CommonCrypto, ImageIO, CoreGraphics, WebKit, Security, LocalAuthentication, Network, Photos, zlib."
        ),
    ]

    public init() {}

    public var body: some View {
        List {
            ForEach(items) { item in
                VStack(alignment: .leading, spacing: 4) {
                    HStack {
                        Text(item.name)
                            .font(.body.weight(.semibold))
                        Spacer()
                        Text(item.license)
                            .font(.caption)
                            .foregroundStyle(.secondary)
                    }
                    Text(item.description)
                        .font(.subheadline)
                        .foregroundStyle(.secondary)
                }
                .padding(.vertical, 2)
            }
        }
        .listStyle(.insetGrouped)
        .navigationTitle("开源许可与致谢")
        .navigationBarTitleDisplayMode(.inline)
    }
}
