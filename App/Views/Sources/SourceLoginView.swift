import OhoCore
import SwiftUI
import WebKit

// MARK: - SourceLoginView

/// Credential login form for a comic source, with optional registration WebView entry.
public struct SourceLoginView: View {
    @Environment(\.dismiss) private var dismiss

    public let sourceName: String
    public let registrationURL: URL?
    public let onLogin: (String, String) async throws -> Void

    @State private var username: String = ""
    @State private var password: String = ""
    @State private var showPassword: Bool = false
    @State private var isSubmitting: Bool = false
    @State private var errorMessage: String?
    @State private var showRegistrationSheet: Bool = false

    public init(
        sourceName: String,
        registrationURL: URL? = nil,
        onLogin: @escaping (String, String) async throws -> Void
    ) {
        self.sourceName = sourceName
        self.registrationURL = registrationURL
        self.onLogin = onLogin
    }

    public var body: some View {
        Form {
            Section {
                TextField("账号 / 邮箱", text: $username)
                    .textInputAutocapitalization(.never)
                    .autocorrectionDisabled()

                HStack {
                    if showPassword {
                        TextField("密码", text: $password)
                            .textInputAutocapitalization(.never)
                            .autocorrectionDisabled()
                    } else {
                        SecureField("密码", text: $password)
                    }
                    Button {
                        showPassword.toggle()
                    } label: {
                        Image(systemName: showPassword ? "eye.slash" : "eye")
                            .foregroundStyle(.secondary)
                    }
                    .buttonStyle(.borderless)
                    .accessibilityLabel(showPassword ? "隐藏密码" : "显示密码")
                }
            } header: {
                Text(sourceName)
            }

            if let errorMessage {
                Section {
                    Label(errorMessage, systemImage: "exclamationmark.triangle.fill")
                        .font(.subheadline)
                        .foregroundStyle(.red)
                }
            }

            if registrationURL != nil {
                Section {
                    Button {
                        showRegistrationSheet = true
                    } label: {
                        Label("创建账号", systemImage: "person.badge.plus")
                    }
                }
            }
        }
        .navigationTitle("登录")
        .navigationBarTitleDisplayMode(.inline)
        .safeAreaInset(edge: .bottom) {
            Button {
                Task { await submit() }
            } label: {
                if isSubmitting {
                    ProgressView()
                        .frame(maxWidth: .infinity)
                        .padding(.vertical, 6)
                } else {
                    Text("登录")
                        .font(.headline)
                        .frame(maxWidth: .infinity)
                        .padding(.vertical, 6)
                }
            }
            .buttonStyle(.borderedProminent)
            .disabled(username.trimmingCharacters(in: .whitespaces).isEmpty || password.isEmpty || isSubmitting)
            .padding(16)
            .background(.bar)
        }
        .sheet(isPresented: $showRegistrationSheet) {
            if let registrationURL {
                NavigationStack {
                    SourceWebViewSheet(
                        options: WebViewOpenOptions(url: registrationURL.absoluteString, title: "创建账号"),
                        onComplete: { _, _, _ in showRegistrationSheet = false },
                        onCancel: { _ in showRegistrationSheet = false }
                    )
                }
            }
        }
    }

    private func submit() async {
        isSubmitting = true
        errorMessage = nil
        defer { isSubmitting = false }
        do {
            try await onLogin(username.trimmingCharacters(in: .whitespaces), password)
            dismiss()
        } catch {
            errorMessage = "\(error)"
        }
    }
}

// MARK: - SourceWebViewSheet

/// Ephemeral `WKWebView` sheet backed by `WKWebsiteDataStore.nonPersistent()`,
/// polling `completionScript`, extracting cookies & UA, and wiping data on dismiss.
public struct SourceWebViewSheet: View {
    @Environment(\.dismiss) private var dismiss

    public let options: WebViewOpenOptions
    public let onComplete: (WKWebView?, [String: JSONValue]?, String) -> Void
    public let onCancel: (WKWebView?) -> Void

    @State private var webViewRef: WKWebView?
    @State private var canGoBack: Bool = false
    @State private var pageTitle: String = ""
    @State private var currentAuthority: String = ""
    @State private var isCompleted: Bool = false

    public init(
        options: WebViewOpenOptions,
        onComplete: @escaping (WKWebView?, [String: JSONValue]?, String) -> Void,
        onCancel: @escaping (WKWebView?) -> Void
    ) {
        self.options = options
        self.onComplete = onComplete
        self.onCancel = onCancel
    }

    public var body: some View {
        EphemeralWKWebView(
            options: options,
            onWebViewCreated: { webView in
                webViewRef = webView
            },
            onStateChanged: { title, url, back in
                pageTitle = title
                currentAuthority = url?.host ?? ""
                canGoBack = back
            },
            onCompletionScriptMatched: { result in
                guard !isCompleted else { return }
                isCompleted = true
                onComplete(webViewRef, result, webViewRef?.url?.absoluteString ?? options.url)
            }
        )
        .navigationBarTitleDisplayMode(.inline)
        .toolbar {
            ToolbarItem(placement: .cancellationAction) {
                Button {
                    guard !isCompleted else { return }
                    isCompleted = true
                    onCancel(webViewRef)
                } label: {
                    Image(systemName: "xmark")
                }
                .accessibilityLabel("关闭")
            }

            ToolbarItem(placement: .principal) {
                VStack(spacing: 1) {
                    Text(options.title ?? (pageTitle.isEmpty ? "网页" : pageTitle))
                        .font(.subheadline.weight(.semibold))
                        .lineLimit(1)
                    if !currentAuthority.isEmpty {
                        Text(currentAuthority)
                            .font(.caption2)
                            .foregroundStyle(.secondary)
                            .lineLimit(1)
                    }
                }
            }

            ToolbarItemGroup(placement: .topBarTrailing) {
                Button {
                    webViewRef?.goBack()
                } label: {
                    Image(systemName: "chevron.backward")
                }
                .disabled(!canGoBack)
                .accessibilityLabel("后退")

                Button {
                    webViewRef?.reload()
                } label: {
                    Image(systemName: "arrow.clockwise")
                }
                .accessibilityLabel("刷新")

                Button("完成") {
                    guard !isCompleted else { return }
                    isCompleted = true
                    onComplete(webViewRef, nil, webViewRef?.url?.absoluteString ?? options.url)
                }
                .fontWeight(.semibold)
                .disabled(isCompleted)
            }
        }
        .onDisappear {
            if !isCompleted {
                isCompleted = true
                onCancel(webViewRef)
            }
        }
    }
}

private struct EphemeralWKWebView: UIViewRepresentable {
    let options: WebViewOpenOptions
    let onWebViewCreated: (WKWebView) -> Void
    let onStateChanged: (String, URL?, Bool) -> Void
    let onCompletionScriptMatched: ([String: JSONValue]?) -> Void

    func makeCoordinator() -> Coordinator {
        Coordinator(
            completionScript: options.completionScript,
            onStateChanged: onStateChanged,
            onCompletionScriptMatched: onCompletionScriptMatched
        )
    }

    func makeUIView(context: Context) -> WKWebView {
        let config = WKWebViewSourceSession.makeEphemeralConfiguration()
        let webView = WKWebView(frame: .zero, configuration: config)
        webView.navigationDelegate = context.coordinator
        context.coordinator.startPolling(webView: webView)
        onWebViewCreated(webView)
        if let url = URL(string: options.url),
            let scheme = url.scheme?.lowercased(),
            scheme == "http" || scheme == "https"
        {
            webView.load(URLRequest(url: url))
        }
        return webView
    }

    func updateUIView(_ uiView: WKWebView, context: Context) {}

    static func dismantleUIView(_ uiView: WKWebView, coordinator: Coordinator) {
        coordinator.stopPolling()
    }

    @MainActor
    final class Coordinator: NSObject, WKNavigationDelegate {
        private let completionScript: String?
        private let onStateChanged: (String, URL?, Bool) -> Void
        private let onCompletionScriptMatched: ([String: JSONValue]?) -> Void
        private var pollTimer: Timer?
        private var didComplete = false

        init(
            completionScript: String?,
            onStateChanged: @escaping (String, URL?, Bool) -> Void,
            onCompletionScriptMatched: @escaping ([String: JSONValue]?) -> Void
        ) {
            self.completionScript = completionScript
            self.onStateChanged = onStateChanged
            self.onCompletionScriptMatched = onCompletionScriptMatched
        }

        func startPolling(webView: WKWebView) {
            guard let script = completionScript, !script.isEmpty else { return }
            pollTimer = Timer.scheduledTimer(withTimeInterval: 1.0, repeats: true) { [weak self, weak webView] _ in
                Task { @MainActor in
                    guard let self, let webView, !self.didComplete else { return }
                    if let raw = try? await webView.evaluateJavaScript(script) {
                        if let dict = raw as? [String: Any],
                            let data = try? JSONSerialization.data(withJSONObject: dict),
                            let parsed = try? JSONValue.parse(data: data),
                            let obj = parsed.objectValue
                        {
                            self.didComplete = true
                            self.stopPolling()
                            self.onCompletionScriptMatched(obj)
                        } else if let boolVal = raw as? Bool, boolVal {
                            self.didComplete = true
                            self.stopPolling()
                            self.onCompletionScriptMatched(nil)
                        }
                    }
                }
            }
        }

        func stopPolling() {
            pollTimer?.invalidate()
            pollTimer = nil
        }

        @MainActor
        func webView(
            _ webView: WKWebView,
            decidePolicyFor navigationAction: WKNavigationAction,
            decisionHandler: @escaping @MainActor @Sendable (WKNavigationActionPolicy) -> Void
        ) {
            guard let scheme = navigationAction.request.url?.scheme?.lowercased() else {
                decisionHandler(.cancel)
                return
            }
            if scheme == "http" || scheme == "https" || scheme == "about" {
                decisionHandler(.allow)
            } else {
                decisionHandler(.cancel)
            }
        }

        func webView(_ webView: WKWebView, didFinish navigation: WKNavigation!) {
            onStateChanged(webView.title ?? "", webView.url, webView.canGoBack)
        }
    }
}
