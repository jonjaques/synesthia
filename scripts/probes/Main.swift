import SwiftUI

@main
enum Main {
    /// Behind the window of a Player the app would otherwise be slowed down, and what it says about
    /// how late things come would be wrong.
    private static let activity = ProcessInfo.processInfo.beginActivity(
        options: .userInitiatedAllowingIdleSystemSleep, reason: "Measuring")

    static func main() {
        _ = activity
        MadeUpPlayer.start()
        if UserDefaults.standard.bool(forKey: "check") {
            Check.start()
        } else {
            ProbesApp.main()
        }
    }
}

struct ProbesApp: App {
    @State private var notebook = Notebook()
    @State private var tap = TapProbe()
    @State private var events = EventsProbe()
    @State private var notifications = NotificationsProbe()
    @State private var ear = EarProbe()
    @State private var clock = ClockProbe()
    @State private var page: PageID? = .tap

    /// In the order of the README.
    enum PageID: String, CaseIterable, Identifiable {
        case tap = "Tap"
        case events = "Apple Events"
        case notifications = "Notifications"
        case ear = "Ear"
        case clock = "Clock"
        case cost = "Cost"
        var id: Self { self }
        var symbol: String {
            switch self {
            case .tap: "waveform"
            case .events: "arrow.left.arrow.right"
            case .notifications: "bell"
            case .ear: "ear"
            case .clock: "metronome"
            case .cost: "gauge"
            }
        }
    }

    var body: some Scene {
        Window("Synesthia Probes, \(Variant.name)", id: "main") {
            NavigationSplitView {
                List(PageID.allCases, selection: $page) { Label($0.rawValue, systemImage: $0.symbol) }
                    .navigationSplitViewColumnWidth(180)
            } detail: {
                switch page ?? .tap {
                case .tap: TapPage(probe: tap)
                case .events: EventsPage(probe: events)
                case .notifications: NotificationsPage(probe: notifications)
                case .ear: EarPage(probe: ear)
                case .clock: ClockPage(probe: clock)
                case .cost: CostPage()
                }
            }
            .toolbar {
                Button("Copy Results", systemImage: "doc.on.doc") { notebook.copy() }
                    .labelStyle(.titleAndIcon)
                Button("Show File", systemImage: "folder") { notebook.showFile() }
            }
            .environment(notebook)
            .frame(minWidth: 820, minHeight: 640)
            .onReceive(NotificationCenter.default.publisher(for: NSApplication.willTerminateNotification)) {
                _ in
                clock.cancel()
                tap.stop(in: notebook)
            }
        }
        .defaultSize(width: 920, height: 760)
    }
}
