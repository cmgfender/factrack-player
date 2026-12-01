import SwiftUI
import Factrack

@main
struct FactrackPlayerApp: App {
    @State private var app = AppModel()

    var body: some Scene {
        WindowGroup {
            RootView()
                .environment(app)
        }
    }
}

struct RootView: View {
    @Environment(AppModel.self) private var app
    private let args = ProcessInfo.processInfo.arguments

    var body: some View {
        if args.contains("-demo") {
            DemoPlayerScreen()
        } else if args.contains("-demo-notes") {
            NavigationStack { DemoNotesView() }
        } else if app.accountToken == nil {
            SignInView()
        } else if app.server == nil {
            ServerPickerView()
        } else {
            HomeView()
        }
    }
}
