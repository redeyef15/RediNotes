import SwiftUI

@main
struct RediNotesApp: App {
    @StateObject private var store = Store()

    var body: some Scene {
        WindowGroup("RediNotes") {
            ContentView()
                .environmentObject(store)
                .frame(minWidth: 900, minHeight: 600)
        }
    }
}
