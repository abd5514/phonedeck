import SwiftUI

/// One window per iPhone or Simulator: live screen through WebDriverAgent (or USB video),
/// with Vysor-style buttons down the right side.
struct IOSWindowView: View {
    @StateObject private var session: IOSSession
    @State private var window: NSWindow?
    @AppStorage(RailLabels.key) private var showLabels = false

    init(udid: String, name: String) {
        _session = StateObject(wrappedValue: IOSSession(udid: udid, name: name))
    }

    var body: some View {
        HStack(spacing: 0) {
            screen
            rail
        }
        .background(Theme.background)
        .background(WindowAccessor(window: $window))
        .onChange(of: window) { _, w in w?.rememberPlacement(id: session.udid) }
        .navigationTitle(session.deviceName)
        .toolbarBackground(Theme.background, for: .windowToolbar)
        .task { await session.start() }
        .onDisappear { session.stop() }
        // Leaving the window: new text copied on the phone goes to the Mac clipboard.
        .onReceive(NotificationCenter.default.publisher(for: NSWindow.didResignKeyNotification)) { note in
            if let window, note.object as? NSWindow === window { session.syncPhoneClipboardOnLeave() }
        }
        // Coming back to the window: new text copied on the Mac goes to the phone clipboard.
        .onReceive(NotificationCenter.default.publisher(for: NSWindow.didBecomeKeyNotification)) { note in
            if let window, note.object as? NSWindow === window { session.syncMacClipboardOnEnter() }
        }
        .onChange(of: session.state) { _, state in
            if state == .streaming { session.notePhoneClipboard() }
        }
        .onChange(of: session.screenSize) { _, size in window?.fitContent(to: size, side: Theme.railWidth(labels: showLabels)) }
        .onChange(of: showLabels) { _, on in
            window?.fitContent(to: session.screenSize, side: Theme.railWidth(labels: on), keepHeight: true)
        }
    }

    // MARK: Pieces

    private var screen: some View {
        ZStack(alignment: .bottom) {
            IOSScreenView(session: session)
            overlay.frame(maxWidth: .infinity, maxHeight: .infinity)
            if let notice = session.notice {
                NoticeView(text: notice).padding(.bottom, 16).transition(.opacity)
            }
        }
        .animation(.easeInOut(duration: 0.2), value: session.notice)
        .frame(minWidth: 160, minHeight: 200)
        .background(.black)
        .overlay(alignment: .topLeading) {
            if session.overWiFi {
                Label("Wi-Fi", systemImage: "wifi")
                    .font(.system(size: 10.5, weight: .semibold))
                    .padding(.horizontal, 7).padding(.vertical, 3)
                    .background(Capsule().fill(Theme.card.opacity(0.9)))
                    .foregroundStyle(Theme.accent)
                    .padding(8)
                    .help("Running over Wi-Fi: plug the cable back in for smooth video")
            }
        }
    }

    @ViewBuilder private var overlay: some View {
        switch session.state {
        case .streaming:
            EmptyView()
        case .idle, .connecting:
            VStack(spacing: 12) {
                ProgressView().tint(Theme.accent)
                if case .connecting(let step) = session.state {
                    Text(step).multilineTextAlignment(.center).foregroundStyle(Theme.muted)
                }
            }
            .padding()
        case .failed(let message):
            FailureView(message: message) { Task { await session.start() } }
        case .stopped:
            Text("Disconnected").foregroundStyle(Theme.muted)
        }
    }

    private var rail: some View {
        SideRail {
            RailButton(title: "Home (⌘H)", label: "Home", symbol: "circle") { session.home() }
            RailButton(title: "App switcher (⌘S)", label: "Switcher", symbol: "square.stack") { session.appSwitcher() }
            RailDivider()
            RailButton(title: "Notification Center (⌘N)", label: "Notifications", symbol: "bell") { session.pullDown(controlCenter: false) }
            RailButton(title: "Control Center (⇧⌘N)", label: "Control", symbol: "switch.2") { session.pullDown(controlCenter: true) }
            RailButton(title: "Lock / wake (⌘P)", label: "Lock", symbol: "lock") { session.toggleLock() }
            RailDivider()
            RailButton(title: "Paste the Mac's clipboard (⌘V)", label: "Paste", symbol: "doc.on.clipboard") { session.pasteMacClipboard() }
            RailButton(title: "Copy the iPhone's clipboard to the Mac (⌘C copies and sends in one go)",
                       label: "Copy", symbol: "doc.on.doc") { session.copyPhoneClipboardToMac() }
            RailButton(title: session.isRecording ? "Stop and save the recording (⇧⌘R)" : "Record the screen to the Desktop (⇧⌘R)",
                       label: session.isRecording ? "Stop" : "Record", symbol: session.isRecording ? "stop.circle.fill" : "record.circle",
                       isOn: session.isRecording, alarm: true) { session.toggleRecording() }
            if !session.isSimulator {
                RailButton(title: session.soundOnMac ? "Sound plays on the Mac (click: back to the phone)" : "Sound plays on the phone (click: play on the Mac)",
                           label: "Sound", symbol: session.soundOnMac ? "speaker.wave.2.fill" : "speaker.slash",
                           isOn: session.soundOnMac) { session.setSoundOnMac(!session.soundOnMac) }
            }
            PinRailButton(id: session.udid, window: window)
            if !session.isSimulator {
                RailDivider()
                RailButton(title: "Re-sign WebDriverAgent (needed every 7 days with a free Apple account)",
                           label: "Re-sign", symbol: "signature") { session.resign() }
            }
        }
    }
}
