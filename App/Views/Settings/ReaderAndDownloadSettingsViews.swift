import OhoCore
import SwiftUI

// MARK: - ReaderSettingsView

public struct ReaderSettingsView: View {
    @EnvironmentObject private var container: OhoAppContainer

    public var onSettingsChanged: ((ReaderSettings) -> Void)?
    public var onPreloadAll: (() -> Void)?

    @State private var viewModel: SettingsViewModel?
    @State private var reader: ReaderSettings = ReaderSettings()

    public init(
        onSettingsChanged: ((ReaderSettings) -> Void)? = nil,
        onPreloadAll: (() -> Void)? = nil
    ) {
        self.onSettingsChanged = onSettingsChanged
        self.onPreloadAll = onPreloadAll
    }

    public var body: some View {
        List {
            Section("阅读模式") {
                Picker(
                    "阅读模式",
                    selection: Binding(
                        get: { reader.mode },
                        set: { mode in
                            let updated = reader.with(mode: mode)
                            reader = updated
                            onSettingsChanged?(updated)
                            Task {
                                guard let viewModel else { return }
                                try? await viewModel.setReadingMode(mode)
                                let synced = await viewModel.snapshot.reader
                                reader = synced
                                onSettingsChanged?(synced)
                            }
                        }
                    )
                ) {
                    ForEach(ReadingMode.allCases, id: \.self) { mode in
                        Text(mode.label).tag(mode)
                    }
                }
            }

            Section("手势与操作") {
                Toggle(
                    "点击翻页",
                    isOn: Binding(
                        get: { reader.tapToTurn },
                        set: { enabled in
                            let updated = reader.with(tapToTurn: enabled)
                            reader = updated
                            onSettingsChanged?(updated)
                            Task {
                                guard let viewModel else { return }
                                try? await viewModel.setTapToTurn(enabled)
                                let synced = await viewModel.snapshot.reader
                                reader = synced
                                onSettingsChanged?(synced)
                            }
                        }
                    ))

                Toggle(
                    "双击缩放",
                    isOn: Binding(
                        get: { reader.doubleTapZoom },
                        set: { enabled in
                            let updated = reader.with(doubleTapZoom: enabled)
                            reader = updated
                            onSettingsChanged?(updated)
                            Task {
                                guard let viewModel else { return }
                                try? await viewModel.setDoubleTapZoom(enabled)
                                let synced = await viewModel.snapshot.reader
                                reader = synced
                                onSettingsChanged?(synced)
                            }
                        }
                    ))

                Toggle(
                    "长按缩放",
                    isOn: Binding(
                        get: { reader.longPressZoom },
                        set: { enabled in
                            let updated = reader.with(longPressZoom: enabled)
                            reader = updated
                            onSettingsChanged?(updated)
                            Task {
                                guard let viewModel else { return }
                                try? await viewModel.setLongPressZoom(enabled)
                                let synced = await viewModel.snapshot.reader
                                reader = synced
                                onSettingsChanged?(synced)
                            }
                        }
                    ))
            }

            Section("预加载") {
                VStack(alignment: .leading, spacing: 8) {
                    HStack {
                        Text("预加载页数")
                        Spacer()
                        Text("\(reader.preloadPages) 页")
                            .foregroundStyle(.secondary)
                    }
                    Slider(
                        value: Binding(
                            get: { Double(reader.preloadPages) },
                            set: { value in
                                let count = Int(value.rounded())
                                let updated = reader.with(preloadPages: count)
                                reader = updated
                                onSettingsChanged?(updated)
                                Task {
                                    guard let viewModel else { return }
                                    try? await viewModel.setPreloadPages(count)
                                }
                            }
                        ),
                        in: 0...Double(ReaderSettings.maxPreloadPages),
                        step: 1
                    )
                }
            }
        }
        .listStyle(.insetGrouped)
        .navigationTitle("阅读器")
        .navigationBarTitleDisplayMode(.inline)
        .task {
            if viewModel == nil {
                viewModel = makeSettingsViewModel(from: container)
            }
            if let viewModel {
                await viewModel.load()
                reader = await viewModel.snapshot.reader
            }
        }
    }
}

// MARK: - DownloadSettingsView

public struct DownloadSettingsView: View {
    @EnvironmentObject private var container: OhoAppContainer

    @State private var viewModel: SettingsViewModel?
    @State private var concurrency: Int = DownloadPreferences.defaultConcurrency
    @State private var wifiOnly: Bool = false
    @State private var coverCacheBytes: Int = 0
    @State private var isClearing: Bool = false
    @State private var toastMessage: String?

    public init() {}

    public var body: some View {
        List {
            Section("下载设置") {
                Picker(
                    "同时下载数",
                    selection: Binding(
                        get: { concurrency },
                        set: { value in
                            concurrency = value
                            Task {
                                guard let viewModel else { return }
                                try? await viewModel.setDownloadsConcurrency(value)
                                concurrency = await viewModel.snapshot.downloadsConcurrency
                            }
                        }
                    )
                ) {
                    ForEach(1...6, id: \.self) { count in
                        Text("\(count)").tag(count)
                    }
                }

                Toggle(
                    "仅在 Wi-Fi 下下载",
                    isOn: Binding(
                        get: { wifiOnly },
                        set: { value in
                            wifiOnly = value
                            Task {
                                guard let viewModel else { return }
                                try? await viewModel.setDownloadsWifiOnly(value)
                                wifiOnly = await viewModel.snapshot.downloadsWifiOnly
                            }
                        }
                    ))
            }

            Section("缓存") {
                LabeledContent("封面缓存大小", value: formattedBytes(coverCacheBytes))

                Button(role: .destructive) {
                    Task {
                        guard let viewModel else { return }
                        let beforeBytes = coverCacheBytes
                        isClearing = true
                        defer { isClearing = false }
                        await viewModel.clearCoverCache()
                        CoverMemoryCache.shared.clear()
                        coverCacheBytes = await viewModel.coverCacheBytes
                        let freed = max(0, beforeBytes - coverCacheBytes)
                        toastMessage = freed > 0 ? "已清理 \(formattedBytes(freed)) 封面缓存" : "封面缓存已清空"
                    }
                } label: {
                    HStack {
                        Text("清除封面缓存")
                        Spacer()
                        if isClearing {
                            ProgressView()
                        }
                    }
                }
                .disabled(isClearing || coverCacheBytes == 0)
            }
        }
        .listStyle(.insetGrouped)
        .navigationTitle("下载与缓存")
        .navigationBarTitleDisplayMode(.inline)
        .overlay(alignment: .bottom) {
            if let toastMessage {
                Text(toastMessage)
                    .font(.subheadline)
                    .padding(.horizontal, 16)
                    .padding(.vertical, 10)
                    .background(.ultraThinMaterial, in: Capsule())
                    .padding(.bottom, 16)
                    .transition(.move(edge: .bottom).combined(with: .opacity))
                    .task(id: toastMessage) {
                        try? await Task.sleep(nanoseconds: 2_000_000_000)
                        if self.toastMessage == toastMessage {
                            withAnimation {
                                self.toastMessage = nil
                            }
                        }
                    }
            }
        }
        .task {
            if viewModel == nil {
                viewModel = makeSettingsViewModel(from: container)
            }
            if let viewModel {
                await viewModel.load()
                concurrency = await viewModel.snapshot.downloadsConcurrency
                wifiOnly = await viewModel.snapshot.downloadsWifiOnly
                coverCacheBytes = await viewModel.coverCacheBytes
            }
        }
    }

    private func formattedBytes(_ bytes: Int) -> String {
        let formatter = ByteCountFormatter()
        formatter.countStyle = .file
        return formatter.string(fromByteCount: Int64(bytes))
    }
}
