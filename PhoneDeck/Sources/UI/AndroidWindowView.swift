import SwiftUI
import UniformTypeIdentifiers

/// One window per Android device: live screen, toolbar, drag-and-drop.
struct AndroidWindowView: View {
    @StateObject private var session: ScrcpySession
    @State private var window: NSWindow?
    @AppStorage(RailLabels.key) private var showLabels = false
    @State private var dropTargeted = false

    init(serial: String, name: String) {
        _session = StateObject(wrappedValue: ScrcpySession(serial: serial, name: name))
    }

    var body: some View {
        HStack(spacing: 0) {
            screen
            rail
        }
        .background(Theme.background)
        .background(WindowAccessor(window: $window))
        .onChange(of: window) { _, w in w?.rememberPlacement(id: session.serial) }
        .onDrop(of: [.fileURL], isTargeted: $dropTargeted) { providers in
            Task { await session.handleDrop(await Self.fileURLs(from: providers)) }
            return true
        }
        .navigationTitle(session.deviceName)
        .toolbarBackground(Theme.background, for: .windowToolbar)
        .task { await session.start() }
        .onDisappear { session.stop() }
        .onChange(of: session.videoSize) { _, size in window?.fitContent(to: size, side: Theme.railWidth(labels: showLabels)) }
        .onChange(of: showLabels) { _, on in
            window?.fitContent(to: session.videoSize, side: Theme.railWidth(labels: on), keepHeight: true)
        }
    }

    // MARK: Pieces

    /// The phone's screen with its status, drop highlight and notices on top.
    private var screen: some View {
        ZStack {
            AndroidScreenView(session: session)
            overlay
        }
        .frame(minWidth: 160, minHeight: 200)
        .background(.black)
        .overlay {
            if dropTargeted {
                RoundedRectangle(cornerRadius: 8).stroke(Theme.accent, lineWidth: 3).padding(2)
            }
        }
        .overlay(alignment: .bottom) {
            if let notice = session.notice {
                NoticeView(text: notice).padding(.bottom, 16).transition(.opacity)
            }
        }
        .animation(.easeInOut(duration: 0.2), value: session.notice)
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

    /// Vysor-style buttons down the right side of the screen.
    private var rail: some View {
        SideRail {
            RailButton(title: "Back (right-click, ⌘B)", label: "Back", symbol: "chevron.backward") { session.pressBack() }
            RailButton(title: "Home (⌘H)", label: "Home", symbol: "circle") { session.pressKey(AndroidKey.home) }
            RailButton(title: "Recent apps (⌘S)", label: "Recents", symbol: "square.on.square") { session.pressKey(AndroidKey.appSwitch) }
            RailDivider()
            RailButton(title: "Volume up (⌘↑)", label: "Vol +", symbol: "speaker.plus") { session.pressKey(AndroidKey.volumeUp) }
            RailButton(title: "Volume down (⌘↓)", label: "Vol −", symbol: "speaker.minus") { session.pressKey(AndroidKey.volumeDown) }
            RailButton(title: "Rotate (⌘R)", label: "Rotate", symbol: "rotate.right") { session.send(ControlMessage.rotate()) }
            RailButton(title: "Notifications (⌘N; ⇧⌘N closes)", label: "Notifications", symbol: "bell") { session.send(ControlMessage.expandNotifications()) }
            RailButton(title: "Screen on / off (⌘P)", label: "Power", symbol: "power") { session.pressPower() }
            RailDivider()
            RailButton(title: "Screenshot to Desktop", label: "Screenshot", symbol: "camera") { Task { await session.saveScreenshot() } }
            RailButton(title: session.isRecording ? "Stop and save the recording (⇧⌘R)" : "Record the screen to the Desktop (⇧⌘R)",
                       label: session.isRecording ? "Stop" : "Record", symbol: session.isRecording ? "stop.circle.fill" : "record.circle",
                       isOn: session.isRecording, alarm: true) { session.toggleRecording() }
            RailButton(title: session.soundOnMac ? "Sound plays on the Mac (click: back to the phone)" : "Sound plays on the phone (click: play on the Mac)",
                       label: "Sound", symbol: session.soundOnMac ? "speaker.wave.2.fill" : "speaker.slash",
                       isOn: session.soundOnMac) { session.setSoundOnMac(!session.soundOnMac) }
            PinRailButton(id: session.serial, window: window)
        }
    }

    private static func fileURLs(from providers: [NSItemProvider]) async -> [URL] {
        var urls: [URL] = []
        for p in providers where p.hasItemConformingToTypeIdentifier(UTType.fileURL.identifier) {
            if let url = try? await p.loadItem(forTypeIdentifier: UTType.fileURL.identifier) as? URL {
                urls.append(url)
            } else if let data = try? await p.loadItem(forTypeIdentifier: UTType.fileURL.identifier) as? Data,
                      let url = URL(dataRepresentation: data, relativeTo: nil) {
                urls.append(url)
            }
        }
        return urls
    }
}
