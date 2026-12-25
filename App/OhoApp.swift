import OhoCore
import SwiftUI

@main
struct OhoApp: App {
    @Environment(\.scenePhase) private var scenePhase
    @StateObject private var bootstrap = AppBootstrapController()

    var body: some Scene {
        WindowGroup {
            AppBootstrapView(bootstrap: bootstrap)
                .onChange(of: scenePhase) { _, newPhase in
                    bootstrap.handleScenePhase(newPhase)
                }
        }
    }
}

/// Owns the root `OhoAppContainer`, theme state, privacy lock state, and foreground timer.
@MainActor
final class AppBootstrapController: ObservableObject {
    @Published private(set) var container: OhoAppContainer?
    @Published private(set) var initError: String?
    @Published private(set) var isStarting = true
    @Published private(set) var themeState = ThemePreferencesState()
    @Published private(set) var isPrivacyLockEnabled = false
    @Published private(set) var isLocked = false
    @Published private(set) var isAuthenticating = false
    @Published private(set) var lockError: String?
    @Published var availableUpdate: AppUpdateInfo?

    private var followingTimerTask: Task<Void, Never>?
    private var themeObserverTask: Task<Void, Never>?
    private var updateCheckTask: Task<Void, Never>?
    private var hasCheckedAppUpdate = false
    private var currentScenePhase: ScenePhase = .active

    static var currentAppVersion: String {
        Bundle.main.infoDictionary?["CFBundleShortVersionString"] as? String ?? "0.0.1"
    }

    init() {
        let persistedLock = BiometricAppPrivacy.isPersistedEnabled
        isPrivacyLockEnabled = persistedLock
        isLocked = persistedLock
        createContainer()
    }

    func createContainer() {
        do {
            let instance = try OhoAppContainer()
            container = instance
            initError = nil
        } catch {
            container = nil
            initError = "\(error)"
            isStarting = false
        }
    }

    func start() async {
        if container == nil {
            createContainer()
        }
        guard let container else { return }

        isStarting = true
        await container.start()
        if container.isReady {
            await refreshLockState()
            await refreshTheme()
            startThemeObserver(container: container)
            if currentScenePhase == .active {
                startForegroundTasks(container: container)
            }
            checkForAppUpdateIfNeeded(container: container)
        }
        isStarting = false
    }

    func retry() async {
        await start()
    }

    func handleScenePhase(_ phase: ScenePhase) {
        currentScenePhase = phase
        guard let container, container.isReady else { return }

        switch phase {
        case .active:
            Task {
                await container.appLockRepository.setBackgrounded(false)
                await refreshLockState()
                if isLocked {
                    await unlock()
                }
                startForegroundTasks(container: container)
            }
        case .inactive:
            isPrivacyLockEnabled = BiometricAppPrivacy.isPersistedEnabled
            Task {
                await refreshLockState()
            }
        case .background:
            stopForegroundTasks()
            let lockEnabled = BiometricAppPrivacy.isPersistedEnabled
            isPrivacyLockEnabled = lockEnabled
            if lockEnabled {
                isLocked = true
            }
            Task {
                await container.appLockRepository.setBackgrounded(true)
                await refreshLockState()
                try? await container.comicCache.flush()
                try? await container.coverCache.flush()
                await container.appLog.flush()
            }
        @unknown default:
            break
        }
    }

    func unlock() async {
        guard let container else { return }
        isAuthenticating = true
        lockError = nil
        await container.appLockRepository.unlock()
        await refreshLockState()
        isAuthenticating = false
    }

    func refreshLockState() async {
        guard let container else { return }
        isPrivacyLockEnabled = await container.appLockRepository.isEnabled
        isLocked = await container.appLockRepository.isLocked
        lockError = await container.appLockRepository.lastError
    }

    func refreshTheme() async {
        guard let container else { return }
        let prefs = ThemePreferences(store: container.preferencesStore)
        themeState = await prefs.load()
    }

    private func startThemeObserver(container: OhoAppContainer) {
        themeObserverTask?.cancel()
        themeObserverTask = Task { [weak self] in
            let themePrefs = ThemePreferences(store: container.preferencesStore)
            let stream = await themePrefs.watch()
            for await _ in stream {
                await self?.refreshTheme()
            }
        }
    }

    private func startForegroundTasks(container: OhoAppContainer) {
        stopForegroundTasks()
        followingTimerTask = Task {
            let connectivity = await container.networkMonitor.connectivity()
            _ = try? await container.tagTranslationRepository.checkForUpdates(connectivity: connectivity)
            _ = try? await container.followingCheckCoordinator.checkAutomatically()

            while !Task.isCancelled {
                try? await Task.sleep(nanoseconds: 60_000_000_000)
                guard !Task.isCancelled else { break }
                _ = try? await container.followingCheckCoordinator.checkAutomatically()
            }
        }
    }

    func dismissAvailableUpdate() {
        availableUpdate = nil
    }

    private func checkForAppUpdateIfNeeded(container: OhoAppContainer) {
        guard !hasCheckedAppUpdate else { return }
        hasCheckedAppUpdate = true
        updateCheckTask?.cancel()
        updateCheckTask = Task { [weak self] in
            let connectivity = await container.networkMonitor.connectivity()
            guard connectivity != .none else { return }
            let currentVersion = Self.currentAppVersion
            guard
                case .updateAvailable(let info) = try? await container.appUpdateService.checkForUpdates(
                    currentVersion: currentVersion
                )
            else {
                return
            }
            self?.availableUpdate = info
        }
    }

    private func stopForegroundTasks() {
        followingTimerTask?.cancel()
        followingTimerTask = nil
    }

    deinit {
        followingTimerTask?.cancel()
        themeObserverTask?.cancel()
        updateCheckTask?.cancel()
    }
}

/// Root bootstrap view switching between loading, startup error, and the privacy-gated app shell.
struct AppBootstrapView: View {
    @Environment(\.openURL) private var openURL
    @ObservedObject var bootstrap: AppBootstrapController

    var body: some View {
        let accent = OhoTheme.accentColor(for: bootstrap.themeState.palette)
        Group {
            if let container = bootstrap.container, container.isReady, !bootstrap.isStarting {
                AppLockGateView(bootstrap: bootstrap) {
                    AppShellView()
                        .environmentObject(container)
                        .overlay(alignment: .top) {
                            AppNotificationHostView(notifications: container.notifications)
                        }
                        .alert(
                            "发现新版本",
                            isPresented: Binding(
                                get: { bootstrap.availableUpdate != nil && !bootstrap.isLocked },
                                set: { presented in
                                    if !presented {
                                        bootstrap.dismissAvailableUpdate()
                                    }
                                }
                            ),
                            presenting: bootstrap.availableUpdate
                        ) { update in
                            Button("取消", role: .cancel) {
                                bootstrap.dismissAvailableUpdate()
                            }
                            Button("确定") {
                                let url = update.releaseURL
                                bootstrap.dismissAvailableUpdate()
                                openURL(url)
                            }
                        } message: { update in
                            Text("当前版本 v\(update.currentVersion)，最新版本 v\(update.latestVersion)，是否前往 GitHub 最新版本页面？")
                        }
                }
            } else if let error = bootstrap.initError ?? bootstrap.container?.startupError {
                startupErrorView(message: error)
            } else {
                loadingView
            }
        }
        .preferredColorScheme(OhoTheme.colorScheme(for: bootstrap.themeState.mode))
        .tint(accent)
        .environment(\.ohoAccentColor, accent)
        .task {
            await bootstrap.start()
        }
    }

    private var loadingView: some View {
        ZStack {
            Color("LaunchBackground")
                .ignoresSafeArea()
            Image("LaunchImage")
                .resizable()
                .scaledToFit()
                .frame(width: 144, height: 144)
                .accessibilityHidden(true)
        }
    }

    private func startupErrorView(message: String) -> some View {
        NavigationStack {
            ContentUnavailableView {
                Label("启动失败", systemImage: "exclamationmark.triangle")
            } description: {
                Text(message)
                    .font(.footnote)
                    .multilineTextAlignment(.center)
            } actions: {
                Button("重试") {
                    Task { await bootstrap.retry() }
                }
                .buttonStyle(.borderedProminent)

                if let container = bootstrap.container, !bootstrap.isPrivacyLockEnabled {
                    ExportLogsButton()
                        .environmentObject(container)
                        .buttonStyle(.bordered)
                }
            }
            .navigationTitle("Oho")
        }
    }
}

/// Covers app content with a privacy veil when inactive and blocks interaction while locked.
struct AppLockGateView<Content: View>: View {
    @Environment(\.scenePhase) private var scenePhase
    @ObservedObject var bootstrap: AppBootstrapController
    @ViewBuilder let content: () -> Content

    private var isObscured: Bool {
        bootstrap.isLocked || shouldShowPrivacyVeil
    }

    var body: some View {
        ZStack {
            content()
                .opacity(isObscured ? 0 : 1)
                .allowsHitTesting(!isObscured)
                .accessibilityHidden(isObscured)

            if shouldShowPrivacyVeil {
                privacyVeil
            }

            if bootstrap.isLocked {
                lockScreen
            }
        }
        .animation(isObscured ? nil : .easeInOut(duration: 0.2), value: isObscured)
        .task(id: bootstrap.isLocked) {
            if bootstrap.isLocked && scenePhase == .active && !bootstrap.isAuthenticating {
                await bootstrap.unlock()
            }
        }
    }

    private var shouldShowPrivacyVeil: Bool {
        bootstrap.isPrivacyLockEnabled && scenePhase != .active && !bootstrap.isLocked
    }

    private var privacyVeil: some View {
        ZStack {
            Color(.systemBackground)
                .ignoresSafeArea()
            VStack(spacing: 12) {
                Image(systemName: "lock.shield.fill")
                    .font(.system(size: 48))
                    .foregroundStyle(.secondary)
                Text("Oho")
                    .font(.title2.weight(.semibold))
                    .foregroundStyle(.secondary)
            }
        }
    }

    private var lockScreen: some View {
        ZStack {
            Color(.systemBackground)
                .ignoresSafeArea()

            VStack(spacing: 20) {
                Image(systemName: "lock.fill")
                    .font(.system(size: 52))
                    .foregroundStyle(.tint)

                Text("Oho 已锁定")
                    .font(.title2.weight(.semibold))

                if let error = bootstrap.lockError {
                    Text(error)
                        .font(.footnote)
                        .foregroundStyle(.secondary)
                        .multilineTextAlignment(.center)
                        .padding(.horizontal, 32)
                }

                if bootstrap.isAuthenticating {
                    ProgressView()
                        .padding(.top, 8)
                } else {
                    Button {
                        Task { await bootstrap.unlock() }
                    } label: {
                        Label("重新验证", systemImage: "faceid")
                            .frame(minWidth: 160)
                    }
                    .buttonStyle(.borderedProminent)
                    .controlSize(.large)
                    .padding(.top, 8)
                }
            }
            .padding()
        }
    }
}
