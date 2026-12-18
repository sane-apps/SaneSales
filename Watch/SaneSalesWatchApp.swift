import SwiftUI

@main
struct SaneSalesWatchApp: App {
    @StateObject private var viewModel = WatchDashboardViewModel()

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
        }
    }
}
