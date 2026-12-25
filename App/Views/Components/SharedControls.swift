import OhoCore
import SwiftUI
import UIKit
import UniformTypeIdentifiers

// MARK: - Icon Edit Button

/// Icon-only edit/reorder mode toggle (`arrow.up.arrow.down` / `checkmark`) for consistent toolbar styling.
public struct IconEditButton: View {
    @Environment(\.editMode) private var editMode

    public init() {}

    public var body: some View {
        let isEditing = editMode?.wrappedValue.isEditing == true
        Button {
            withAnimation {
                editMode?.wrappedValue = isEditing ? .inactive : .active
            }
        } label: {
            Image(systemName: isEditing ? "checkmark" : "arrow.up.arrow.down")
        }
        .accessibilityLabel(isEditing ? "完成编辑" : "排序与编辑")
    }
}

// MARK: - Activity Share Sheet

struct ActivityShareSheet: UIViewControllerRepresentable {
    let items: [Any]

    func makeUIViewController(context: Context) -> UIActivityViewController {
        UIActivityViewController(activityItems: items, applicationActivities: nil)
    }

    func updateUIViewController(_ uiViewController: UIActivityViewController, context: Context) {}
}

// MARK: - Document Picker Presenter

/// Presents a native `UIDocumentPickerViewController` modally via UIKit (`present(_:animated:)`),
/// avoiding SwiftUI `.sheet` child-controller issues on iOS 17/18+.
public struct DocumentPickerPresenter: UIViewControllerRepresentable {
    @Binding public var isPresented: Bool
    public let contentTypes: [UTType]
    public var asCopy: Bool
    public var allowsMultipleSelection: Bool
    public let onPick: ([URL]) -> Void
    public let onCancel: () -> Void

    public init(
        isPresented: Binding<Bool>,
        contentTypes: [UTType],
        asCopy: Bool = true,
        allowsMultipleSelection: Bool = false,
        onPick: @escaping ([URL]) -> Void,
        onCancel: @escaping () -> Void = {}
    ) {
        self._isPresented = isPresented
        self.contentTypes = contentTypes
        self.asCopy = asCopy
        self.allowsMultipleSelection = allowsMultipleSelection
        self.onPick = onPick
        self.onCancel = onCancel
    }

    public func makeCoordinator() -> Coordinator {
        Coordinator(parent: self)
    }

    public func makeUIViewController(context: Context) -> UIViewController {
        let controller = UIViewController()
        controller.view.backgroundColor = .clear
        controller.view.isUserInteractionEnabled = false
        return controller
    }

    public func updateUIViewController(_ uiViewController: UIViewController, context: Context) {
        context.coordinator.parent = self

        if isPresented {
            guard !context.coordinator.isPresenting else { return }
            guard uiViewController.view.window != nil else { return }

            var host: UIViewController = uiViewController
            while let presented = host.presentedViewController, !presented.isBeingDismissed {
                host = presented
            }
            guard !(host is UIDocumentPickerViewController) else { return }

            let includesDirectory = contentTypes.contains { $0.conforms(to: .directory) }
            let effectiveAsCopy = includesDirectory ? false : asCopy
            let picker = UIDocumentPickerViewController(
                forOpeningContentTypes: contentTypes,
                asCopy: effectiveAsCopy
            )
            picker.allowsMultipleSelection = allowsMultipleSelection
            picker.shouldShowFileExtensions = true
            picker.delegate = context.coordinator
            picker.presentationController?.delegate = context.coordinator

            context.coordinator.isPresenting = true
            context.coordinator.presentedPicker = picker
            host.present(picker, animated: true)
        } else if context.coordinator.isPresenting,
            let picker = context.coordinator.presentedPicker,
            !picker.isBeingDismissed
        {
            context.coordinator.isPresenting = false
            context.coordinator.presentedPicker = nil
            picker.dismiss(animated: true)
        }
    }

    @MainActor
    public final class Coordinator: NSObject, UIDocumentPickerDelegate, UIAdaptivePresentationControllerDelegate {
        var parent: DocumentPickerPresenter
        var isPresenting = false
        weak var presentedPicker: UIDocumentPickerViewController?

        init(parent: DocumentPickerPresenter) {
            self.parent = parent
        }

        public func documentPicker(
            _ controller: UIDocumentPickerViewController,
            didPickDocumentsAt urls: [URL]
        ) {
            isPresenting = false
            presentedPicker = nil
            let onPick = parent.onPick
            parent.isPresented = false
            onPick(urls)
        }

        public func documentPickerWasCancelled(_ controller: UIDocumentPickerViewController) {
            finishCancel()
        }

        public func presentationControllerDidDismiss(_ presentationController: UIPresentationController) {
            finishCancel()
        }

        private func finishCancel() {
            guard isPresenting else { return }
            isPresenting = false
            presentedPicker = nil
            let onCancel = parent.onCancel
            parent.isPresented = false
            onCancel()
        }
    }
}

public extension View {
    /// Modally presents a native `UIDocumentPickerViewController` anchored to this view.
    func documentPicker(
        isPresented: Binding<Bool>,
        contentTypes: [UTType],
        asCopy: Bool = true,
        allowsMultipleSelection: Bool = false,
        onPick: @escaping ([URL]) -> Void,
        onCancel: @escaping () -> Void = {}
    ) -> some View {
        background(
            DocumentPickerPresenter(
                isPresented: isPresented,
                contentTypes: contentTypes,
                asCopy: asCopy,
                allowsMultipleSelection: allowsMultipleSelection,
                onPick: onPick,
                onCancel: onCancel
            )
            .frame(width: 0, height: 0)
        )
    }
}

// MARK: - Zoomable Image View

/// Native SwiftUI pinch-zoom (1×–5×), double-tap zoom, and pan container for images.
struct ZoomableImageView: View {
    let image: UIImage
    var minScale: CGFloat = 1.0
    var maxScale: CGFloat = 5.0
    var doubleTapScale: CGFloat = 2.5

    @State private var scale: CGFloat = 1.0
    @State private var lastScale: CGFloat = 1.0
    @State private var offset: CGSize = .zero
    @State private var lastOffset: CGSize = .zero

    var body: some View {
        GeometryReader { proxy in
            Image(uiImage: image)
                .resizable()
                .scaledToFit()
                .frame(width: proxy.size.width, height: proxy.size.height)
                .scaleEffect(scale)
                .offset(offset)
                .gesture(magnificationGesture(in: proxy.size))
                .simultaneousGesture(scale > 1.01 ? dragGesture(in: proxy.size) : nil)
                .onTapGesture(count: 2) {
                    withAnimation(.spring(response: 0.28, dampingFraction: 0.85)) {
                        if scale > 1.01 {
                            resetZoom()
                        } else {
                            scale = doubleTapScale
                            lastScale = doubleTapScale
                        }
                    }
                }
        }
        .clipped()
    }

    private func magnificationGesture(in size: CGSize) -> some Gesture {
        MagnificationGesture()
            .onChanged { value in
                let next = min(max(lastScale * value, minScale), maxScale)
                scale = next
                offset = clampedOffset(offset, for: next, in: size)
            }
            .onEnded { _ in
                if scale <= 1.01 {
                    withAnimation(.spring(response: 0.25, dampingFraction: 0.9)) {
                        resetZoom()
                    }
                } else {
                    lastScale = scale
                    offset = clampedOffset(offset, for: scale, in: size)
                    lastOffset = offset
                }
            }
    }

    private func dragGesture(in size: CGSize) -> some Gesture {
        DragGesture()
            .onChanged { value in
                let proposed = CGSize(
                    width: lastOffset.width + value.translation.width,
                    height: lastOffset.height + value.translation.height
                )
                offset = clampedOffset(proposed, for: scale, in: size)
            }
            .onEnded { _ in
                lastOffset = offset
            }
    }

    private func clampedOffset(_ proposed: CGSize, for currentScale: CGFloat, in size: CGSize) -> CGSize {
        let maxX = max(0, (size.width * (currentScale - 1)) / 2)
        let maxY = max(0, (size.height * (currentScale - 1)) / 2)
        return CGSize(
            width: min(max(proposed.width, -maxX), maxX),
            height: min(max(proposed.height, -maxY), maxY)
        )
    }

    private func resetZoom() {
        scale = 1.0
        lastScale = 1.0
        offset = .zero
        lastOffset = .zero
    }
}

// MARK: - Tag Pill Style

/// Shared color palette and surface texture for tag & metadata chips across list rows and detail pages.
enum ComicTagStyle {
    struct Palette {
        let background: AnyShapeStyle
        let foreground: AnyShapeStyle
        let border: AnyShapeStyle
    }

    static func palette(for groupIndex: Int) -> Palette {
        switch groupIndex % 3 {
        case 0:
            return Palette(
                background: AnyShapeStyle(TintShapeStyle.tint.opacity(0.13)),
                foreground: AnyShapeStyle(TintShapeStyle.tint),
                border: AnyShapeStyle(TintShapeStyle.tint.opacity(0.22))
            )
        case 1:
            return Palette(
                background: AnyShapeStyle(Color.purple.opacity(0.13)),
                foreground: AnyShapeStyle(Color.purple),
                border: AnyShapeStyle(Color.purple.opacity(0.22))
            )
        default:
            return Palette(
                background: AnyShapeStyle(Color.teal.opacity(0.13)),
                foreground: AnyShapeStyle(Color.teal),
                border: AnyShapeStyle(Color.teal.opacity(0.22))
            )
        }
    }

    /// Neutral translucent chip style for non-clickable metadata (e.g. status, upload info, last read)
    /// sharing the same corner radius, translucency, and hairline border texture as colored tag chips.
    static var neutral: Palette {
        Palette(
            background: AnyShapeStyle(Color.secondary.opacity(0.11)),
            foreground: AnyShapeStyle(Color.primary.opacity(0.78)),
            border: AnyShapeStyle(Color.secondary.opacity(0.20))
        )
    }
}

// MARK: - Destructive Label

/// Label for `Button(role: .destructive)` in menus, context menus, lists, and bars so the
/// SF Symbol icon stays `.red` instead of inheriting the app's custom theme `.tint(...)`.
/// Do not use inside `.swipeActions`, which renders white glyphs on a solid red background.
struct DestructiveLabel: View {
    @Environment(\.isEnabled) private var isEnabled
    let title: String
    let systemImage: String

    init(_ title: String, systemImage: String) {
        self.title = title
        self.systemImage = systemImage
    }

    var body: some View {
        let color: Color = isEnabled ? .red : .secondary
        Label {
            Text(title)
                .foregroundStyle(color)
        } icon: {
            Image(systemName: systemImage)
                .foregroundStyle(color)
        }
    }
}

// MARK: - Multi-Select Toolbar

struct MultiSelectAction: Identifiable {
    let id = UUID()
    let title: String
    let systemImage: String
    var role: ButtonRole? = nil
    var isDisabled: Bool = false
    let handler: () -> Void
}

/// Single-row top multi-select bar matching Flutter's selection header:
/// close button, selected count, select-all / deselect / invert icon buttons, and overflow action menu.
struct MultiSelectToolbar: View {
    let selectedCount: Int
    let onSelectAll: () -> Void
    let onClear: () -> Void
    let onInvert: () -> Void
    let actions: [MultiSelectAction]
    let onDone: () -> Void

    var body: some View {
        HStack(spacing: 14) {
            Button(action: onDone) {
                Image(systemName: "xmark")
                    .font(.body.weight(.medium))
                    .foregroundStyle(.primary)
            }
            .buttonStyle(.plain)
            .accessibilityLabel("取消选择")

            Text("已选 \(selectedCount)")
                .font(.subheadline.weight(.semibold))
                .foregroundStyle(.primary)
                .monospacedDigit()
                .lineLimit(1)

            Spacer(minLength: 8)

            Button(action: onSelectAll) {
                Image(systemName: "checklist.checked")
                    .font(.body)
            }
            .accessibilityLabel("全选")

            Button(action: onClear) {
                Image(systemName: "checklist.unchecked")
                    .font(.body)
            }
            .disabled(selectedCount == 0)
            .accessibilityLabel("全不选")

            Button(action: onInvert) {
                Image(systemName: "arrow.left.arrow.right")
                    .font(.body)
            }
            .accessibilityLabel("反选")

            if !actions.isEmpty {
                Menu {
                    ForEach(actions) { action in
                        if action.role == .destructive {
                            Button(role: .destructive, action: action.handler) {
                                DestructiveLabel(action.title, systemImage: action.systemImage)
                            }
                            .tint(.red)
                            .disabled(action.isDisabled)
                        } else {
                            Button(role: action.role, action: action.handler) {
                                Label(action.title, systemImage: action.systemImage)
                            }
                            .disabled(action.isDisabled)
                        }
                    }
                } label: {
                    Image(systemName: "ellipsis.circle")
                        .font(.body)
                }
                .disabled(selectedCount == 0)
                .accessibilityLabel("操作")
            }
        }
        .padding(.horizontal, 16)
        .padding(.vertical, 8)
        .background(Color(.systemBackground))
    }
}

// MARK: - View Error Logging

extension View {
    func logError(_ message: String?, tag: String, to appLog: AppLog) -> some View {
        onChange(of: message) { _, newValue in
            guard let newValue else { return }
            let trimmed = newValue.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !trimmed.isEmpty else { return }
            Task {
                await appLog.error(
                    tag: tag,
                    message: trimmed,
                    error: trimmed,
                    deduplicate: false
                )
            }
        }
    }
}
