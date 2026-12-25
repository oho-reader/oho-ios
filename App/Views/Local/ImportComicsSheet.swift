import OhoCore
import SwiftUI
import UniformTypeIdentifiers

// MARK: - ImportComicsSheet

private enum ComicImportMode: String, Identifiable, CaseIterable {
    case singleArchive
    case singleDirectory
    case multipleArchive
    case multipleDirectory

    var id: String { rawValue }

    var title: String {
        switch self {
        case .singleArchive: return "单部漫画（压缩包）"
        case .singleDirectory: return "单部漫画（目录）"
        case .multipleArchive: return "多部漫画（总压缩包）"
        case .multipleDirectory: return "多部漫画（目录）"
        }
    }

    var subtitle: String {
        switch self {
        case .singleArchive: return "选择单个 .zip / .cbz 压缩包导入"
        case .singleDirectory: return "选择包含图片或章节子目录的漫画文件夹"
        case .multipleArchive: return "选择包含多部漫画目录或压缩包的总压缩包"
        case .multipleDirectory: return "选择包含多部漫画子目录或压缩包的父文件夹"
        }
    }

    var systemImage: String {
        switch self {
        case .singleArchive: return "doc.zipper"
        case .singleDirectory: return "folder"
        case .multipleArchive: return "archivebox"
        case .multipleDirectory: return "folder.badge.plus"
        }
    }

    var contentTypes: [UTType] {
        switch self {
        case .singleArchive, .multipleArchive: return [.data]
        case .singleDirectory, .multipleDirectory: return [.folder]
        }
    }

    var asCopy: Bool {
        switch self {
        case .singleArchive, .multipleArchive: return true
        case .singleDirectory, .multipleDirectory: return false
        }
    }
}

/// Guides the user through picking archives or directories in all 4 import modes, previewing conflicts, and importing.
public struct ImportComicsSheet: View {
    @EnvironmentObject private var container: OhoAppContainer
    @Environment(\.dismiss) private var dismiss

    @State private var selectedPickerMode: ComicImportMode = .singleArchive
    @State private var showDocumentPicker: Bool = false
    @State private var isWorking: Bool = false
    @State private var candidates: [ImportCandidate] = []
    @State private var selectedCandidateIndices: Set<Int> = []
    @State private var replaceExisting: Bool = false
    @State private var result: ImportResult?
    @State private var errorMessage: String?

    public init() {}

    public var body: some View {
        List {
            if isWorking {
                Section {
                    HStack(spacing: 12) {
                        ProgressView()
                        Text("正在扫描并解析漫画...")
                            .foregroundStyle(.secondary)
                    }
                    .padding(.vertical, 4)
                }
            }

            if let errorMessage {
                Section {
                    Label(errorMessage, systemImage: "exclamationmark.triangle.fill")
                        .font(.subheadline)
                        .foregroundStyle(.red)
                }
            }

            if let result {
                resultSection(result)
            } else if !candidates.isEmpty {
                candidatesSections
            } else if !isWorking {
                modeSelectionSection
            }
        }
        .listStyle(.insetGrouped)
        .navigationTitle("导入漫画")
        .logError(errorMessage, tag: "local", to: container.appLog)
        .navigationBarTitleDisplayMode(.inline)
        .interactiveDismissDisabled(isWorking)
        .toolbar {
            ToolbarItem(placement: .cancellationAction) {
                Button(result == nil ? "取消" : "关闭") {
                    dismiss()
                }
                .disabled(isWorking)
            }
            ToolbarItem(placement: .confirmationAction) {
                if result == nil && !candidates.isEmpty {
                    Button("导入") {
                        Task { await commitImport() }
                    }
                    .disabled(isWorking || selectedCandidateIndices.isEmpty)
                }
            }
        }
        .documentPicker(
            isPresented: $showDocumentPicker,
            contentTypes: selectedPickerMode.contentTypes,
            asCopy: selectedPickerMode.asCopy,
            allowsMultipleSelection: false,
            onPick: { urls in
                guard let url = urls.first else { return }
                let mode = selectedPickerMode
                Task { await handlePickedURL(url, mode: mode) }
            }
        )
    }

    @ViewBuilder
    private func resultSection(_ result: ImportResult) -> some View {
        Section("导入结果") {
            LabeledContent("已导入", value: "\(result.imported.count)")
            LabeledContent("已跳过", value: "\(result.skipped.count)")
            LabeledContent("失败", value: "\(result.failed.count)")
            if !result.failed.isEmpty {
                ForEach(Array(result.failed.enumerated()), id: \.offset) { _, entry in
                    VStack(alignment: .leading, spacing: 2) {
                        Text(entry.0)
                            .font(.subheadline.weight(.medium))
                        Text(entry.1)
                            .font(.caption)
                            .foregroundStyle(.red)
                    }
                }
            }
        }
    }

    @ViewBuilder
    private var candidatesSections: some View {
        Section {
            Toggle("替换已存在", isOn: $replaceExisting)
        } footer: {
            Text("开启后，同名漫画将被新导入的漫画覆盖。")
        }

        Section("预览清单 (\(selectedCandidateIndices.count)/\(candidates.count))") {
            ForEach(Array(candidates.enumerated()), id: \.offset) { index, candidate in
                candidateRow(index: index, candidate: candidate)
            }
        }
    }

    private func candidateRow(index: Int, candidate: ImportCandidate) -> some View {
        let isSelected = selectedCandidateIndices.contains(index)
        let pageTotal = candidate.chapters.reduce(0) { $0 + $1.pages.count }
        return Button {
            if isSelected {
                selectedCandidateIndices.remove(index)
            } else {
                selectedCandidateIndices.insert(index)
            }
        } label: {
            HStack(spacing: 12) {
                Image(systemName: isSelected ? "checkmark.circle.fill" : "circle")
                    .foregroundStyle(isSelected ? AnyShapeStyle(TintShapeStyle.tint) : AnyShapeStyle(Color.secondary))
                VStack(alignment: .leading, spacing: 2) {
                    HStack(spacing: 6) {
                        Text(candidate.title)
                            .font(.body)
                            .foregroundStyle(.primary)
                        if candidate.isConflict {
                            Text("已存在")
                                .font(.caption2.weight(.semibold))
                                .padding(.horizontal, 6)
                                .padding(.vertical, 2)
                                .background(Color.orange.opacity(0.18), in: Capsule())
                                .foregroundStyle(.orange)
                        }
                    }
                    Text("\(candidate.chapters.count) 章节 · \(pageTotal) 页")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }
                Spacer()
            }
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
    }

    private var modeSelectionSection: some View {
        Section {
            ForEach(ComicImportMode.allCases) { mode in
                modeRow(mode)
            }
        } header: {
            Text("选择导入方式")
        } footer: {
            Text("支持读取图片文件夹、.zip / .cbz 压缩包及可选的 ComicInfo.xml 元数据。")
        }
    }

    private func modeRow(_ mode: ComicImportMode) -> some View {
        Button {
            selectedPickerMode = mode
            showDocumentPicker = true
        } label: {
            HStack(spacing: 12) {
                Image(systemName: mode.systemImage)
                    .font(.title3)
                    .foregroundStyle(.tint)
                    .frame(width: 28)
                VStack(alignment: .leading, spacing: 2) {
                    Text(mode.title)
                        .font(.body)
                        .foregroundStyle(.primary)
                    Text(mode.subtitle)
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }
                Spacer()
                Image(systemName: "chevron.right")
                    .font(.caption.weight(.semibold))
                    .foregroundStyle(.tertiary)
            }
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
    }

    private func handlePickedURL(_ url: URL, mode: ComicImportMode) async {
        isWorking = true
        errorMessage = nil
        result = nil
        defer { isWorking = false }

        do {
            let prepared: [ImportCandidate]
            switch mode {
            case .singleArchive:
                let data = try DocumentPickerIO.readSecurityScopedData(from: url)
                let candidate = try await container.importedComicsRepository.prepareZIPImport(
                    archiveData: data,
                    filename: url.lastPathComponent
                )
                prepared = [candidate]
            case .multipleArchive:
                let data = try DocumentPickerIO.readSecurityScopedData(from: url)
                prepared = try await container.importedComicsRepository.prepareMultiZIPImport(
                    archiveData: data,
                    filename: url.lastPathComponent
                )
            case .singleDirectory:
                let accessed = url.startAccessingSecurityScopedResource()
                defer { if accessed { url.stopAccessingSecurityScopedResource() } }
                prepared = try await container.importedComicsRepository.prepareDirectoryImport(
                    directoryURL: url,
                    multiple: false
                )
            case .multipleDirectory:
                let accessed = url.startAccessingSecurityScopedResource()
                defer { if accessed { url.stopAccessingSecurityScopedResource() } }
                prepared = try await container.importedComicsRepository.prepareDirectoryImport(
                    directoryURL: url,
                    multiple: true
                )
            }
            candidates = prepared
            selectedCandidateIndices = Set(prepared.indices)
        } catch {
            errorMessage = "\(url.lastPathComponent): \(error)"
        }
    }

    private func commitImport() async {
        let chosen = candidates.enumerated()
            .filter { selectedCandidateIndices.contains($0.offset) }
            .map(\.element)
        guard !chosen.isEmpty else { return }

        isWorking = true
        errorMessage = nil
        defer { isWorking = false }
        do {
            result = try await container.importedComicsRepository.importCandidates(
                chosen,
                replaceConflicts: replaceExisting
            )
            candidates = []
            selectedCandidateIndices = []
        } catch {
            errorMessage = "\(error)"
        }
    }
}
