import SwiftUI

// MARK: - Unified App Notification

public struct AppNotification: Identifiable, Equatable, Sendable {
    public enum Kind: Sendable, Equatable {
        case info
        case success
        case warning
        case error
    }

    public let id: UUID
    public let kind: Kind
    public let message: String

    public init(id: UUID = UUID(), kind: Kind = .info, message: String) {
        self.id = id
        self.kind = kind
        self.message = message
    }
}

struct AppNotificationHostView: View {
    let notifications: AppNotificationState

    var body: some View {
        Group {
            if let notification = notifications.activeNotification {
                HStack(spacing: 10) {
                    Image(systemName: iconName(for: notification.kind))
                        .font(.subheadline.weight(.semibold))
                        .foregroundStyle(iconColor(for: notification.kind))

                    Text(notification.message)
                        .font(.subheadline.weight(.medium))
                        .foregroundStyle(.primary)
                        .lineLimit(3)
                        .multilineTextAlignment(.leading)

                    Spacer(minLength: 0)
                }
                .padding(.horizontal, 16)
                .padding(.vertical, 12)
                .background(.regularMaterial, in: RoundedRectangle(cornerRadius: 14, style: .continuous))
                .overlay {
                    RoundedRectangle(cornerRadius: 14, style: .continuous)
                        .strokeBorder(borderColor(for: notification.kind), lineWidth: 0.75)
                }
                .shadow(color: Color.black.opacity(0.16), radius: 10, y: 4)
                .padding(.horizontal, 16)
                .padding(.top, 8)
                .transition(.move(edge: .top).combined(with: .opacity))
                .onTapGesture {
                    notifications.dismiss()
                }
            }
        }
        .animation(.spring(response: 0.3, dampingFraction: 0.85), value: notifications.activeNotification?.id)
    }

    private func iconName(for kind: AppNotification.Kind) -> String {
        switch kind {
        case .info: return "info.circle.fill"
        case .success: return "checkmark.circle.fill"
        case .warning: return "exclamationmark.triangle.fill"
        case .error: return "xmark.circle.fill"
        }
    }

    private func iconColor(for kind: AppNotification.Kind) -> Color {
        switch kind {
        case .info: return .accentColor
        case .success: return .green
        case .warning: return .orange
        case .error: return .red
        }
    }

    private func borderColor(for kind: AppNotification.Kind) -> Color {
        switch kind {
        case .error: return Color.red.opacity(0.35)
        case .warning: return Color.orange.opacity(0.35)
        case .info, .success: return Color(.separator).opacity(0.45)
        }
    }
}
