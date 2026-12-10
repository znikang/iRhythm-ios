import SwiftUI

@main
struct iRhythmApp: App {
    @State private var model = RhythmModel()

    var body: some Scene {
        WindowGroup {
            MainView()
                .environment(model)
                .preferredColorScheme(.light)
        }
    }
}
