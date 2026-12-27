import AppKit
import SwiftUI
import SFCore

// `--render <folder>` draws every screen to PNG files with simulated data and exits. Used to check the layout.
if let i = CommandLine.arguments.firstIndex(of: "--render"), i + 1 < CommandLine.arguments.count {
    Render.run(CommandLine.arguments[i + 1])
} else {
    FuturesApp.main()
}

struct FuturesApp: App {
    @NSApplicationDelegateAdaptor(AppDelegate.self) var delegate
    @State private var model = AppModel.shared
    var body: some Scene {
        Window("Futures AI", id: "main") { MainView().environment(model).themed().frame(minWidth: 980, minHeight: 700) }
            .defaultSize(width: 1080, height: 940)
        Window("التفاصيل", id: "details") { DetailsView().environment(model).themed().frame(minWidth: 820, minHeight: 560) }
            .defaultSize(width: 940, height: 680)
        Settings { SettingsView().environment(model).themed().frame(width: 700, height: 600) }
    }
}
final class AppDelegate: NSObject, NSApplicationDelegate {
    private var activity: NSObjectProtocol?
    func applicationDidFinishLaunching(_ n: Notification) {
        NSApp.appearance = NSAppearance(named: .aqua)
        // Keeps the engines at full speed while the window is hidden. The Mac may still sleep.
        activity = ProcessInfo.processInfo.beginActivity(options: .userInitiatedAllowingIdleSystemSleep, reason: "Market data")
        AppModel.shared.start()
    }
    func applicationShouldTerminateAfterLastWindowClosed(_ s: NSApplication) -> Bool { false }
    func applicationWillTerminate(_ n: Notification) { AppModel.shared.hub.stop() }
}
