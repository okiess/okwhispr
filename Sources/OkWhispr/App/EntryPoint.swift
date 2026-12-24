import Foundation

/// Starts either a command line mode or the menu bar app.
///
/// The command line modes must not create the SwiftUI app: its Settings scene
/// creates `AppState`, which loads the speech model in the background. A
/// self-test that exits during that load crashes inside MLX.
@main
enum EntryPoint {
    static func main() {
        if TranscribeCLI.launchIfRequested(CommandLine.arguments) {
            runUntilExit()
        }
        OkWhisprApp.main()
    }

    /// The modes call `exit` when they are done. The run loop delivers the
    /// events of the hotkey tap; the port only keeps it from returning at once.
    private static func runUntilExit() -> Never {
        RunLoop.main.add(Port(), forMode: .default)
        while true {
            RunLoop.main.run(mode: .default, before: .distantFuture)
        }
    }
}
