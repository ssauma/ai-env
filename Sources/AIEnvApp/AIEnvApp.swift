import AIEnvCore
import AppKit
import SwiftUI

final class AIEnvAppDelegate: NSObject, NSApplicationDelegate {
    func applicationDidFinishLaunching(_ notification: Notification) {
        if NSApp.activationPolicy() != .regular {
            NSApp.setActivationPolicy(.regular)
        }
        if let iconURL = Bundle.main.url(forResource: "AppIcon", withExtension: "icns"),
           let iconImage = NSImage(contentsOf: iconURL) {
            NSApp.applicationIconImage = iconImage
        }
        NSApp.activate(ignoringOtherApps: true)
    }
}

@main
struct AIEnvApp: App {
    @NSApplicationDelegateAdaptor(AIEnvAppDelegate.self) private var appDelegate
    @State private var store = AppStore()

    var body: some Scene {
        WindowGroup("AIEnv") {
            ContentView(store: store)
                .frame(minWidth: 1120, minHeight: 740)
                .task {
                    await store.refreshAll()
                    await store.checkForAppUpdates(silent: true)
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

                Button("Check for Updates...") {
                    store.showingUpdateSheet = true
                    Task { await store.checkForAppUpdates(silent: true) }
                }
                .keyboardShortcut("u", modifiers: .command)
            }
        }
    }
}
