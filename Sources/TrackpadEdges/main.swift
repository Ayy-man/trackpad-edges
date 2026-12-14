// OWNER: app agent. Stub so the package builds.
import Foundation
import EdgeCore
import EdgeSystem

if CommandLine.arguments.contains("--diagnose") {
    exit(runDiagnostics(arguments: CommandLine.arguments))
}
print("app not built yet")
