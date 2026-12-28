import SwiftUI
import AppKit
import GitSpeedCore

@main
struct GitSpeedApp: App {
    @NSApplicationDelegateAdaptor(AppDelegate.self) private var appDelegate
    @StateObject private var model = AppModel.shared

    var body: some Scene {
        Window("GitSpeed", id: "main") {
            ContentView(model: model)
        }
        .defaultSize(width: 1080, height: 740)
        .windowResizability(.contentMinSize)
        .commands {
            CommandGroup(replacing: .newItem) {}
        }
    }
}

final class AppDelegate: NSObject, NSApplicationDelegate, NSMenuDelegate {
    private var statusItem: NSStatusItem?
    private var proxyMenuItem: NSMenuItem?
    private var signalSources: [DispatchSourceSignal] = []

    func applicationDidFinishLaunching(_ notification: Notification) {
        NSApp.setActivationPolicy(.regular)
        setupSignalHandlers()
        setupStatusItem()
        NSApp.activate(ignoringOtherApps: true)
    }

    /// 处理 SIGTERM/SIGINT/SIGHUP（例如 pkill、终端 Ctrl-C），退出前同步还原系统代理与代理端口。
    private func setupSignalHandlers() {
        for sig in [SIGTERM, SIGINT, SIGHUP] {
            signal(sig, SIG_IGN)
            let source = DispatchSource.makeSignalSource(signal: sig, queue: .main)
            source.setEventHandler {
                MainActor.assumeIsolated {
                    AppModel.shared.shutdownSync()
                }
                exit(0)
            }
            source.resume()
            signalSources.append(source)
        }
    }

    func applicationShouldTerminateAfterLastWindowClosed(_ sender: NSApplication) -> Bool {
        false
    }

    func applicationShouldHandleReopen(_ sender: NSApplication, hasVisibleWindows flag: Bool) -> Bool {
        if !flag {
            showMainWindow()
        }
        return true
    }

    func applicationWillTerminate(_ notification: Notification) {
        MainActor.assumeIsolated {
            AppModel.shared.shutdownSync()
        }
    }

    private func setupStatusItem() {
        let item = NSStatusBar.system.statusItem(withLength: NSStatusItem.variableLength)
        if let button = item.button {
            button.image = makeStatusBarIcon()
            button.toolTip = "GitSpeed"
        }
        let menu = NSMenu()
        menu.delegate = self

        let show = NSMenuItem(title: "显示 GitSpeed", action: #selector(showMainWindow), keyEquivalent: "")
        show.target = self
        menu.addItem(show)

        menu.addItem(.separator())

        let proxy = NSMenuItem(title: "开启系统代理", action: #selector(toggleSystemProxy), keyEquivalent: "")
        proxy.target = self
        menu.addItem(proxy)
        proxyMenuItem = proxy

        menu.addItem(.separator())

        let quit = NSMenuItem(title: "退出 GitSpeed", action: #selector(quitApp), keyEquivalent: "q")
        quit.target = self
        menu.addItem(quit)

        item.menu = menu
        statusItem = item
    }

    private func makeStatusBarIcon() -> NSImage? {
        guard let appIcon = NSApp.applicationIconImage else { return nil }
        let iconSize = NSSize(width: 18, height: 18)
        let image = NSImage(size: iconSize)
        image.lockFocus()
        appIcon.draw(in: NSRect(origin: .zero, size: iconSize), from: .zero, operation: .sourceOver, fraction: 1.0)
        image.unlockFocus()
        image.isTemplate = false
        return image
    }

    func menuWillOpen(_ menu: NSMenu) {
        MainActor.assumeIsolated {
            let model = AppModel.shared
            let on = model.systemProxyStatus?.enabledByUs ?? false
            proxyMenuItem?.title = on ? "关闭系统代理" : "开启系统代理"
            proxyMenuItem?.state = on ? .on : .off
        }
    }

    @objc private func showMainWindow() {
        NSApp.activate(ignoringOtherApps: true)
        if let window = NSApp.windows.first(where: { $0.canBecomeMain }) {
            window.makeKeyAndOrderFront(nil)
        } else {
            for window in NSApp.windows {
                window.makeKeyAndOrderFront(nil)
            }
        }
    }

    @objc private func toggleSystemProxy() {
        Task { @MainActor in
            let model = AppModel.shared
            model.setSystemProxy(!(model.systemProxyStatus?.enabledByUs ?? false))
        }
    }

    @objc private func quitApp() {
        NSApp.terminate(nil)
    }
}
