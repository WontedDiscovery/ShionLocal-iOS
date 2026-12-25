import SwiftUI

@main
struct ShionLocalApp: App {
    @State private var store: AppStore
    @State private var modelManager = ModelManager()
    @State private var engine = EngineController()
    private let initialTab: AppTab
    private let forceOnboarding: Bool

    init() {
        let arguments = ProcessInfo.processInfo.arguments
        let demo = arguments.contains("-demo")
        _store = State(initialValue: AppStore(demoMode: demo))
        if arguments.contains("-models") {
            initialTab = .models
        } else if arguments.contains("-memory") {
            initialTab = .memory
        } else if arguments.contains("-settings") {
            initialTab = .settings
        } else {
            initialTab = .chat
        }
        forceOnboarding = arguments.contains("-onboarding")
    }

    var body: some Scene {
        WindowGroup {
            ContentView(initialTab: initialTab, forceOnboarding: forceOnboarding)
                .environment(store)
                .environment(modelManager)
                .environment(engine)
        }
    }
}
