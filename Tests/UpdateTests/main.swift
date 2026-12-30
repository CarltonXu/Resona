import Foundation

enum CaptureError: Error {
    case message(String)
}

@main
@MainActor
struct UpdateReplacementTests {
    static func main() throws {
        let root = URL(fileURLWithPath: CommandLine.arguments[1], isDirectory: true)
        let tools = root.appendingPathComponent("tools")
        try FileManager.default.createDirectory(at: tools, withIntermediateDirectories: true)
        try stub("sleep", script: "exit 0", in: tools)
        try stub("hdiutil", script: "echo detach >> \"$CALLS\"", in: tools)
        try stub("open", script: "echo \"open $*\" >> \"$CALLS\"", in: tools)
        try stub("ditto", script: """
            /bin/cp -R "$1" "$2" || exit 1
            [ "$MODE" != copyFailure ]
            """, in: tools)
        try stub("mv", script: """
            case "$MODE:$2" in
              promoteFailure:*/next.app|rollbackFailure:*/next.app|rollbackFailure:*/previous.app) exit 1 ;;
            esac
            exec /bin/mv "$@"
            """, in: tools)

        checkBusyRestart(in: root)
        try run("liveProcess", in: root, tools: tools, expectedStatus: 75)
        try run("unconfirmedQuit", in: root, tools: tools, expectedStatus: 76)
        try run("success", in: root, tools: tools, expectedStatus: 0)
        try run("copyFailure", in: root, tools: tools, expectedStatus: 1)
        try run("promoteFailure", in: root, tools: tools, expectedStatus: 1)
        try run("rollbackFailure", in: root, tools: tools, expectedStatus: 77)
        print("PASS: update waits for confirmed exit, stages safely, and preserves the previous bundle on failure")
    }

    private static func checkBusyRestart(in root: URL) {
        let updater = UpdateService()
        let release = AppReleaseInfo(tagName: "v0.18.0", version: "0.18.0", title: "Test", notes: "",
                                     publishedAt: nil, htmlURL: root, downloadURL: nil,
                                     assetName: nil, assetSize: 0, checksumURL: nil)
        let ready = UpdateState.readyToRestart(info: release, appInDMG: root.appendingPathComponent("update.app"),
                                               mountPoint: root, dmgURL: root.appendingPathComponent("update.dmg"))
        updater.state = ready
        updater.confirmRestartAndApply(canRestart: false)
        precondition(updater.state == ready && !updater.isRestartPending, "Busy restart armed the update helper")
    }

    private static func stub(_ name: String, script: String, in tools: URL) throws {
        let file = tools.appendingPathComponent(name)
        try ("#!/bin/sh\n" + script + "\n").write(to: file, atomically: true, encoding: .utf8)
        try FileManager.default.setAttributes([.posixPermissions: 0o700], ofItemAtPath: file.path)
    }

    private static func run(_ mode: String, in root: URL, tools: URL, expectedStatus: Int32) throws {
        let files = FileManager.default
        let scenario = root.appendingPathComponent(mode)
        let installed = scenario.appendingPathComponent("Installed Resona.app")
        let mount = scenario.appendingPathComponent("Mounted Disk")
        let replacement = mount.appendingPathComponent("Resona.app")
        let dmg = scenario.appendingPathComponent("update.dmg")
        let marker = scenario.appendingPathComponent("quit")
        let calls = scenario.appendingPathComponent("calls")
        for directory in [installed, replacement] {
            try files.createDirectory(at: directory, withIntermediateDirectories: true)
        }
        try "old".write(to: installed.appendingPathComponent("version"), atomically: true, encoding: .utf8)
        try "new".write(to: replacement.appendingPathComponent("version"), atomically: true, encoding: .utf8)
        if mode != "unconfirmedQuit" { try Data().write(to: marker) }
        let pid = mode == "liveProcess" ? ProcessInfo.processInfo.processIdentifier : Int32.max

        let helper = Process()
        helper.executableURL = URL(fileURLWithPath: "/bin/sh")
        helper.arguments = ["-c", UpdateService.replacementScript, "sh", installed.path,
                            replacement.path, mount.path, dmg.path, String(pid), marker.path]
        helper.environment = ["PATH": "\(tools.path):/usr/bin:/bin", "MODE": mode, "CALLS": calls.path]
        try helper.run()
        helper.waitUntilExit()
        precondition(helper.terminationStatus == expectedStatus, "\(mode): unexpected status \(helper.terminationStatus)")
        precondition(!files.fileExists(atPath: marker.path), "\(mode): stale exit marker")

        let leftovers = try files.contentsOfDirectory(at: scenario, includingPropertiesForKeys: nil)
            .filter { $0.lastPathComponent.contains(".update.") }
        if mode == "rollbackFailure" {
            let backup = leftovers.first?.appendingPathComponent("previous.app/version")
            let saved = try backup.map { try String(contentsOf: $0, encoding: .utf8) }
            precondition(saved == "old", "The previous version was lost after rollback failed")
        } else {
            precondition(leftovers.isEmpty, "\(mode): stale staging directory")
            let actual = try String(contentsOf: installed.appendingPathComponent("version"), encoding: .utf8)
            precondition(actual == (mode == "success" ? "new" : "old"), "\(mode): wrong installed version")
        }
        let actions = (try? String(contentsOf: calls, encoding: .utf8)) ?? ""
        switch mode {
        case "success": precondition(actions == "detach\nopen -n \(installed.path)\n")
        case "copyFailure", "promoteFailure": precondition(actions == "detach\nopen \(dmg.path)\n")
        default: precondition(actions.isEmpty, "\(mode): helper touched the installer or relaunched the app")
        }
    }
}
