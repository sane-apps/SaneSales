import SwiftUI

@main
struct SaneSalesWatchApp: App {
    @StateObject private var viewModel = WatchDashboardViewModel()
    @Environment(\.scenePhase) private var scenePhase

    init() {
        WatchSync.shared.start()
    }

    var body: some Scene {
        WindowGroup {
            WatchDashboardView(viewModel: viewModel)
                .preferredColorScheme(.dark)
                .task {
                    viewModel.refresh(useDemoIfEmpty: CommandLine.arguments.contains("--demo"))
                }
                .onReceive(NotificationCenter.default.publisher(for: WatchSync.didReceive).receive(on: RunLoop.main)) { _ in
                    viewModel.refresh()
                }
                .onChange(of: scenePhase) { _, phase in
                    // Raising the wrist on a new day must not show yesterday's sales as today's.
                    guard phase == .active else { return }
                    viewModel.refresh(
                        useDemoIfEmpty: viewModel.usingDemoData || CommandLine.arguments.contains("--demo")
                    )
                }
        }
    }
}
