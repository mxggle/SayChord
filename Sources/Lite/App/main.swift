import AppKit

let app = NSApplication.shared
app.setActivationPolicy(.accessory)
if CommandLine.arguments.count > 2, CommandLine.arguments[1].hasPrefix("--") {
    Task { @MainActor in
        _ = await CommandLineChecks.run(CommandLine.arguments)
        exit(0)
    }
    app.run()
} else {
    let delegate = AppDelegate()
    app.delegate = delegate
    app.run()
}
