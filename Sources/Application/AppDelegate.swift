import AppKit

@MainActor
final class AppDelegate: NSObject, NSApplicationDelegate {
    private var coordinator: AppCoordinator?
    private var pendingOpenBatches: [[URL]] = []

    func applicationDidFinishLaunching(_ notification: Notification) {
        let coordinator = AppCoordinator()
        self.coordinator = coordinator
        if UserDefaults.standard.bool(forKey: "LightViewUITestEmptyWindow") {
            coordinator.openEmptyWindow()
        } else if let path = UserDefaults.standard.string(forKey: "LightViewUITestShowInfoPath") {
            coordinator.showInformationForTesting(path: path)
        } else if let path = UserDefaults.standard.string(forKey: "LightViewUITestOpenPath") {
            coordinator.open(URL(fileURLWithPath: path))
        } else if pendingOpenBatches.isEmpty {
            coordinator.openEmptyWindow()
        }
        pendingOpenBatches.forEach { coordinator.open($0) }
        pendingOpenBatches.removeAll()
        if UserDefaults.standard.bool(forKey: "LightViewUITestShowPreferences") {
            coordinator.showPreferences(nil)
        }
        NSApplication.shared.activate(ignoringOtherApps: true)
    }

    func applicationShouldTerminateAfterLastWindowClosed(_ sender: NSApplication) -> Bool {
        false
    }

    func application(_ application: NSApplication, open urls: [URL]) {
        if let coordinator {
            coordinator.open(urls)
        } else {
            pendingOpenBatches.append(urls)
        }
    }
}
