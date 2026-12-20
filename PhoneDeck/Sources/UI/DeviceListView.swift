import SwiftUI

/// The main window: every phone, emulator and Simulator as a card with a "View" button.
struct DeviceListView: View {
    @EnvironmentObject private var manager: DeviceManager
    @Environment(\.openWindow) private var openWindow
    /// Real phones that test scripts may drive (see ScriptAccess).
    @AppStorage(ScriptAccess.defaultsKey) private var scriptDevices = ""
    /// Result of the last Wi-Fi connect / disconnect, shown under the list.
    @State private var wifiMessage: String?
    @State private var wifiBusy = false

    private var phones: [Device] { manager.devices.filter { $0.kind == .phone } }
    private var virtual: [Device] { manager.devices.filter { $0.kind != .phone } }

    var body: some View {
        VStack(spacing: 0) {
            header
            Rectangle().fill(Theme.stroke).frame(height: 1)
            content
            footer
        }
        .background(Theme.background)
        .foregroundStyle(Theme.text)
        .toolbar(removing: .title)
        .toolbarBackground(Theme.sky1, for: .windowToolbar)
        .task {
            // Refresh now and every 3 seconds while the window is open.
            while !Task.isCancelled {
                await manager.refresh()
                try? await Task.sleep(for: .seconds(3))
            }
        }
    }

    // MARK: Pieces

    private var header: some View {
        HStack(spacing: 12) {
            ZStack {
                RoundedRectangle(cornerRadius: 9).fill(Theme.sun)
                Image(systemName: "rectangle.portrait.on.rectangle.portrait.angled.fill")
                    .font(.system(size: 15, weight: .semibold))
                    .foregroundStyle(Theme.sunInk)
            }
            .frame(width: 32, height: 32)
            VStack(alignment: .leading, spacing: 1) {
                Text("PhoneDeck").font(.system(size: 17, weight: .bold))
                Text(summary).font(.system(size: 12)).foregroundStyle(Theme.muted)
            }
            Spacer()
            Button {
                Task { await manager.refresh() }
            } label: {
                Label("Refresh", systemImage: "arrow.clockwise")
            }
            .buttonStyle(SecondaryButtonStyle())
            .disabled(manager.isRefreshing)
        }
        .padding(.horizontal, 20).padding(.vertical, 14)
        .background(LinearGradient(colors: [Theme.sky1, Theme.sky2], startPoint: .top, endPoint: .bottom))
    }

    private var summary: String {
        let n = manager.devices.count
        return n == 0 ? "No devices yet" : "\(n) device\(n == 1 ? "" : "s") ready · scripts on http://127.0.0.1:7777"
    }

    @ViewBuilder private var content: some View {
        if manager.devices.isEmpty && !manager.hasLoaded {
            ProgressView("Looking for devices…")
                .tint(Theme.accent)
                .frame(maxWidth: .infinity, maxHeight: .infinity)
        } else if manager.devices.isEmpty {
            VStack(spacing: 10) {
                Image(systemName: "iphone.slash").font(.system(size: 34)).foregroundStyle(Theme.accent)
                Text("No devices").font(.system(size: 15, weight: .semibold))
                Text("Plug in your Android phone or iPhone, start an emulator, or boot a Simulator.")
                    .font(.system(size: 12)).foregroundStyle(Theme.muted)
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
        } else {
            ScrollView {
                VStack(alignment: .leading, spacing: 18) {
                    if !phones.isEmpty { section("Phones", phones) }
                    if !virtual.isEmpty { section("Emulators & Simulators", virtual) }
                }
                .padding(20)
            }
        }
    }

    private func section(_ title: String, _ devices: [Device]) -> some View {
        VStack(alignment: .leading, spacing: 8) {
            Text(title.uppercased())
                .font(.system(size: 11, weight: .semibold))
                .tracking(0.8)
                .foregroundStyle(Theme.muted)
            ForEach(devices) { d in card(d) }
        }
    }

    private struct Note: Hashable { let text: String, symbol: String, warning: Bool }

    @ViewBuilder private var footer: some View {
        let notes = manager.problems.map { Note(text: $0, symbol: "exclamationmark.triangle.fill", warning: true) }
            + (wifiMessage.map { [Note(text: $0, symbol: "wifi", warning: false)] } ?? [])
        if !notes.isEmpty {
            VStack(alignment: .leading, spacing: 4) {
                ForEach(notes, id: \.self) { note in
                    Label(note.text, systemImage: note.symbol)
                        .font(.system(size: 12))
                        .foregroundStyle(note.warning ? Theme.warning : Theme.accent)
                }
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            .padding(.horizontal, 20).padding(.vertical, 10)
            .background(Theme.background2)
        }
    }

    // MARK: Card

    private func card(_ d: Device) -> some View {
        DeviceCard {
            HStack(spacing: 14) {
                ZStack {
                    RoundedRectangle(cornerRadius: 10).fill(Theme.accentSoft)
                    Image(systemName: icon(for: d))
                        .font(.system(size: 19, weight: .medium))
                        .foregroundStyle(Theme.accent)
                }
                .frame(width: 44, height: 44)

                VStack(alignment: .leading, spacing: 3) {
                    Text(d.name).font(.system(size: 14, weight: .semibold)).lineLimit(1)
                    HStack(spacing: 6) {
                        Text(subtitle(for: d))
                        statusPill(d)
                    }
                    .font(.system(size: 12))
                    .foregroundStyle(Theme.muted)
                }

                Spacer(minLength: 12)

                if d.kind == .phone {
                    Toggle(isOn: Binding(
                        get: { scriptDevices.split(separator: ",").contains(Substring(d.id)) },
                        set: { ScriptAccess.set(d.id, allowed: $0) })) {
                        Text("Scripts").font(.system(size: 12)).foregroundStyle(Theme.muted)
                    }
                    .toggleStyle(.switch)
                    .controlSize(.mini)
                    .tint(Theme.accent)
                    .help("Let test scripts drive this real phone through http://127.0.0.1:7777")
                } else {
                    Label("Scripts", systemImage: "checkmark")
                        .font(.system(size: 12)).foregroundStyle(Theme.muted)
                        .help("Emulators and Simulators can always be driven by test scripts")
                }

                if d.platform == .android, d.kind == .phone, d.detail == "device" {
                    if d.isWiFi {
                        Button("Unlink") { wifi { await DeviceManager.disconnectWiFi(d.id) } }
                            .buttonStyle(SecondaryButtonStyle())
                            .help("Stop using this phone over Wi-Fi")
                    } else {
                        Button { wifi { await DeviceManager.connectOverWiFi(d.id) } } label: {
                            Label("Wi-Fi", systemImage: "wifi")
                        }
                        .buttonStyle(SecondaryButtonStyle())
                        .help("Also connect over Wi-Fi, so the cable can be unplugged. "
                              + "The phone and the Mac must be on the same network; "
                              + "adb listens on the network until the phone restarts.")
                    }
                }

                Button("View") { open(d) }
                    .buttonStyle(PrimaryButtonStyle())
                    .disabled(d.platform == .android && d.detail != "device")
                    .help(viewHelp(d))
            }
            .disabled(wifiBusy && d.platform == .android)
        }
    }

    private func statusPill(_ d: Device) -> some View {
        let ok = d.platform == .ios || d.detail == "device"
        let text = d.platform == .android ? (ok ? (d.isWiFi ? "Wi-Fi" : (d.kind == .phone ? "USB" : "running")) : d.detail)
                                          : d.detail
        return Text(text)
            .font(.system(size: 10.5, weight: .semibold))
            .padding(.horizontal, 6).padding(.vertical, 1.5)
            .background(Capsule().fill(ok ? Theme.accentSoft : Theme.warning.opacity(0.18)))
            .foregroundStyle(ok ? Theme.accent : Theme.warning)
    }

    private func subtitle(for d: Device) -> String {
        "\(d.platform.rawValue) \(d.kind.rawValue.lowercased())"
    }

    private func viewHelp(_ d: Device) -> String {
        switch (d.platform, d.kind) {
        case (.android, _): d.detail == "device" ? "Show and control this device" : "Allow USB debugging on the phone first"
        case (.ios, .simulator): "Show and control this Simulator (starts WebDriverAgent in it if needed)"
        default: "Show and control this iPhone (starts WebDriverAgent if needed)"
        }
    }

    private func open(_ d: Device) {
        openWindow(id: d.platform == .android ? "android" : "ios", value: DeviceWindowID(serial: d.id, name: d.name))
    }

    private func wifi(_ action: @escaping () async -> String) {
        wifiBusy = true
        wifiMessage = "Working…"
        Task {
            wifiMessage = await action()
            wifiBusy = false
            await manager.refresh()
        }
    }

    private func icon(for d: Device) -> String {
        switch (d.platform, d.kind) {
        case (.ios, .simulator): return "ipad.and.iphone"
        case (.ios, _): return "iphone"
        case (.android, .emulator): return "desktopcomputer"
        case (.android, _): return d.isWiFi ? "wifi" : "smartphone"
        }
    }
}

/// A rounded card that lightens a little under the pointer.
private struct DeviceCard<Content: View>: View {
    @ViewBuilder let content: Content
    @State private var hovering = false

    var body: some View {
        content
            .padding(.horizontal, 14).padding(.vertical, 12)
            .background(RoundedRectangle(cornerRadius: 12).fill(hovering ? Theme.cardHover : Theme.card))
            .overlay(RoundedRectangle(cornerRadius: 12).stroke(hovering ? Theme.accent.opacity(0.45) : Theme.stroke))
            .shadow(color: Theme.shadow, radius: hovering ? 9 : 5, y: hovering ? 4 : 2)
            .onHover { hovering = $0 }
    }
}
