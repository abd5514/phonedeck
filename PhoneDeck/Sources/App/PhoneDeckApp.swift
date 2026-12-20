import SwiftUI

/// Identifies which phone a window shows.
struct DeviceWindowID: Codable, Hashable {
    let serial: String
    let name: String
}

@main
struct PhoneDeckApp: App {
    @StateObject private var devices = DeviceManager()

    init() {
        // Local API for test scripts on http://127.0.0.1:7777 (this Mac only).
        LocalAPIServer.shared.start()
    }

    var body: some Scene {
        WindowGroup("PhoneDeck", id: "devices") {
            DeviceListView()
                .environmentObject(devices)
                .frame(minWidth: 640, minHeight: 380)
                                .tint(Theme.accent)
                                .preferredColorScheme(.light)
        }
        .defaultSize(width: 900, height: 560)

        // One window per Android device; opening the same device again focuses its window.
        WindowGroup("Android", id: "android", for: DeviceWindowID.self) { $id in
            if let id {
                AndroidWindowView(serial: id.serial, name: id.name)
                                        .tint(Theme.accent)
                                        .preferredColorScheme(.light)
            }
        }
        .defaultSize(width: 420, height: 800)

        // One window per real iPhone (WebDriverAgent).
        WindowGroup("iPhone", id: "ios", for: DeviceWindowID.self) { $id in
            if let id {
                IOSWindowView(udid: id.serial, name: id.name)
                                        .tint(Theme.accent)
                                        .preferredColorScheme(.light)
            }
        }
        .defaultSize(width: 410, height: 780)
    }
}
