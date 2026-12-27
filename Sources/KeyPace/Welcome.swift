import AppKit
import SwiftUI

/// First-launch window: what KeyPace does, the permission it needs, and launch at login.
@MainActor
enum Welcome {
    private static var window: NSWindow?
    private static var closeObserver: NSObjectProtocol?

    /// Only for new users: anyone with recorded sessions already knows the app.
    static var isNeeded: Bool {
        !UserDefaults.standard.bool(forKey: Prefs.welcomed) && AppModel.shared.sessions.isEmpty
    }

    static func show() {
        if window == nil {
            let host = makeView()
            let w = NSWindow(contentRect: host.frame, styleMask: [.titled, .closable, .fullSizeContentView],
                             backing: .buffered, defer: false)
            w.contentView = host
            w.titlebarAppearsTransparent = true
            w.titleVisibility = .hidden
            w.title = "Welcome to KeyPace"
            w.isMovableByWindowBackground = true
            w.isReleasedWhenClosed = false
            w.center()
            window = w
            // Closed without finishing: back to menu-bar-only, and ask again next launch.
            closeObserver = NotificationCenter.default.addObserver(
                forName: NSWindow.willCloseNotification, object: w, queue: .main
            ) { _ in
                MainActor.assumeIsolated {
                    if isNeeded { NSApp.setActivationPolicy(.accessory) }
                }
            }
        }
        NSApp.setActivationPolicy(.regular)
        NSApp.activate()
        window?.makeKeyAndOrderFront(nil)
    }

    /// Fixed size, measured once, for the same reason as the About window.
    static func makeView() -> NSView {
        let host = NSHostingView(rootView: WelcomeView().environment(AppModel.shared))
        let size = host.fittingSize
        host.sizingOptions = []
        host.frame = NSRect(origin: .zero, size: size)
        return host
    }

    static func finish() {
        UserDefaults.standard.set(true, forKey: Prefs.welcomed)
        StatsWindowController.shared.show()
        window?.close()
    }
}

private struct WelcomeView: View {
    @Environment(AppModel.self) private var model
    @State private var launchAtLogin = AppModel.shared.launchAtLogin
    @AppStorage(UsageCount.key) private var shareUsageCount = false

    var body: some View {
        VStack(spacing: 0) {
            Image(nsImage: NSApp.applicationIconImage)
                .resizable()
                .frame(width: 96, height: 96)
                .accessibilityHidden(true)
            Text("Welcome to KeyPace")
                .font(.title.bold())
                .padding(.top, 8)
            Text("Your real typing speed, measured while you work.")
                .foregroundStyle(.secondary)
                .padding(.top, 4)

            VStack(alignment: .leading, spacing: 20) {
                WelcomeRow(symbol: "lock.shield", title: "Your text stays private",
                           detail: "KeyPace counts keystrokes and their timing. What you type is never stored or sent.")
                WelcomeRow(symbol: "keyboard", title: "Allow Input Monitoring",
                           detail: "macOS asks for this so KeyPace can count keys in other apps. Turn on KeyPace in the list that opens.") {
                    if model.hasPermission {
                        Label("Allowed", systemImage: "checkmark.circle.fill")
                            .foregroundStyle(.green)
                    } else {
                        Button("Allow…") { model.requestPermission() }
                    }
                }
                WelcomeRow(symbol: "power", title: "Open at login",
                           detail: "Keeps your history complete. You can change this in Settings.") {
                    Toggle("Open at login", isOn: $launchAtLogin)
                        .labelsHidden()
                        .toggleStyle(.switch)
                        .onChange(of: launchAtLogin) { _, on in
                            model.launchAtLogin = on
                            launchAtLogin = model.launchAtLogin  // macOS can refuse
                        }
                }
                WelcomeRow(symbol: "chart.bar", title: "Share anonymous usage count",
                           detail: "Optional. No uploads. You can change this in Settings.") {
                    Toggle("Share anonymous usage count", isOn: $shareUsageCount)
                        .labelsHidden()
                        .toggleStyle(.switch)
                        .onChange(of: shareUsageCount) { UsageCount.sendIfDue() }
                }
            }
            .padding(.top, 28)

            Text("KeyPace lives in the menu bar, at the top right of your screen.")
                .font(.callout)
                .foregroundStyle(.secondary)
                .padding(.top, 24)
            Button { Welcome.finish() } label: {
                Text(model.hasPermission ? "Start Typing" : "Set Up Later").frame(minWidth: 140)
            }
            .buttonStyle(.glassProminent)
            .controlSize(.large)
            .keyboardShortcut(.defaultAction)
            .padding(.top, 14)
        }
        .multilineTextAlignment(.center)
        .padding(.horizontal, 36)
        .padding(.top, 36)
        .padding(.bottom, 28)
        .frame(width: 500)
        .fixedSize(horizontal: false, vertical: true)
        .ignoresSafeArea()
    }
}

private struct WelcomeRow<Accessory: View>: View {
    let symbol: String
    let title: String
    let detail: String
    @ViewBuilder var accessory: Accessory

    var body: some View {
        HStack(spacing: 14) {
            Image(systemName: symbol)
                .font(.title2)
                .foregroundStyle(Color.accentColor)
                .frame(width: 32)
                .accessibilityHidden(true)
            VStack(alignment: .leading, spacing: 2) {
                Text(title).font(.headline)
                Text(detail)
                    .font(.callout)
                    .foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
            }
            .multilineTextAlignment(.leading)
            .frame(maxWidth: .infinity, alignment: .leading)
            accessory.fixedSize()
        }
    }
}

extension WelcomeRow where Accessory == EmptyView {
    init(symbol: String, title: String, detail: String) {
        self.init(symbol: symbol, title: title, detail: detail) { EmptyView() }
    }
}
