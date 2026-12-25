import AppKit
import SwiftUI

/// KeyPace's About window. A custom window instead of the standard About panel: the panel's
/// credits area has a fixed height and scrolls once it holds more than a few lines.
enum About {
    static let repositoryURL = URL(string: "https://github.com/kaichn/keypace")!
    static let licenseURL = URL(string: "https://github.com/kaichn/keypace/blob/main/LICENSE")!
    static let coffeeURL = URL(string: "https://buymeacoffee.com/kaichn")!

    @MainActor private static var window: NSWindow?

    @MainActor static func show() {
        if window == nil {
            // The content never changes, so measure it once and give the window that fixed
            // size. Letting NSHostingController drive the window size (.preferredContentSize)
            // ends in an endless constraint loop that AppKit kills with an exception.
            let host = NSHostingView(rootView: AboutView())
            let size = host.fittingSize
            host.sizingOptions = []
            let w = NSWindow(contentRect: NSRect(origin: .zero, size: size),
                             styleMask: [.titled, .closable, .fullSizeContentView],
                             backing: .buffered, defer: false)
            host.frame = NSRect(origin: .zero, size: size)
            w.contentView = host
            w.titlebarAppearsTransparent = true
            w.titleVisibility = .hidden
            w.title = "About KeyPace"
            w.isMovableByWindowBackground = true
            w.isReleasedWhenClosed = false
            w.center()
            window = w
        }
        // A menu bar app must come to the front, or the window opens behind other windows.
        NSApp.activate()
        window?.makeKeyAndOrderFront(nil)
    }
}

private struct AboutView: View {
    private var version: String {
        let info = Bundle.main.infoDictionary ?? [:]
        let short = info["CFBundleShortVersionString"] as? String ?? "?"
        let build = info["CFBundleVersion"] as? String ?? "?"
        return "Version \(short) (\(build))"
    }

    private var copyright: String {
        Bundle.main.infoDictionary?["NSHumanReadableCopyright"] as? String ?? ""
    }

    var body: some View {
        VStack(spacing: 0) {
            Image(nsImage: NSApp.applicationIconImage)
                .resizable()
                .frame(width: 96, height: 96)

            Text("KeyPace")
                .font(.title2.bold())
                .padding(.top, 8)
            Text(version)
                .font(.callout)
                .foregroundStyle(.secondary)
                .textSelection(.enabled)
                .padding(.top, 2)

            VStack(spacing: 2) {
                Text("Measures your typing speed while you work.")
                Text("Counts keystrokes, never stores text.")
            }
            .foregroundStyle(.secondary)
            .padding(.top, 14)

            VStack(spacing: 2) {
                Link("github.com/kaichn/keypace", destination: About.repositoryURL)
                Text("Released under the [MIT License](\(About.licenseURL.absoluteString))")
                    .foregroundStyle(.secondary)
                Text(copyright)
                    .foregroundStyle(.secondary)
            }
            .padding(.top, 14)

            Text("Not affiliated with or endorsed by Monkeytype.")
                .foregroundStyle(.tertiary)
                .padding(.top, 14)

            CoffeeButton()
                .padding(.top, 20)
        }
        .font(.caption)
        .multilineTextAlignment(.center)
        .padding(.horizontal, 32)
        .padding(.top, 28)
        .padding(.bottom, 24)
        .frame(width: 320)
        .fixedSize(horizontal: false, vertical: true)
        .ignoresSafeArea()  // the transparent title bar sits over the top padding
    }
}

/// The familiar yellow "Buy me a coffee" button.
private struct CoffeeButton: View {
    @Environment(\.openURL) private var openURL
    @State private var hovering = false

    var body: some View {
        Button {
            openURL(About.coffeeURL)
        } label: {
            Label("Buy me a coffee", systemImage: "cup.and.saucer.fill")
                .font(.system(size: 13, weight: .semibold))
                .foregroundStyle(Color(white: 0.1))
                .padding(.horizontal, 16)
                .padding(.vertical, 8)
                .background(Capsule().fill(Color(red: 1, green: 0.867, blue: 0)))  // #FFDD00
                .brightness(hovering ? -0.04 : 0)
        }
        .buttonStyle(.plain)
        .onHover { hovering = $0 }
        .help(About.coffeeURL.absoluteString)
    }
}
