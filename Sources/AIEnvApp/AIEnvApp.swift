import AIEnvCore
import AppKit
import SwiftUI

final class AIEnvAppDelegate: NSObject, NSApplicationDelegate {
    private var closeObserver: NSObjectProtocol?

    func applicationDidFinishLaunching(_ notification: Notification) {
        if NSApp.activationPolicy() != .regular {
            NSApp.setActivationPolicy(.regular)
        }
        if let iconURL = Bundle.main.url(forResource: "AppIcon", withExtension: "icns"),
           let iconImage = NSImage(contentsOf: iconURL) {
            NSApp.applicationIconImage = iconImage
        }

        closeObserver = NotificationCenter.default.addObserver(
            forName: NSWindow.willCloseNotification,
            object: nil,
            queue: .main
        ) { _ in
            Task { @MainActor in
                // Defer briefly until the closing window is no longer visible
                try? await Task.sleep(for: .milliseconds(120))
                let defaults = UserDefaults.standard
                let showMenuBar = (defaults.object(forKey: AppStore.showMenuBarIconDefaultsKey) as? Bool) ?? true
                let hideDock = defaults.bool(forKey: AppStore.hideDockWhenClosedDefaultsKey)
                guard showMenuBar && hideDock else { return }

                let hasRegularVisible = NSApp.windows.contains { win in
                    win.isVisible && !(win is NSPanel) && win.canBecomeMain
                }
                if !hasRegularVisible {
                    NSApp.setActivationPolicy(.accessory)
                }
            }
        }

        NSApp.activate(ignoringOtherApps: true)
    }

    func applicationShouldTerminateAfterLastWindowClosed(_ sender: NSApplication) -> Bool {
        let defaults = UserDefaults.standard
        if let stored = defaults.object(forKey: AppStore.showMenuBarIconDefaultsKey) as? Bool {
            return !stored
        }
        // Keep app resident in status bar by default
        return false
    }

    func applicationShouldHandleReopen(_ sender: NSApplication, hasVisibleWindows flag: Bool) -> Bool {
        if NSApp.activationPolicy() != .regular {
            NSApp.setActivationPolicy(.regular)
        }
        NSApp.activate(ignoringOtherApps: true)
        if !flag {
            for win in sender.windows where !(win is NSPanel) && win.canBecomeMain {
                win.makeKeyAndOrderFront(nil)
                break
            }
        }
        return true
    }
}

@main
struct AIEnvApp: App {
    @NSApplicationDelegateAdaptor(AIEnvAppDelegate.self) private var appDelegate
    @State private var store = AppStore()
    @Environment(\.openWindow) private var openWindow

    var body: some Scene {
        Window("AIEnv", id: "main") {
            ContentView(store: store)
                .frame(minWidth: 1120, minHeight: 740)
                .task {
                    await store.ensureInitialScanLoaded()
                }
        }
        .defaultSize(width: 1320, height: 840)
        .commands {
            CommandGroup(replacing: .newItem) {}
            CommandMenu("AIEnv") {
                Button("Rescan Local Configurations") {
                    Task { await store.refreshAll() }
                }
                .keyboardShortcut("r", modifiers: .command)

                Button("Quick Backup...") {
                    store.showingQuickBackupSheet = true
                }
                .keyboardShortcut("b", modifiers: .command)

                Divider()

                Toggle("Show Status Bar Icon", isOn: $store.showMenuBarIcon)
                Toggle("Hide Dock Icon When Window Closed", isOn: $store.hideDockWhenClosed)
                    .disabled(!store.showMenuBarIcon)
                Toggle("Watch Config Changes", isOn: $store.watchForChanges)

                Divider()

                Button("Check for Updates...") {
                    store.showingUpdateSheet = true
                    Task { await store.checkForAppUpdates(silent: true) }
                }
                .keyboardShortcut("u", modifiers: .command)
            }
        }

        MenuBarExtra(isInserted: $store.showMenuBarIcon) {
            MenuBarPopoverView(store: store) {
                openMainAppWindow()
            }
        } label: {
            HStack(spacing: 4) {
                Image(nsImage: MenuBarIconRenderer.statusBarImage())
                if store.unreadChangeCount > 0 {
                    Text("+\(store.unreadChangeCount)")
                        .font(.caption2.monospacedDigit().weight(.bold))
                } else if store.allDiagnostics.count > 0 {
                    Text("\(store.allDiagnostics.count)")
                        .font(.caption2.monospacedDigit())
                }
            }
        }
        .menuBarExtraStyle(.window)
    }

    @MainActor
    private func openMainAppWindow() {
        if NSApp.activationPolicy() != .regular {
            NSApp.setActivationPolicy(.regular)
        }
        openWindow(id: "main")
        NSApp.activate(ignoringOtherApps: true)
    }
}
