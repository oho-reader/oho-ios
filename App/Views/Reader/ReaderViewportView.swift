import Combine
import OhoCore
import SwiftUI
import UIKit

/// Native UIKit reader viewport implementing 1:1 parity with Flutter's
/// `ReaderViewport`, `ReaderZoomView`, `ReaderChapterEdges`, and `ReaderPageImage`.
public struct ReaderViewportView: UIViewControllerRepresentable {
    public let cache: ChapterImageCache
    public let mode: ReadingMode
    public let pageIndex: Int
    public let pageOffset: Double
    public let seekNonce: Int
    public let tapToTurn: Bool
    public let doubleTapZoom: Bool
    public let longPressZoom: Bool
    public let controlsVisible: Bool
    public let switchingChapter: Bool
    public let canSwitchAdjacent: Bool
    public let hasPreviousChapter: Bool?
    public let hasNextChapter: Bool?
    public let previousChapterTitle: String?
    public let nextChapterTitle: String?

    public let onPageChanged: (Int) -> Void
    public let onPositionChanged: (ReadingPosition) -> Void
    public let onVisiblePagesChanged: ([Int]) -> Void
    public let onToggleControls: () -> Void
    public let onPreviousChapter: () -> Void
    public let onNextChapter: () -> Void
    public let onEdgeButtonChanged: (Int, Bool) -> Void  // (direction: -1/0/1, isZoomed)

    public func makeUIViewController(context: Context) -> ReaderViewportController {
        let controller = ReaderViewportController(cache: cache, mode: mode, initialPage: pageIndex, initialOffset: pageOffset)
        applyProps(to: controller, isInitial: true)
        return controller
    }

    public func updateUIViewController(_ controller: ReaderViewportController, context: Context) {
        applyProps(to: controller, isInitial: false)
    }

    private func applyProps(to controller: ReaderViewportController, isInitial: Bool) {
        controller.tapToTurn = tapToTurn
        controller.doubleTapZoom = doubleTapZoom
        controller.longPressZoom = longPressZoom
        controller.controlsVisible = controlsVisible
        controller.switchingChapter = switchingChapter
        controller.canSwitchAdjacent = canSwitchAdjacent
        controller.hasPreviousChapter = hasPreviousChapter
        controller.hasNextChapter = hasNextChapter
        controller.previousChapterTitle = previousChapterTitle
        controller.nextChapterTitle = nextChapterTitle

        controller.onPageChanged = onPageChanged
        controller.onPositionChanged = onPositionChanged
        controller.onVisiblePagesChanged = onVisiblePagesChanged
        controller.onToggleControls = onToggleControls
        controller.onPreviousChapter = onPreviousChapter
        controller.onNextChapter = onNextChapter
        controller.onEdgeButtonChanged = onEdgeButtonChanged

        controller.syncGestureStates()

        if !isInitial {
            controller.updateConfiguration(
                cache: cache,
                mode: mode,
                externalPageIndex: pageIndex,
                externalPageOffset: pageOffset,
                seekNonce: seekNonce
            )
        }
    }
}

// MARK: - ReaderViewportController

@MainActor
public final class ReaderViewportController: UIViewController {
    private static let zoomScaleTarget: CGFloat = 2.5
    private static let maxZoomScale: CGFloat = 4.0
    private static let chapterPullThreshold: CGFloat = 80.0
    private static let temporaryZoomAnimationDuration: TimeInterval = 0.22

    fileprivate var tapToTurn = false
    fileprivate var doubleTapZoom = true
    fileprivate var longPressZoom = false
    fileprivate var controlsVisible = true
    fileprivate var switchingChapter = false
    fileprivate var canSwitchAdjacent = false
    fileprivate var hasPreviousChapter: Bool?
    fileprivate var hasNextChapter: Bool?
    fileprivate var previousChapterTitle: String?
    fileprivate var nextChapterTitle: String?

    fileprivate var onPageChanged: ((Int) -> Void)?
    fileprivate var onPositionChanged: ((ReadingPosition) -> Void)?
    fileprivate var onVisiblePagesChanged: (([Int]) -> Void)?
    fileprivate var onToggleControls: (() -> Void)?
    fileprivate var onPreviousChapter: (() -> Void)?
    fileprivate var onNextChapter: (() -> Void)?
    fileprivate var onEdgeButtonChanged: ((Int, Bool) -> Void)?

    private var cache: ChapterImageCache
    private var mode: ReadingMode
    private var currentIndex: Int
    private var pendingOffset: Double
    private var lastSeekNonce: Int = 0
    private var didInitialPosition = false
    private var lastLayoutSize: CGSize = .zero

    // Zoom & temporary long-press zoom state
    private var isZoomed = false
    private var isTemporaryZoom = false
    private var beforeTemporaryZoomScale: CGFloat = 1.0
    private var beforeTemporaryZoomOffset: CGPoint = .zero
    private var beforeTemporaryListOffset: CGPoint = .zero
    private var lastLongPressPoint: CGPoint = .zero

    // Continuous visible & edge state
    private var lastVisiblePages: [Int] = []
    private var cachedAspectRatios: [Int: CGFloat] = [:]
    private var isConfiguringCell = false
    private var atStart = false
    private var atEnd = false
    private var pageDirection = 0
    private var selectedEdgeDirection = 0
    private var activePullDirection = 0
    private var activePullDistance: CGFloat = 0

    // Views & gestures
    private let zoomScrollView = UIScrollView()
    private let zoomContainerView = UIView()
    private var collectionView: UICollectionView!
    private let flowLayout = UICollectionViewFlowLayout()

    private let edgeOverlayView = UIView()
    private let edgeMessageLabel = UILabel()
    private let edgeTitleLabel = UILabel()

    private var singleTapGesture: UITapGestureRecognizer!
    private var doubleTapGesture: UITapGestureRecognizer!
    private var longPressGesture: UILongPressGestureRecognizer!

    public init(cache: ChapterImageCache, mode: ReadingMode, initialPage: Int, initialOffset: Double) {
        self.cache = cache
        self.mode = mode
        self.currentIndex = max(0, min(initialPage, max(0, cache.pageCount - 1)))
        self.pendingOffset = mode == .continuous ? max(0, min(initialOffset, 1)) : 0
        super.init(nibName: nil, bundle: nil)
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) {
        fatalError("init(coder:) has not been implemented")
    }

    public override func viewDidLoad() {
        super.viewDidLoad()
        view.backgroundColor = .black

        setupZoomScrollView()
        setupCollectionView()
        setupEdgeOverlay()
        setupGestures()
    }

    public override func viewDidAppear(_ animated: Bool) {
        super.viewDidAppear(animated)
        linkInteractivePopGestureIfNeeded()
    }

    public override func didMove(toParent parent: UIViewController?) {
        super.didMove(toParent: parent)
        if parent != nil {
            linkInteractivePopGestureIfNeeded()
        }
    }

    private func linkInteractivePopGestureIfNeeded() {
        var current: UIViewController? = self
        var popGesture: UIGestureRecognizer?
        while let vc = current {
            if let gesture = vc.navigationController?.interactivePopGestureRecognizer {
                popGesture = gesture
                break
            }
            if let nav = vc as? UINavigationController,
                let gesture = nav.interactivePopGestureRecognizer
            {
                popGesture = gesture
                break
            }
            current = vc.parent
        }
        guard let popGesture else { return }
        collectionView.panGestureRecognizer.require(toFail: popGesture)
        zoomScrollView.panGestureRecognizer.require(toFail: popGesture)
    }

    public override func viewDidLayoutSubviews() {
        super.viewDidLayoutSubviews()
        let size = view.bounds.size
        guard size.width > 0, size.height > 0 else { return }

        if size != lastLayoutSize {
            lastLayoutSize = size
            resetZoom(animated: false)
            zoomScrollView.frame = view.bounds
            zoomScrollView.contentSize = size
            zoomContainerView.frame = CGRect(origin: .zero, size: size)
            collectionView.frame = CGRect(origin: .zero, size: size)
            flowLayout.invalidateLayout()

            if !didInitialPosition {
                didInitialPosition = true
                jumpToLogicalPage(currentIndex, animated: false)
                reportInitialOrScrollState()
            } else {
                jumpToLogicalPage(currentIndex, animated: false)
            }
        }
    }

    // MARK: - Setup

    private func setupZoomScrollView() {
        zoomScrollView.backgroundColor = .black
        zoomScrollView.delegate = self
        zoomScrollView.minimumZoomScale = 1.0
        zoomScrollView.maximumZoomScale = Self.maxZoomScale
        zoomScrollView.bouncesZoom = true
        zoomScrollView.showsHorizontalScrollIndicator = false
        zoomScrollView.showsVerticalScrollIndicator = false
        zoomScrollView.contentInsetAdjustmentBehavior = .never
        view.addSubview(zoomScrollView)

        zoomContainerView.backgroundColor = .black
        zoomScrollView.addSubview(zoomContainerView)
    }

    private func setupCollectionView() {
        flowLayout.minimumLineSpacing = 0
        flowLayout.minimumInteritemSpacing = 0
        configureLayoutDirection()

        collectionView = UICollectionView(frame: .zero, collectionViewLayout: flowLayout)
        collectionView.backgroundColor = .black
        collectionView.dataSource = self
        collectionView.prefetchDataSource = self
        collectionView.delegate = self
        collectionView.showsVerticalScrollIndicator = false
        collectionView.showsHorizontalScrollIndicator = false
        collectionView.contentInsetAdjustmentBehavior = .never
        collectionView.isPrefetchingEnabled = true
        collectionView.register(ReaderPageCollectionCell.self, forCellWithReuseIdentifier: ReaderPageCollectionCell.reuseID)
        configureScrollBehavior()
        zoomContainerView.addSubview(collectionView)
    }

    private func setupEdgeOverlay() {
        edgeOverlayView.isUserInteractionEnabled = false
        edgeOverlayView.isHidden = true
        edgeOverlayView.backgroundColor = .clear

        let stack = UIStackView(arrangedSubviews: [edgeMessageLabel, edgeTitleLabel])
        stack.axis = .vertical
        stack.alignment = .center
        stack.spacing = 4
        stack.translatesAutoresizingMaskIntoConstraints = false

        edgeMessageLabel.textColor = .white
        edgeMessageLabel.font = .preferredFont(forTextStyle: .subheadline)
        edgeMessageLabel.textAlignment = .center

        edgeTitleLabel.textColor = UIColor.white.withAlphaComponent(0.7)
        edgeTitleLabel.font = .preferredFont(forTextStyle: .caption1)
        edgeTitleLabel.textAlignment = .center
        edgeTitleLabel.numberOfLines = 2

        edgeOverlayView.addSubview(stack)
        NSLayoutConstraint.activate([
            stack.centerXAnchor.constraint(equalTo: edgeOverlayView.centerXAnchor),
            stack.centerYAnchor.constraint(equalTo: edgeOverlayView.centerYAnchor),
            stack.leadingAnchor.constraint(greaterThanOrEqualTo: edgeOverlayView.leadingAnchor, constant: 12),
            stack.trailingAnchor.constraint(lessThanOrEqualTo: edgeOverlayView.trailingAnchor, constant: -12),
        ])
        view.addSubview(edgeOverlayView)
    }

    private func setupGestures() {
        doubleTapGesture = UITapGestureRecognizer(target: self, action: #selector(handleDoubleTap(_:)))
        doubleTapGesture.numberOfTapsRequired = 2
        doubleTapGesture.delegate = self

        singleTapGesture = UITapGestureRecognizer(target: self, action: #selector(handleSingleTap(_:)))
        singleTapGesture.numberOfTapsRequired = 1
        singleTapGesture.delegate = self

        longPressGesture = UILongPressGestureRecognizer(target: self, action: #selector(handleLongPress(_:)))
        longPressGesture.minimumPressDuration = 0.35
        longPressGesture.delegate = self

        zoomScrollView.addGestureRecognizer(doubleTapGesture)
        zoomScrollView.addGestureRecognizer(singleTapGesture)
        zoomScrollView.addGestureRecognizer(longPressGesture)
        syncGestureStates()
    }

    fileprivate func syncGestureStates() {
        guard singleTapGesture != nil else { return }
        doubleTapGesture.isEnabled = doubleTapZoom
        longPressGesture.isEnabled = longPressZoom && pendingOffset <= 0
        if !longPressZoom && isTemporaryZoom {
            endTemporaryZoom(animated: false)
        }
        if doubleTapZoom {
            singleTapGesture.require(toFail: doubleTapGesture)
        }
        emitEdgeButtonState()
    }

    private func configureLayoutDirection() {
        flowLayout.scrollDirection = mode == .continuous ? .vertical : .horizontal
    }

    private func configureScrollBehavior() {
        let isContinuous = mode == .continuous
        collectionView.isPagingEnabled = !isContinuous
        collectionView.alwaysBounceVertical = isContinuous
        collectionView.alwaysBounceHorizontal = !isContinuous
    }

    // MARK: - External Updates

    fileprivate func updateConfiguration(
        cache newCache: ChapterImageCache,
        mode newMode: ReadingMode,
        externalPageIndex: Int,
        externalPageOffset: Double,
        seekNonce: Int
    ) {
        let cacheChanged = newCache !== cache
        let modeChanged = newMode != mode

        if cacheChanged || modeChanged {
            cache = newCache
            mode = newMode
            currentIndex = max(0, min(externalPageIndex, max(0, cache.pageCount - 1)))
            pendingOffset = newMode == .continuous ? max(0, min(externalPageOffset, 1)) : 0
            lastSeekNonce = seekNonce
            if cacheChanged {
                cachedAspectRatios.removeAll()
            }
            lastVisiblePages = []
            atStart = false
            atEnd = false
            pageDirection = 0
            selectedEdgeDirection = 0
            activePullDirection = 0
            activePullDistance = 0
            hideEdgeOverlay()

            resetZoom(animated: false)
            configureLayoutDirection()
            configureScrollBehavior()
            collectionView.reloadData()
            collectionView.layoutIfNeeded()
            jumpToLogicalPage(currentIndex, animated: false)
            reportInitialOrScrollState()
            emitEdgeButtonState()
            return
        }

        if seekNonce != lastSeekNonce {
            lastSeekNonce = seekNonce
            let clamped = max(0, min(externalPageIndex, max(0, cache.pageCount - 1)))
            currentIndex = clamped
            pendingOffset = 0
            if isZoomed {
                resetZoom(animated: false)
            }
            jumpToLogicalPage(clamped, animated: false)
            reportPosition()
            return
        }
    }

    // MARK: - Index Mapping & Jumping

    private func displayIndex(forLogical logical: Int) -> Int {
        guard mode == .rightToLeft, cache.pageCount > 0 else { return logical }
        return (cache.pageCount - 1) - logical
    }

    private func logicalIndex(forDisplay display: Int) -> Int {
        guard mode == .rightToLeft, cache.pageCount > 0 else { return display }
        return (cache.pageCount - 1) - display
    }

    private func jumpToLogicalPage(_ logical: Int, animated: Bool) {
        guard cache.pageCount > 0, lastLayoutSize.width > 0, lastLayoutSize.height > 0 else { return }
        let clamped = max(0, min(logical, cache.pageCount - 1))
        let display = displayIndex(forLogical: clamped)
        let indexPath = IndexPath(item: display, section: 0)
        if mode == .continuous {
            collectionView.scrollToItem(at: indexPath, at: .top, animated: animated)
        } else {
            let targetX = CGFloat(display) * lastLayoutSize.width
            collectionView.setContentOffset(CGPoint(x: targetX, y: 0), animated: animated)
        }
    }

    private func reportInitialOrScrollState() {
        if mode == .continuous {
            handleContinuousScroll()
        } else {
            atStart = currentIndex == 0
            atEnd = currentIndex == max(0, cache.pageCount - 1)
            reportPosition()
        }
    }

    // MARK: - Zoom & Gestures

    private func resetZoom(animated: Bool) {
        if isTemporaryZoom {
            isTemporaryZoom = false
        }
        if zoomScrollView.zoomScale != 1.0 {
            zoomScrollView.setZoomScale(1.0, animated: animated)
        }
        zoomScrollView.contentOffset = .zero
        updateZoomLockState()
    }

    private func updateZoomLockState() {
        let zoomed = zoomScrollView.zoomScale > 1.01
        let locked = zoomed || isTemporaryZoom
        if isZoomed != locked {
            isZoomed = locked
            collectionView.isScrollEnabled = !locked
            emitEdgeButtonState()
        }
    }

    @objc private func handleSingleTap(_ gesture: UITapGestureRecognizer) {
        guard !isTemporaryZoom else { return }
        let location = gesture.location(in: view)
        let width = max(1, view.bounds.width)
        let height = max(1, view.bounds.height)
        let isContinuous = mode == .continuous
        let fraction = isContinuous ? (location.y / height) : (location.x / width)

        if !tapToTurn || isZoomed || (fraction >= 1.0 / 3.0 && fraction <= 2.0 / 3.0) {
            onToggleControls?()
            return
        }
        guard pendingOffset <= 0, !switchingChapter else { return }

        let farSide = fraction > 2.0 / 3.0
        let goNext = mode == .rightToLeft ? !farSide : farSide

        if isContinuous {
            let maxY = max(0, collectionView.contentSize.height - collectionView.bounds.height)
            let targetY = min(max(collectionView.contentOffset.y + (goNext ? height : -height), 0), maxY)
            guard abs(targetY - collectionView.contentOffset.y) > 0.5 else { return }
            UIView.animate(withDuration: 0.18, delay: 0, options: [.curveEaseOut]) {
                self.collectionView.contentOffset = CGPoint(x: 0, y: targetY)
            } completion: { _ in
                self.handleContinuousScroll()
            }
            return
        }

        let target = max(0, min(currentIndex + (goNext ? 1 : -1), max(0, cache.pageCount - 1)))
        guard target != currentIndex else { return }
        reportPageChange(target)
        jumpToLogicalPage(target, animated: false)
    }

    @objc private func handleDoubleTap(_ gesture: UITapGestureRecognizer) {
        guard doubleTapZoom, !isTemporaryZoom else { return }
        if zoomScrollView.zoomScale > 1.01 {
            zoomScrollView.setZoomScale(1.0, animated: true)
        } else {
            let point = gesture.location(in: zoomContainerView)
            let scale = Self.zoomScaleTarget
            let w = zoomScrollView.bounds.width / scale
            let h = zoomScrollView.bounds.height / scale
            let rect = CGRect(x: point.x - w / 2, y: point.y - h / 2, width: w, height: h)
            zoomScrollView.zoom(to: rect, animated: true)
        }
    }

    @objc private func handleLongPress(_ gesture: UILongPressGestureRecognizer) {
        guard longPressZoom else { return }
        switch gesture.state {
        case .began:
            guard zoomScrollView.zoomScale <= 1.01, pendingOffset <= 0 else { return }
            isTemporaryZoom = true
            beforeTemporaryZoomScale = zoomScrollView.zoomScale
            beforeTemporaryZoomOffset = zoomScrollView.contentOffset
            beforeTemporaryListOffset = collectionView.contentOffset
            lastLongPressPoint = gesture.location(in: view)
            updateZoomLockState()

            let point = gesture.location(in: zoomContainerView)
            let scale = Self.zoomScaleTarget
            let w = zoomScrollView.bounds.width / scale
            let h = zoomScrollView.bounds.height / scale
            let rect = CGRect(x: point.x - w / 2, y: point.y - h / 2, width: w, height: h)
            UIView.animate(
                withDuration: Self.temporaryZoomAnimationDuration,
                delay: 0,
                options: [.curveEaseOut, .beginFromCurrentState, .allowUserInteraction]
            ) {
                self.zoomScrollView.zoom(to: rect, animated: false)
            }

        case .changed:
            guard isTemporaryZoom else { return }
            let currentPoint = gesture.location(in: view)
            let dx = currentPoint.x - lastLongPressPoint.x
            let dy = currentPoint.y - lastLongPressPoint.y
            lastLongPressPoint = currentPoint

            let maxOffsetX = max(0, zoomScrollView.contentSize.width - zoomScrollView.bounds.width)
            let maxOffsetY = max(0, zoomScrollView.contentSize.height - zoomScrollView.bounds.height)
            let rawX = zoomScrollView.contentOffset.x - dx
            let rawY = zoomScrollView.contentOffset.y - dy
            let clampedX = min(max(rawX, 0), maxOffsetX)
            let clampedY = min(max(rawY, 0), maxOffsetY)
            zoomScrollView.contentOffset = CGPoint(x: clampedX, y: clampedY)

            // Match Flutter: overflow vertical pan scrolls the underlying continuous list.
            if mode == .continuous {
                let overflowY = rawY - clampedY
                if abs(overflowY) > 0.01 {
                    let maxListY = max(0, collectionView.contentSize.height - collectionView.bounds.height)
                    let nextListY = min(
                        max(collectionView.contentOffset.y + overflowY / Self.zoomScaleTarget, 0),
                        maxListY
                    )
                    collectionView.contentOffset = CGPoint(x: 0, y: nextListY)
                }
            }

        case .ended, .cancelled, .failed:
            endTemporaryZoom(animated: true)

        default:
            break
        }
    }

    private func endTemporaryZoom(animated: Bool = true) {
        guard isTemporaryZoom else { return }
        isTemporaryZoom = false
        let targetScale = beforeTemporaryZoomScale
        let targetZoomOffset = beforeTemporaryZoomOffset
        let targetListOffset = beforeTemporaryListOffset
        let isContinuous = mode == .continuous

        if animated {
            UIView.animate(
                withDuration: Self.temporaryZoomAnimationDuration,
                delay: 0,
                options: [.curveEaseOut, .beginFromCurrentState, .allowUserInteraction]
            ) {
                self.zoomScrollView.setZoomScale(targetScale, animated: false)
                self.zoomScrollView.contentOffset = targetZoomOffset
                if isContinuous {
                    self.collectionView.contentOffset = targetListOffset
                }
            } completion: { _ in
                guard !self.isTemporaryZoom else { return }
                self.updateZoomLockState()
                if isContinuous {
                    self.handleContinuousScroll()
                }
            }
            updateZoomLockState()
        } else {
            zoomScrollView.setZoomScale(targetScale, animated: false)
            zoomScrollView.contentOffset = targetZoomOffset
            if isContinuous {
                collectionView.contentOffset = targetListOffset
            }
            updateZoomLockState()
            if isContinuous {
                handleContinuousScroll()
            }
        }
    }

    // MARK: - Page & Position Reporting

    private func reportPageChange(_ logical: Int) {
        guard logical != currentIndex, logical >= 0, logical < cache.pageCount else { return }
        pageDirection = logical > currentIndex ? 1 : -1
        currentIndex = logical
        onPageChanged?(logical)
        if mode != .continuous {
            atStart = currentIndex == 0
            atEnd = currentIndex == max(0, cache.pageCount - 1)
            updateSelectedEdge()
            reportPosition()
        }
    }

    private func reportPosition() {
        guard pendingOffset <= 0, !isTemporaryZoom, cache.pageCount > 0 else { return }
        let imageLoaded = cache[currentIndex].image != nil
        var offset: Double = 0
        var completed = imageLoaded && currentIndex == cache.pageCount - 1

        if mode == .continuous {
            let edges = currentContinuousEdges()
            guard let currentEdge = edges.first(where: { $0.index == currentIndex }) else {
                if !imageLoaded {
                    onPositionChanged?(ReadingPosition(pageIndex: currentIndex))
                }
                return
            }
            let extent = currentEdge.trailing - currentEdge.leading
            if imageLoaded && extent > 0 {
                offset = min(max(-currentEdge.leading / extent, 0), 1)
            }
            completed = edges.contains {
                $0.index == cache.pageCount - 1
                    && $0.leading < 1
                    && $0.trailing > 0
                    && $0.trailing <= 1.001
                    && cache[$0.index].image != nil
            }
        }

        onPositionChanged?(
            ReadingPosition(pageIndex: currentIndex, pageOffset: offset, completed: completed)
        )
    }

    private func currentContinuousEdges() -> [VisiblePageEdge] {
        let viewportHeight = Double(max(1, collectionView.bounds.height))
        let offsetY = Double(collectionView.contentOffset.y)
        var edges: [VisiblePageEdge] = []
        for indexPath in collectionView.indexPathsForVisibleItems {
            guard let attrs = collectionView.layoutAttributesForItem(at: indexPath) else { continue }
            let leading = (Double(attrs.frame.minY) - offsetY) / viewportHeight
            let trailing = (Double(attrs.frame.maxY) - offsetY) / viewportHeight
            edges.append(VisiblePageEdge(index: indexPath.item, leading: leading, trailing: trailing))
        }
        edges.sort { $0.index < $1.index }
        return edges
    }

    private func handleContinuousScroll() {
        guard mode == .continuous, !isTemporaryZoom, pendingOffset <= 0, cache.pageCount > 0 else { return }
        let edges = currentContinuousEdges().filter { $0.trailing > 0.001 && $0.leading < 1.0 }
        guard !edges.isEmpty else { return }

        let visibleIndices = edges.map(\.index)
        if visibleIndices != lastVisiblePages {
            lastVisiblePages = visibleIndices
            onVisiblePagesChanged?(visibleIndices)
        }

        let selected = selectReadingPage(edges, pageCount: cache.pageCount)
        let newAtStart = edges.contains { $0.index == 0 && $0.leading >= -0.001 }
        let newAtEnd = edges.contains { $0.index == cache.pageCount - 1 && $0.trailing <= 1.001 }
        if atStart != newAtStart || atEnd != newAtEnd {
            atStart = newAtStart
            atEnd = newAtEnd
            updateSelectedEdge()
        }

        reportPageChange(selected)
        reportPosition()
    }

    private func handlePageDisplayed(logicalIndex: Int, image: UIImage) {
        if isConfiguringCell {
            Task { @MainActor [weak self] in
                guard let self,
                    logicalIndex >= 0,
                    logicalIndex < self.cache.pageCount,
                    self.cache[logicalIndex].image === image
                else {
                    return
                }
                self.handlePageDisplayed(logicalIndex: logicalIndex, image: image)
            }
            return
        }

        let ratio = image.size.width > 0 ? (image.size.height / image.size.width) : 1.3
        let oldRatio = cachedAspectRatios[logicalIndex]
        if mode == .continuous, oldRatio == nil || abs((oldRatio ?? 0) - ratio) > 0.002 {
            let width = max(1, collectionView.bounds.width)
            let oldHeight: CGFloat
            if let oldRatio {
                oldHeight = width * oldRatio
            } else {
                oldHeight = max(1, collectionView.bounds.height) * 0.7
            }
            let newHeight = width * ratio
            cachedAspectRatios[logicalIndex] = ratio

            // Preserve scroll anchor if an item above the viewport changes height.
            let indexPath = IndexPath(item: logicalIndex, section: 0)
            let itemMinY = collectionView.layoutAttributesForItem(at: indexPath)?.frame.minY
            UIView.performWithoutAnimation {
                flowLayout.invalidateLayout()
                collectionView.layoutIfNeeded()
                if let itemMinY, itemMinY < collectionView.contentOffset.y - 1 {
                    let delta = newHeight - oldHeight
                    if abs(delta) > 0.5 {
                        collectionView.contentOffset.y = max(0, collectionView.contentOffset.y + delta)
                    }
                }
            }
        }

        guard !isTemporaryZoom else { return }
        if logicalIndex != currentIndex {
            if mode == .continuous {
                handleContinuousScroll()
            }
            return
        }

        if pendingOffset > 0 && mode == .continuous {
            let width = Double(max(1, collectionView.bounds.width))
            let pixels = pendingOffset * width * Double(ratio)
            pendingOffset = 0
            let indexPath = IndexPath(item: logicalIndex, section: 0)
            if let attrs = collectionView.layoutAttributesForItem(at: indexPath) {
                let maxY = max(0, collectionView.contentSize.height - collectionView.bounds.height)
                let targetY = min(max(attrs.frame.minY + CGFloat(pixels), 0), maxY)
                collectionView.setContentOffset(CGPoint(x: 0, y: targetY), animated: false)
            }
            syncGestureStates()
            handleContinuousScroll()
        } else {
            reportPosition()
        }
    }

    // MARK: - Chapter Edge Overscroll & Floating Button

    private func updateSelectedEdge() {
        let nextSelected: Int
        if pageDirection < 0 && atStart {
            nextSelected = -1
        } else if pageDirection > 0 && atEnd {
            nextSelected = 1
        } else {
            nextSelected = 0
        }
        if selectedEdgeDirection != nextSelected {
            selectedEdgeDirection = nextSelected
            emitEdgeButtonState()
        }
    }

    private func emitEdgeButtonState() {
        let dir: Int
        if !canSwitchAdjacent || controlsVisible || isZoomed || selectedEdgeDirection == 0 {
            dir = 0
        } else if selectedEdgeDirection < 0 && hasPreviousChapter == true {
            dir = -1
        } else if selectedEdgeDirection > 0 && hasNextChapter == true {
            dir = 1
        } else {
            dir = 0
        }
        onEdgeButtonChanged?(dir, isZoomed)
    }

    private func updateOverscrollIndicator() {
        guard canSwitchAdjacent, !isZoomed, !switchingChapter, collectionView.isDragging else {
            if activePullDirection != 0 {
                activePullDirection = 0
                activePullDistance = 0
                hideEdgeOverlay()
            }
            return
        }

        let isContinuous = mode == .continuous
        let pullDir: Int
        let pullAmount: CGFloat

        if isContinuous {
            let y = collectionView.contentOffset.y
            let maxY = max(0, collectionView.contentSize.height - collectionView.bounds.height)
            if y < -1 && atStart {
                pullDir = -1
                pullAmount = -y
            } else if y > maxY + 1 && atEnd {
                pullDir = 1
                pullAmount = y - maxY
            } else {
                pullDir = 0
                pullAmount = 0
            }
        } else {
            let x = collectionView.contentOffset.x
            let maxX = max(0, collectionView.contentSize.width - collectionView.bounds.width)
            if x < -1 {
                // Leading edge in display coordinates
                pullDir = mode == .rightToLeft ? 1 : -1
                pullAmount = -x
            } else if x > maxX + 1 {
                // Trailing edge in display coordinates
                pullDir = mode == .rightToLeft ? -1 : 1
                pullAmount = x - maxX
            } else {
                pullDir = 0
                pullAmount = 0
            }
        }

        activePullDirection = pullDir
        activePullDistance = pullAmount

        guard pullDir != 0, pullAmount > 4 else {
            hideEdgeOverlay()
            return
        }

        let hasChapter = pullDir < 0 ? hasPreviousChapter : hasNextChapter
        let label = pullDir < 0 ? "上一章" : "下一章"
        let title = pullDir < 0 ? previousChapterTitle : nextChapterTitle

        if hasChapter == false {
            edgeMessageLabel.text = pullDir < 0 ? "已是第一章" : "已是最后一章"
            edgeTitleLabel.text = nil
            edgeTitleLabel.isHidden = true
        } else if hasChapter == nil {
            edgeMessageLabel.text = "正在查找\(label)"
            edgeTitleLabel.text = nil
            edgeTitleLabel.isHidden = true
        } else {
            edgeMessageLabel.text = pullAmount >= Self.chapterPullThreshold ? "松开进入\(label)" : "继续拉动进入\(label)"
            edgeTitleLabel.text = title
            edgeTitleLabel.isHidden = (title == nil || title?.isEmpty == true)
        }

        let bounds = view.bounds
        let clampedExtent = min(pullAmount, (isContinuous ? bounds.height : bounds.width) / 2)
        if isContinuous {
            let yPos = pullDir < 0 ? 0 : bounds.height - clampedExtent
            edgeOverlayView.frame = CGRect(x: 0, y: yPos, width: bounds.width, height: clampedExtent)
        } else {
            let isLeftEdge = (pullDir < 0 && mode != .rightToLeft) || (pullDir > 0 && mode == .rightToLeft)
            let xPos = isLeftEdge ? 0 : bounds.width - clampedExtent
            edgeOverlayView.frame = CGRect(x: xPos, y: 0, width: clampedExtent, height: bounds.height)
        }
        edgeOverlayView.isHidden = false
    }

    private func hideEdgeOverlay() {
        edgeOverlayView.isHidden = true
    }
}

// MARK: - UICollectionViewDataSource & DelegateFlowLayout

extension ReaderViewportController: UICollectionViewDataSource, UICollectionViewDelegateFlowLayout,
    UICollectionViewDataSourcePrefetching
{
    public func collectionView(_ collectionView: UICollectionView, prefetchItemsAt indexPaths: [IndexPath]) {
        for indexPath in indexPaths {
            let logical = logicalIndex(forDisplay: indexPath.item)
            cache.load(logical)
        }
    }

    public func collectionView(_ collectionView: UICollectionView, numberOfItemsInSection section: Int) -> Int {
        cache.pageCount
    }

    public func collectionView(
        _ collectionView: UICollectionView,
        cellForItemAt indexPath: IndexPath
    ) -> UICollectionViewCell {
        let dequeued = collectionView.dequeueReusableCell(
            withReuseIdentifier: ReaderPageCollectionCell.reuseID,
            for: indexPath
        )
        guard let cell = dequeued as? ReaderPageCollectionCell else {
            return dequeued
        }
        let logical = logicalIndex(forDisplay: indexPath.item)
        cache.load(logical)
        isConfiguringCell = true
        cell.configure(
            index: logical,
            slot: cache[logical],
            onRetry: { [weak self] in
                self?.cache.retry(logical)
            },
            onImageDisplayed: { [weak self] image in
                self?.handlePageDisplayed(logicalIndex: logical, image: image)
            }
        )
        isConfiguringCell = false
        return cell
    }

    public func collectionView(
        _ collectionView: UICollectionView,
        layout collectionViewLayout: UICollectionViewLayout,
        sizeForItemAt indexPath: IndexPath
    ) -> CGSize {
        let bounds = collectionView.bounds.size
        guard bounds.width > 0, bounds.height > 0 else { return CGSize(width: 1, height: 1) }
        if mode != .continuous {
            return bounds
        }
        let logical = indexPath.item
        if let image = cache[logical].image, image.size.width > 0 {
            let ratio = image.size.height / image.size.width
            cachedAspectRatios[logical] = ratio
            return CGSize(width: bounds.width, height: max(1, bounds.width * ratio))
        }
        if let ratio = cachedAspectRatios[logical] {
            return CGSize(width: bounds.width, height: max(1, bounds.width * ratio))
        }
        return CGSize(width: bounds.width, height: max(1, bounds.height * 0.7))
    }
}

// MARK: - UIScrollViewDelegate

extension ReaderViewportController: UIScrollViewDelegate {
    public func viewForZooming(in scrollView: UIScrollView) -> UIView? {
        scrollView === zoomScrollView ? zoomContainerView : nil
    }

    public func scrollViewDidZoom(_ scrollView: UIScrollView) {
        if scrollView === zoomScrollView {
            updateZoomLockState()
        }
    }

    public func scrollViewDidEndZooming(_ scrollView: UIScrollView, with view: UIView?, atScale scale: CGFloat) {
        if scrollView === zoomScrollView {
            updateZoomLockState()
        }
    }

    public func scrollViewDidScroll(_ scrollView: UIScrollView) {
        guard scrollView === collectionView else { return }
        if mode == .continuous {
            let velocity = scrollView.panGestureRecognizer.velocity(in: scrollView).y
            if abs(velocity) > 5 {
                pageDirection = velocity < 0 ? 1 : -1
            }
            handleContinuousScroll()
        } else {
            let width = max(1, collectionView.bounds.width)
            let display = Int((collectionView.contentOffset.x / width).rounded())
            let clampedDisplay = max(0, min(display, max(0, cache.pageCount - 1)))
            let logical = logicalIndex(forDisplay: clampedDisplay)
            if logical != currentIndex {
                reportPageChange(logical)
            }
        }
        updateOverscrollIndicator()
    }

    public func scrollViewDidEndDragging(_ scrollView: UIScrollView, willDecelerate decelerate: Bool) {
        guard scrollView === collectionView else { return }
        let dir = activePullDirection
        let pull = activePullDistance
        activePullDirection = 0
        activePullDistance = 0
        hideEdgeOverlay()

        guard canSwitchAdjacent, !isZoomed, !switchingChapter, dir != 0, pull >= Self.chapterPullThreshold else {
            return
        }
        let hasChapter = dir < 0 ? hasPreviousChapter : hasNextChapter
        guard hasChapter == true else { return }
        if dir < 0 {
            onPreviousChapter?()
        } else {
            onNextChapter?()
        }
    }
}

// MARK: - UIGestureRecognizerDelegate

extension ReaderViewportController: UIGestureRecognizerDelegate {
    public func gestureRecognizer(
        _ gestureRecognizer: UIGestureRecognizer,
        shouldReceive touch: UITouch
    ) -> Bool {
        // Allow retry buttons inside error cells to receive taps directly.
        if touch.view is UIControl {
            return false
        }
        return true
    }
}

// MARK: - ReaderPageCollectionCell

@MainActor
private final class ReaderPageCollectionCell: UICollectionViewCell {
    static let reuseID = "ReaderPageCollectionCell"

    private let imageView = UIImageView()
    private let spinner = UIActivityIndicatorView(style: .medium)
    private let errorStack = UIStackView()
    private let errorIcon = UIImageView()
    private let errorTitleLabel = UILabel()
    private let errorDetailLabel = UILabel()
    private let retryButton = UIButton(type: .system)

    private var cancellables: Set<AnyCancellable> = []
    private var reportedImage: UIImage?
    private var onRetry: (() -> Void)?
    private var onImageDisplayed: ((UIImage) -> Void)?

    override init(frame: CGRect) {
        super.init(frame: frame)
        contentView.backgroundColor = .black

        imageView.contentMode = .scaleAspectFit
        imageView.clipsToBounds = true
        imageView.translatesAutoresizingMaskIntoConstraints = false
        contentView.addSubview(imageView)

        spinner.color = .white
        spinner.hidesWhenStopped = true
        spinner.translatesAutoresizingMaskIntoConstraints = false
        contentView.addSubview(spinner)

        errorIcon.image = UIImage(systemName: "photo.badge.exclamationmark")
        errorIcon.tintColor = UIColor.white.withAlphaComponent(0.7)
        errorIcon.contentMode = .scaleAspectFit
        errorIcon.translatesAutoresizingMaskIntoConstraints = false
        NSLayoutConstraint.activate([
            errorIcon.widthAnchor.constraint(equalToConstant: 40),
            errorIcon.heightAnchor.constraint(equalToConstant: 40),
        ])

        errorTitleLabel.textColor = .white
        errorTitleLabel.font = .preferredFont(forTextStyle: .subheadline)
        errorTitleLabel.textAlignment = .center

        errorDetailLabel.textColor = UIColor.white.withAlphaComponent(0.6)
        errorDetailLabel.font = .preferredFont(forTextStyle: .caption1)
        errorDetailLabel.textAlignment = .center
        errorDetailLabel.numberOfLines = 3

        var buttonConfig = UIButton.Configuration.tinted()
        buttonConfig.title = "重试"
        buttonConfig.baseForegroundColor = .white
        buttonConfig.baseBackgroundColor = UIColor.white.withAlphaComponent(0.2)
        buttonConfig.cornerStyle = .capsule
        retryButton.configuration = buttonConfig
        retryButton.addTarget(self, action: #selector(handleRetry), for: .touchUpInside)

        errorStack.axis = .vertical
        errorStack.alignment = .center
        errorStack.spacing = 10
        errorStack.isHidden = true
        errorStack.translatesAutoresizingMaskIntoConstraints = false
        errorStack.addArrangedSubview(errorIcon)
        errorStack.addArrangedSubview(errorTitleLabel)
        errorStack.addArrangedSubview(errorDetailLabel)
        errorStack.addArrangedSubview(retryButton)
        contentView.addSubview(errorStack)

        NSLayoutConstraint.activate([
            imageView.topAnchor.constraint(equalTo: contentView.topAnchor),
            imageView.bottomAnchor.constraint(equalTo: contentView.bottomAnchor),
            imageView.leadingAnchor.constraint(equalTo: contentView.leadingAnchor),
            imageView.trailingAnchor.constraint(equalTo: contentView.trailingAnchor),

            spinner.centerXAnchor.constraint(equalTo: contentView.centerXAnchor),
            spinner.centerYAnchor.constraint(equalTo: contentView.centerYAnchor),

            errorStack.centerXAnchor.constraint(equalTo: contentView.centerXAnchor),
            errorStack.centerYAnchor.constraint(equalTo: contentView.centerYAnchor),
            errorStack.leadingAnchor.constraint(greaterThanOrEqualTo: contentView.leadingAnchor, constant: 24),
            errorStack.trailingAnchor.constraint(lessThanOrEqualTo: contentView.trailingAnchor, constant: -24),
        ])
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) {
        fatalError("init(coder:) has not been implemented")
    }

    override func prepareForReuse() {
        super.prepareForReuse()
        cancellables.removeAll()
        imageView.image = nil
        reportedImage = nil
        spinner.stopAnimating()
        errorStack.isHidden = true
        onRetry = nil
        onImageDisplayed = nil
    }

    func configure(
        index: Int,
        slot: PageSlot,
        onRetry: @escaping () -> Void,
        onImageDisplayed: @escaping (UIImage) -> Void
    ) {
        cancellables.removeAll()
        reportedImage = nil
        self.onRetry = onRetry
        self.onImageDisplayed = onImageDisplayed
        accessibilityLabel = "第 \(index + 1) 页"
        errorTitleLabel.text = "第 \(index + 1) 页加载失败"

        apply(image: slot.image, error: slot.error)

        slot.$image
            .combineLatest(slot.$error)
            .dropFirst()
            .sink { [weak self] image, error in
                self?.apply(image: image, error: error)
            }
            .store(in: &cancellables)
    }

    private func apply(image: UIImage?, error: String?) {
        if let image {
            imageView.image = image
            imageView.isHidden = false
            spinner.stopAnimating()
            errorStack.isHidden = true
            if reportedImage !== image {
                reportedImage = image
                onImageDisplayed?(image)
            }
        } else if let error {
            imageView.image = nil
            imageView.isHidden = true
            spinner.stopAnimating()
            errorDetailLabel.text = error
            errorStack.isHidden = false
        } else {
            imageView.image = nil
            imageView.isHidden = true
            errorStack.isHidden = true
            spinner.startAnimating()
        }
    }

    @objc private func handleRetry() {
        onRetry?()
    }
}
