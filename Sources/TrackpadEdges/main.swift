// Trackpad Edges: slide along the trackpad's edges for volume and brightness, tap a corner to mute
// or play/pause.
//
//   TrackpadEdges                      the menu bar app
//   TrackpadEdges --diagnose ...       command line checks of the system layer
//   TrackpadEdges --selftest [--hold N]  scripted end-to-end check against the real machine
//   TrackpadEdges --watch [--seconds N]  dry run: what the gesture engine makes of your real touches

import AppKit
import EdgeCore
import EdgeSystem

if CommandLine.arguments.contains("--diagnose") {
    exit(runDiagnostics(arguments: CommandLine.arguments))
}

// A dry run only listens to the trackpads, so it needs no desktop session either.
if CommandLine.arguments.contains("--watch") {
    Watch.run(arguments: CommandLine.arguments)
}

// Everything past this point talks to the window server. A shell without access to it (a sandboxed
// terminal, an ssh session with nobody logged in) would hang inside those calls, so stop here instead.
guard CGSessionCopyCurrentDictionary() != nil else {
    FileHandle.standardError.write(Data("Trackpad Edges needs a logged-in desktop session; this shell has no access to one.\n".utf8))
    exit(2)
}

if CommandLine.arguments.contains("--selftest") {
    SelfTest.run(arguments: CommandLine.arguments)
}

// One copy only: two would each act on every gesture.
guard SingleInstance.claim() else { exit(0) }

let app = NSApplication.shared
let delegate = AppDelegate()
app.delegate = delegate
// No Dock icon. The bundle's LSUIElement says the same; this covers the bare binary too.
app.setActivationPolicy(.accessory)
app.run()
