import Foundation
import OhoCore
import SwiftUI

// MARK: - ComicCoverView

public struct ComicCoverView: View {
    public let comic: ComicSummary

    @EnvironmentObject private var container: OhoAppContainer
    @State private var coverData: Data?
    @State private var isLoading = true
    @State private var isSaving = false
    @State private var saveMessage: String?

    public init(comic: ComicSummary) {
        self.comic = comic
    }

    public var body: some View {
        ZStack {
            Color.black.ignoresSafeArea()

            if isLoading {
                ProgressView()
                    .tint(.white)
            } else if let coverData, let image = UIImage(data: coverData) {
                ZoomableImageView(image: image)
            } else {
                ContentUnavailableView {
                    Label("无法加载封面", systemImage: "photo")
                } actions: {
                    Button("重试") {
                        Task { await loadCover() }
                    }
                    .buttonStyle(.borderedProminent)
                }
                .foregroundStyle(.white)
            }
        }
        .navigationTitle("封面")
        .navigationBarTitleDisplayMode(.inline)
        .toolbar {
            ToolbarItem(placement: .topBarTrailing) {
                Button {
                    Task { await saveToPhotos() }
                } label: {
                    if isSaving {
                        ProgressView()
                            .controlSize(.small)
                    } else {
                        Image(systemName: "square.and.arrow.down")
                    }
                }
                .disabled(coverData == nil || isSaving)
                .accessibilityLabel("保存到相册")
            }
        }
        .alert(
            "提示",
            isPresented: Binding(
                get: { saveMessage != nil },
                set: { if !$0 { saveMessage = nil } }
            )
        ) {
            Button("确定", role: .cancel) {}
        } message: {
            Text(saveMessage ?? "")
        }
        .task {
            await loadCover()
        }
    }

    private func loadCover() async {
        isLoading = true
        coverData = try? await container.comicRepository.cover(for: comic)
        isLoading = false
    }

    private func saveToPhotos() async {
        guard let coverData, !isSaving else { return }
        isSaving = true
        defer { isSaving = false }
        do {
            try await PhotosGallerySaver.saveImage(data: coverData)
            saveMessage = "已保存到相册"
        } catch {
            saveMessage = "保存失败: \(error)"
        }
    }
}
