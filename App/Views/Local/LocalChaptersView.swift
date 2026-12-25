import OhoCore
import SwiftUI

// MARK: - LocalChaptersView

/// Displays chapters of a single local (imported or downloaded) comic with multi-select delete/export.
public struct LocalChaptersView: View {
    @EnvironmentObject private var container: OhoAppContainer
    @Environment(\.dismiss) private var dismiss

    public let item: LocalComicItem
    public let onChanged: (() -> Void)?

    @State private var isSelecting: Bool = false
    @State private var selectedIds: Set<String> = []
    @State private var showDeleteConfirm: Bool = false
    @State private var exportURLs: [URL] = []
    @State private var showExportSheet: Bool = false
    @State private var errorMessage: String?

    public init(item: LocalComicItem, onChanged: (() -> Void)? = nil) {
        self.item = item
        self.onChanged = onChanged
    }

    private struct ChapterRow: Identifiable {
        let id: String
        let chapterId: String
        let title: String
        let pageCount: Int
    }

    private var chapterRows: [ChapterRow] {
        switch item {
        case .imported(let comic):
            return comic.chapters.map {
                ChapterRow(id: $0.id, chapterId: $0.id, title: $0.title, pageCount: $0.pageCount)
            }
        case .downloaded(_, let chapters):
            return chapters.map {
                ChapterRow(id: $0.id, chapterId: $0.chapter.id, title: $0.chapter.title, pageCount: $0.pageCount)
            }
        }
    }

    public var body: some View {
        List {
            if let errorMessage {
                Label(errorMessage, systemImage: "exclamationmark.triangle.fill")
                    .font(.subheadline)
                    .foregroundStyle(.red)
            }

            ForEach(chapterRows) { row in
                if isSelecting {
                    Button {
                        if selectedIds.contains(row.id) {
                            selectedIds.remove(row.id)
                        } else {
                            selectedIds.insert(row.id)
                        }
                    } label: {
                        HStack(spacing: 12) {
                            Image(systemName: selectedIds.contains(row.id) ? "checkmark.circle.fill" : "circle")
                                .foregroundStyle(selectedIds.contains(row.id) ? AnyShapeStyle(TintShapeStyle.tint) : AnyShapeStyle(Color.secondary))
                            Text(row.title)
                                .font(.body)
                                .foregroundStyle(.primary)
                            Spacer()
                        }
                        .contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)
                } else {
                    NavigationLink(
                        value: OhoRoute.reader(
                            ReaderRoutePayload(
                                comic: item.summary,
                                initialChapterId: row.chapterId,
                                isOffline: true
                            )
                        )
                    ) {
                        Text(row.title)
                            .font(.body)
                            .foregroundStyle(.primary)
                    }
                }
            }
        }
        .listStyle(.plain)
        .navigationTitle(item.title)
        .logError(errorMessage, tag: "local", to: container.appLog)
        .navigationBarTitleDisplayMode(.inline)
        .toolbar {
            ToolbarItem(placement: .topBarTrailing) {
                Button {
                    isSelecting.toggle()
                    if !isSelecting { selectedIds.removeAll() }
                } label: {
                    Image(systemName: isSelecting ? "checkmark" : "checklist")
                }
                .accessibilityLabel(isSelecting ? "完成" : "多选")
            }
        }
        .safeAreaInset(edge: .bottom) {
            if isSelecting {
                HStack(spacing: 12) {
                    Button {
                        Task { await exportComicArchive() }
                    } label: {
                        Label("导出", systemImage: "square.and.arrow.up")
                            .frame(maxWidth: .infinity)
                    }
                    .disabled(selectedIds.isEmpty)

                    Button(role: .destructive) {
                        showDeleteConfirm = true
                    } label: {
                        DestructiveLabel("删除 (\(selectedIds.count))", systemImage: "trash")
                            .frame(maxWidth: .infinity)
                    }
                    .tint(.red)
                    .disabled(selectedIds.isEmpty)
                }
                .font(.subheadline.weight(.medium))
                .padding(.horizontal, 16)
                .padding(.vertical, 12)
                .background(.bar)
            }
        }
        .sheet(isPresented: $showExportSheet) {
            LocalActivityShareView(items: exportURLs)
        }
        .confirmationDialog(
            "确认删除所选的 \(selectedIds.count) 个章节？",
            isPresented: $showDeleteConfirm,
            titleVisibility: .visible
        ) {
            Button("删除", role: .destructive) {
                Task { await deleteSelectedChapters() }
            }
            Button("取消", role: .cancel) {}
        }
    }

    private func deleteSelectedChapters() async {
        let ids = Array(selectedIds)
        guard !ids.isEmpty else { return }
        let deletedAll = ids.count >= chapterRows.count
        do {
            switch item {
            case .imported(let comic):
                try await container.importedComicsRepository.deleteChapters(comicId: comic.id, chapterIds: ids)
            case .downloaded:
                try await container.downloadRepository.deleteChapters(ids: ids)
            }
            selectedIds.removeAll()
            isSelecting = false
            onChanged?()
            if deletedAll {
                dismiss()
            }
        } catch {
            errorMessage = "\(error)"
        }
    }

    private func exportComicArchive() async {
        do {
            let vm = LocalComicsViewModel(
                downloadRepository: container.downloadRepository,
                importedComicsRepository: container.importedComicsRepository
            )
            await vm.load()
            let data = try await vm.exportComic(id: item.id)
            let url = try DocumentPickerIO.writeTemporaryExport(data: data, filename: "\(item.title).cbz")
            exportURLs = [url]
            showExportSheet = true
        } catch {
            errorMessage = "\(error)"
        }
    }
}
