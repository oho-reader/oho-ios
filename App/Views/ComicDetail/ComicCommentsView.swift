import Foundation
import OhoCore
import SwiftUI

// MARK: - ComicCommentsView

public struct ComicCommentsView: View {
    public let identity: ComicIdentity
    public let title: String
    public let commentId: String?

    @EnvironmentObject private var container: OhoAppContainer

    @State private var viewModel: CommentsViewModel?
    @State private var state = CommentsViewModel.State()

    @State private var showFilterSheet = false
    @State private var newKeyword = ""
    @State private var selectedReplyComment: ComicComment?

    public init(identity: ComicIdentity, title: String, commentId: String? = nil) {
        self.identity = identity
        self.title = title
        self.commentId = commentId
    }

    public var body: some View {
        List {
            if state.filteredOutCount > 0 && state.isFilterEnabled {
                Section {
                    HStack {
                        Image(systemName: "line.3.horizontal.decrease.circle")
                            .foregroundStyle(.secondary)
                        Text("已过滤 \(state.filteredOutCount) 条评论")
                            .font(.caption)
                            .foregroundStyle(.secondary)
                        Spacer()
                        Button("暂时显示") {
                            Task { await viewModel?.setFilterEnabled(false) }
                        }
                        .font(.caption)
                    }
                }
            }

            if (!state.hasLoaded || state.pagination.isLoading) && state.comments.isEmpty {
                HStack {
                    Spacer()
                    ProgressView("加载评论...")
                    Spacer()
                }
                .listRowSeparator(.hidden)
            } else if let errorMessage = state.error, state.comments.isEmpty {
                ContentUnavailableView(
                    "加载失败",
                    systemImage: "exclamationmark.triangle",
                    description: Text(errorMessage)
                )
                .listRowSeparator(.hidden)
            } else {
                ForEach(state.comments, id: \.id) { comment in
                    HStack(alignment: .top, spacing: 12) {
                        SourceAvatarView(sourceId: identity.source, url: comment.avatarUrl)

                        VStack(alignment: .leading, spacing: 6) {
                            VStack(alignment: .leading, spacing: 2) {
                                Text(comment.author)
                                    .font(.subheadline.weight(.semibold))
                                if let timeText = displayTime(for: comment) {
                                    Text(timeText)
                                        .font(.caption)
                                        .foregroundStyle(.secondary)
                                }
                            }

                            Text(comment.content)
                                .font(.body)
                                .textSelection(.enabled)

                            if commentId == nil && state.canReadReplies && comment.replyCount > 0 {
                                Button {
                                    selectedReplyComment = comment
                                } label: {
                                    Text("\(comment.replyCount) 条回复")
                                        .font(.caption.weight(.medium))
                                        .foregroundStyle(.tint)
                                }
                                .buttonStyle(.plain)
                            }
                        }
                        .frame(maxWidth: .infinity, alignment: .leading)
                    }
                    .padding(.vertical, 4)
                    .onAppear {
                        if comment.id == state.comments.last?.id,
                            state.pagination.hasMore,
                            !state.pagination.isLoadingMore
                        {
                            Task { await viewModel?.loadNext() }
                        }
                    }
                }

                if state.pagination.isLoadingMore {
                    HStack {
                        Spacer()
                        ProgressView()
                        Spacer()
                    }
                    .listRowSeparator(.hidden)
                }
            }
        }
        .listStyle(.plain)
        .refreshable {
            await viewModel?.refresh()
        }
        .navigationTitle(commentId == nil ? "评论" : "回复")
        .navigationBarTitleDisplayMode(.inline)
        .toolbar {
            ToolbarItemGroup(placement: .topBarTrailing) {
                Button {
                    Task { await viewModel?.toggleFilterEnabled() }
                } label: {
                    Image(
                        systemName: state.isFilterEnabled
                            ? "line.3.horizontal.decrease.circle.fill" : "line.3.horizontal.decrease.circle")
                }
                .accessibilityLabel(state.isFilterEnabled ? "关闭评论过滤" : "开启评论过滤")

                Button {
                    showFilterSheet = true
                } label: {
                    Image(systemName: "gearshape")
                }
                .accessibilityLabel("评论过滤设置")
            }
        }
        .sheet(isPresented: $showFilterSheet) {
            commentFilterSheet
        }
        .navigationDestination(item: $selectedReplyComment) { comment in
            ComicCommentsView(identity: identity, title: title, commentId: comment.id)
        }
        .task {
            await runViewModel()
        }
    }

    private var commentFilterSheet: some View {
        NavigationStack {
            List {
                Section("过滤开关") {
                    Toggle(
                        "启用关键词过滤",
                        isOn: Binding(
                            get: { state.isFilterEnabled },
                            set: { value in
                                Task { await viewModel?.setFilterEnabled(value) }
                            }
                        ))
                }

                Section("添加屏蔽关键词") {
                    HStack {
                        TextField("输入关键词", text: $newKeyword)
                            .textInputAutocapitalization(.never)
                        Button("添加") {
                            let trimmed = newKeyword.trimmingCharacters(in: .whitespacesAndNewlines)
                            guard !trimmed.isEmpty else { return }
                            newKeyword = ""
                            Task { try? await viewModel?.addKeyword(trimmed) }
                        }
                        .disabled(newKeyword.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
                    }
                }

                if !state.keywords.isEmpty {
                    Section("已屏蔽关键词 (\(state.keywords.count))") {
                        ForEach(state.keywords, id: \.self) { keyword in
                            Text(keyword)
                                .swipeActions(edge: .trailing) {
                                    Button(role: .destructive) {
                                        Task { try? await viewModel?.removeKeyword(keyword) }
                                    } label: {
                                        Label("删除", systemImage: "trash")
                                    }
                                }
                        }
                    }
                }
            }
            .listStyle(.insetGrouped)
            .navigationTitle("评论过滤")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .confirmationAction) {
                    Button("完成") { showFilterSheet = false }
                }
            }
        }
    }

    @MainActor
    private static let commentDateFormatter: DateFormatter = {
        let formatter = DateFormatter()
        formatter.calendar = Calendar(identifier: .gregorian)
        formatter.locale = Locale(identifier: "en_US_POSIX")
        formatter.timeZone = .autoupdatingCurrent
        formatter.dateFormat = "yyyy-MM-dd HH:mm"
        return formatter
    }()

    private func displayTime(for comment: ComicComment) -> String? {
        if let createdAt = comment.createdAt {
            return Self.commentDateFormatter.string(from: createdAt)
        }
        if let timeText = comment.timeText?.trimmingCharacters(in: .whitespacesAndNewlines),
            !timeText.isEmpty
        {
            return timeText
        }
        return nil
    }

    private func runViewModel() async {
        let vm: CommentsViewModel
        if let existing = viewModel {
            vm = existing
        } else {
            let created = CommentsViewModel(
                identity: identity,
                commentId: commentId,
                comicRepository: container.comicRepository,
                filterPreferences: CommentFilterPreferences(store: container.preferencesStore)
            )
            viewModel = created
            vm = created
        }
        let stream = await vm.stateStream()
        let observer = Task {
            for await snapshot in stream {
                if state != snapshot {
                    state = snapshot
                }
            }
        }
        defer { observer.cancel() }
        let alreadyLoaded = await vm.state.hasLoaded
        if !alreadyLoaded {
            await vm.refresh()
        } else {
            await vm.reloadKeywords()
        }
        await observer.value
    }
}
