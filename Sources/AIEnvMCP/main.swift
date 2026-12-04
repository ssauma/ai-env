import AIEnvCore
import Foundation

private func parseArgs(_ args: [String]) -> (home: URL, rulesetDir: URL?, backupDir: URL, cliArgs: [String]?, showHelp: Bool) {
    var home = FileManager.default.homeDirectoryForCurrentUser
    var rulesetDir: URL?
    var backupDir = SnapshotService.defaultBackupRoot
    var cliArgs: [String]?
    var showHelp = false

    var i = 0
    while i < args.count {
        let arg = args[i]
        switch arg {
        case "--home" where i + 1 < args.count:
            home = URL(fileURLWithPath: args[i + 1], isDirectory: true)
            i += 2
        case "--ruleset-dir" where i + 1 < args.count:
            rulesetDir = URL(fileURLWithPath: args[i + 1], isDirectory: true)
            i += 2
        case "--backup-dir" where i + 1 < args.count:
            backupDir = URL(fileURLWithPath: args[i + 1], isDirectory: true)
            i += 2
        case "--cli":
            cliArgs = Array(args[(i + 1)...])
            i = args.count
        case "--stdio":
            i += 1
        case "-h", "--help":
            showHelp = true
            i += 1
        default:
            i += 1
        }
    }

    return (home, rulesetDir, backupDir, cliArgs, showHelp)
}

let parsed = parseArgs(Array(CommandLine.arguments.dropFirst()))

if parsed.showHelp {
    let help = """
    ai-env-mcp — AIEnv MCP stdio server & CLI inspector

    Usage:
      ai-env-mcp [--stdio] [--home <dir>] [--ruleset-dir <dir>] [--backup-dir <dir>]
      ai-env-mcp [--home <dir>] --cli <subcommand> [options]

    Run `ai-env-mcp --cli help` for CLI subcommands.
    """
    print(help)
    exit(0)
}

let rulesetManager = RulesetManager(storageDirectory: parsed.rulesetDir)
let scanner = ScannerService(homeDirectory: parsed.home)
let snapshotService = SnapshotService(homeDirectory: parsed.home)
let server = AIEnvMCPServer(
    rulesetManager: rulesetManager,
    scanner: scanner,
    snapshotService: snapshotService,
    backupRoot: parsed.backupDir
)

if let cliArgs = parsed.cliArgs {
    let (exitCode, output) = server.executeCLI(arguments: cliArgs)
    if exitCode == 0 {
        print(output, terminator: output.hasSuffix("\n") ? "" : "\n")
    } else {
        FileHandle.standardError.write(Data((output + "\n").utf8))
    }
    exit(exitCode)
}

// Default: MCP JSON-RPC 2.0 over stdio
while let line = readLine(strippingNewline: true) {
    if let response = server.handleRequestLine(line) {
        if let data = (response + "\n").data(using: .utf8) {
            FileHandle.standardOutput.write(data)
            fflush(stdout)
        }
    }
}
