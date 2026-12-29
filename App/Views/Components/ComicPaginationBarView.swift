import OhoCore
import SwiftUI

// MARK: - Pagination Bar

extension PaginationCursorState {
    /// Matches original `oho`: hide pagination bar while loading or when there is only a single page.
    var shouldShowPaginationBar: Bool {
        if isLoading { return false }
        if pagination == "cursor" {
            return prevCursor != nil || nextCursor != nil || seek != nil || page > 1
        }
        if let totalPages {
            return totalPages > 1
        }
        return page > 1 || hasMore
    }
}

/// Distributes available horizontal width proportionally across children (e.g. `3 : 4 : 3`).
private struct ProportionalHStackLayout: Layout {
    let weights: [CGFloat]
    var spacing: CGFloat = 14

    func sizeThatFits(proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) -> CGSize {
        let totalSpacing = spacing * CGFloat(max(0, subviews.count - 1))
        let maxHeight = subviews.map { $0.sizeThatFits(.unspecified).height }.max() ?? 44
        let width = proposal.width ?? (subviews.map { $0.sizeThatFits(.unspecified).width }.reduce(0, +) + totalSpacing)
        return CGSize(width: width, height: maxHeight)
    }

    func placeSubviews(in bounds: CGRect, proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) {
        guard !subviews.isEmpty else { return }
        let totalSpacing = spacing * CGFloat(max(0, subviews.count - 1))
        let availableWidth = max(0, bounds.width - totalSpacing)
        let effectiveWeights = subviews.indices.map { idx in
            idx < weights.count ? max(0.01, weights[idx]) : 1
        }
        let weightSum = effectiveWeights.reduce(0, +)
        var x = bounds.minX
        for (idx, subview) in subviews.enumerated() {
            let childWidth = availableWidth * (effectiveWeights[idx] / weightSum)
            subview.place(
                at: CGPoint(x: x, y: bounds.midY),
                anchor: .leading,
                proposal: ProposedViewSize(width: childWidth, height: bounds.height)
            )
            x += childWidth + spacing
        }
    }
}

/// Parses a user-entered 1-based page number, normalizing whitespace and full-width digits.
private func parseJumpPageNumber(_ raw: String) -> Int? {
    let normalized = (raw.applyingTransform(.fullwidthToHalfwidth, reverse: false) ?? raw)
        .trimmingCharacters(in: .whitespacesAndNewlines)
    guard let page = Int(normalized), page >= 1 else {
        return nil
    }
    return page
}

/// Prev / Page-jump or Cursor-seek trigger / Next pagination bar matching original `oho` style.
struct ComicPaginationBarView: View {
    let pagination: PaginationCursorState
    let onPrevious: () -> Void
    let onNext: () -> Void
    var onJumpPage: ((Int) -> Void)? = nil
    var onRequestJump: (() -> Void)? = nil
    var onSeek: (() -> Void)? = nil

    @State private var showJumpAlert = false
    @State private var jumpText = ""

    init(
        pagination: PaginationCursorState,
        onPrevious: @escaping () -> Void,
        onNext: @escaping () -> Void,
        onJumpPage: ((Int) -> Void)? = nil,
        onRequestJump: (() -> Void)? = nil,
        onSeek: (() -> Void)? = nil
    ) {
        self.pagination = pagination
        self.onPrevious = onPrevious
        self.onNext = onNext
        self.onJumpPage = onJumpPage
        self.onRequestJump = onRequestJump
        self.onSeek = onSeek
    }

    init(
        state: PaginationCursorState,
        onPrevious: @escaping () -> Void,
        onNext: @escaping () -> Void,
        onJumpToPage: ((Int) -> Void)? = nil,
        onRequestJump: (() -> Void)? = nil,
        onOpenSeek: (() -> Void)? = nil
    ) {
        self.pagination = state
        self.onPrevious = onPrevious
        self.onNext = onNext
        self.onJumpPage = onJumpToPage
        self.onRequestJump = onRequestJump
        self.onSeek = onOpenSeek
    }

    private var isCursorMode: Bool {
        pagination.pagination == "cursor"
    }

    private var canGoPrevious: Bool {
        guard !pagination.isLoading else { return false }
        return isCursorMode ? pagination.prevCursor != nil : pagination.page > 1
    }

    private var canGoNext: Bool {
        guard !pagination.isLoading else { return false }
        return isCursorMode ? pagination.nextCursor != nil : pagination.hasMore
    }

    private var canTapCenter: Bool {
        if pagination.isLoading { return false }
        if isCursorMode {
            return pagination.seek != nil && onSeek != nil
        }
        return onRequestJump != nil || onJumpPage != nil
    }

    var body: some View {
        ProportionalHStackLayout(weights: [3, 4, 3], spacing: 14) {
            Button(action: onPrevious) {
                Text("上一页")
                    .font(.subheadline.weight(.medium))
                    .lineLimit(1)
                    .frame(maxWidth: .infinity)
                    .frame(height: 44)
                    .foregroundStyle(canGoPrevious ? Color.white : Color(.tertiaryLabel))
                    .background(
                        Capsule()
                            .fill(canGoPrevious ? AnyShapeStyle(TintShapeStyle.tint) : AnyShapeStyle(Color(.secondarySystemFill)))
                    )
            }
            .buttonStyle(.plain)
            .disabled(!canGoPrevious)

            Button {
                if isCursorMode {
                    onSeek?()
                } else if let onRequestJump {
                    onRequestJump()
                } else if onJumpPage != nil {
                    jumpText = "\(pagination.page)"
                    showJumpAlert = true
                }
            } label: {
                Text(centerLabel)
                    .font(.subheadline.weight(.medium).monospacedDigit())
                    .lineLimit(1)
                    .minimumScaleFactor(0.8)
                    .frame(maxWidth: .infinity)
                    .frame(height: 44)
                    .foregroundStyle(Color.primary)
                    .background(
                        RoundedRectangle(cornerRadius: 12, style: .continuous)
                            .fill(Color(.secondarySystemFill))
                    )
            }
            .buttonStyle(.plain)
            .disabled(!canTapCenter)

            Button(action: onNext) {
                Text("下一页")
                    .font(.subheadline.weight(.medium))
                    .lineLimit(1)
                    .frame(maxWidth: .infinity)
                    .frame(height: 44)
                    .foregroundStyle(canGoNext ? Color.white : Color(.tertiaryLabel))
                    .background(
                        Capsule()
                            .fill(canGoNext ? AnyShapeStyle(TintShapeStyle.tint) : AnyShapeStyle(Color(.secondarySystemFill)))
                    )
            }
            .buttonStyle(.plain)
            .disabled(!canGoNext)
        }
        .padding(.horizontal, 16)
        .padding(.vertical, 8)
        .alert("跳转到指定页", isPresented: $showJumpAlert) {
            TextField("目标页数", text: $jumpText)
                .keyboardType(.numberPad)
            Button("取消", role: .cancel) {}
            Button("跳转") {
                if let page = parseJumpPageNumber(jumpText) {
                    onJumpPage?(page)
                }
            }
        } message: {
            if let total = pagination.totalPages {
                Text("共\(total)页")
            } else {
                Text("请输入目标页数")
            }
        }
    }

    private var centerLabel: String {
        if isCursorMode && pagination.seek != nil {
            return "跳转"
        }
        if let total = pagination.totalPages {
            return "第\(pagination.page)/\(total)页"
        }
        return "第\(pagination.page)页"
    }
}

/// Tracks scroll direction (hide floating bar on scroll down, show on scroll up) and overlays a floating
/// `ComicPaginationBarView` only when the inline bottom bar is off-screen.
/// Also hosts the page-jump alert on the stable container view so keyboard/scroll changes never unmount it.
struct SmartFloatingPaginationModifier: ViewModifier {
    let pagination: PaginationCursorState
    let isInlineBarVisible: Bool
    let isJumpPresented: Binding<Bool>?
    let onPrevious: () -> Void
    let onNext: () -> Void
    var onJumpPage: ((Int) -> Void)? = nil
    var onSeek: (() -> Void)? = nil

    @State private var isFloatingAllowed = true
    @State private var lastScrollY: CGFloat = 0
    @State private var fallbackJumpPresented = false
    @State private var jumpText = ""

    private var jumpPresentedBinding: Binding<Bool> {
        isJumpPresented ?? $fallbackJumpPresented
    }

    private var isJumpAlertOpen: Bool {
        jumpPresentedBinding.wrappedValue
    }

    private var showFloating: Bool {
        pagination.shouldShowPaginationBar && !isInlineBarVisible && isFloatingAllowed
    }

    func body(content: Content) -> some View {
        trackedContent(content)
            .onChange(of: pagination.page) { _, _ in
                isFloatingAllowed = true
            }
            .onChange(of: isJumpAlertOpen) { _, presented in
                if presented {
                    jumpText = "\(pagination.page)"
                }
            }
            .alert("跳转到指定页", isPresented: jumpPresentedBinding) {
                TextField("目标页数", text: $jumpText)
                    .keyboardType(.numberPad)
                Button("取消", role: .cancel) {}
                Button("跳转") {
                    if let page = parseJumpPageNumber(jumpText) {
                        onJumpPage?(page)
                    }
                }
            } message: {
                if let total = pagination.totalPages {
                    Text("共\(total)页")
                } else {
                    Text("请输入目标页数")
                }
            }
            .overlay(alignment: .bottom) {
                if showFloating {
                    ComicPaginationBarView(
                        pagination: pagination,
                        onPrevious: onPrevious,
                        onNext: onNext,
                        onJumpPage: onJumpPage,
                        onRequestJump: onJumpPage != nil ? { jumpPresentedBinding.wrappedValue = true } : nil,
                        onSeek: onSeek
                    )
                    .background(.ultraThinMaterial)
                    .transition(.move(edge: .bottom).combined(with: .opacity))
                } else if pagination.isLoading {
                    HStack(spacing: 8) {
                        ProgressView()
                            .controlSize(.small)
                        Text("加载中...")
                            .font(.caption)
                            .foregroundStyle(.secondary)
                    }
                    .padding(.horizontal, 14)
                    .padding(.vertical, 8)
                    .background(.ultraThinMaterial, in: Capsule())
                    .padding(.bottom, 12)
                    .transition(.opacity)
                }
            }
            .animation(.easeInOut(duration: 0.2), value: showFloating)
    }

    @ViewBuilder
    private func trackedContent(_ content: Content) -> some View {
        if #available(iOS 18.0, *) {
            content.onScrollGeometryChange(for: CGFloat.self) { geo in
                geo.contentOffset.y
            } action: { oldY, newY in
                guard !isJumpAlertOpen else { return }
                let delta = newY - oldY
                if delta > 8 && newY > 12 {
                    if isFloatingAllowed {
                        isFloatingAllowed = false
                    }
                } else if delta < -8 {
                    if !isFloatingAllowed {
                        isFloatingAllowed = true
                    }
                }
                lastScrollY = newY
            }
        } else {
            content.simultaneousGesture(
                DragGesture(minimumDistance: 10)
                    .onChanged { value in
                        guard !isJumpAlertOpen else { return }
                        if value.translation.height < -14 {
                            if isFloatingAllowed {
                                isFloatingAllowed = false
                            }
                        } else if value.translation.height > 14 {
                            if !isFloatingAllowed {
                                isFloatingAllowed = true
                            }
                        }
                    }
            )
        }
    }
}

extension View {
    func smartFloatingPagination(
        pagination: PaginationCursorState,
        isInlineBarVisible: Bool,
        isJumpPresented: Binding<Bool>? = nil,
        onPrevious: @escaping () -> Void,
        onNext: @escaping () -> Void,
        onJumpPage: ((Int) -> Void)? = nil,
        onSeek: (() -> Void)? = nil
    ) -> some View {
        modifier(
            SmartFloatingPaginationModifier(
                pagination: pagination,
                isInlineBarVisible: isInlineBarVisible,
                isJumpPresented: isJumpPresented,
                onPrevious: onPrevious,
                onNext: onNext,
                onJumpPage: onJumpPage,
                onSeek: onSeek
            )
        )
    }
}
