import SwiftUI

@main
struct MiniApp: App {
    @State private var count = 0

    var body: some Scene {
        WindowGroup {
            Button("点了 \(count) 次") { count += 1 }
                .accessibilityIdentifier("mini.button")
        }
    }
}
