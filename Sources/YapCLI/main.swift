import Darwin
import Foundation

do {
    try await YapCLIRunner.run(arguments: Array(CommandLine.arguments.dropFirst()))
} catch let error as CLIError {
    YapCLIRunner.writeStderr("Error: \(error.localizedDescription)\n")
    if case .usage = error {
        YapCLIRunner.writeStderr("\n\(YapCLIRunner.usageText)\n")
    }
    exit(error.exitCode)
} catch {
    YapCLIRunner.writeStderr("Error: \(error.localizedDescription)\n")
    exit(1)
}
