import AppKit

/// Turns Low Power Mode on and off.
///
/// macOS only lets root change it (`pmset lowpowermode`). The first time, Classic Battery offers to
/// add a sudoers rule that lets the current user run exactly that command, and nothing else,
/// without a password. Adding (and later removing) the rule asks for the password once.
@MainActor
enum LowPowerMode {
    static let rulePath = "/private/etc/sudoers.d/classic-battery"

    static var ruleInstalled: Bool { FileManager.default.fileExists(atPath: rulePath) }

    static func set(_ enabled: Bool, onExternalPower: Bool) async {
        let scope = onExternalPower ? "-c" : "-b"
        let value = enabled ? "1" : "0"
        let pmset = ["/usr/bin/pmset", scope, "lowpowermode", value]

        // Already allowed: no prompt at all.
        if await run("/usr/bin/sudo", ["-n"] + pmset) == 0 { return }

        let alert = NSAlert()
        alert.messageText = "Change Low Power Mode without your password?"
        alert.informativeText = """
            macOS only lets an administrator change Low Power Mode. Classic Battery can add a rule that \
            lets your account run just this one command (pmset lowpowermode) without a password. \
            You'll enter your password once to add it.

            To undo it later, choose Classic Battery › Remove Low Power Mode Permission… from the battery menu.
            """
        alert.addButton(withTitle: "Add Permission")
        alert.addButton(withTitle: "Just This Time")
        alert.addButton(withTitle: "Cancel")
        NSApp.activate(ignoringOtherApps: true)

        switch alert.runModal() {
        case .alertFirstButtonReturn:
            guard let script = installScript() else {
                showError("Your account name can't be used in a permission rule. Low Power Mode will keep asking for your password.")
                return
            }
            guard await runAsAdministrator(script) == 0 else { return }   // cancelled or failed
            if await run("/usr/bin/sudo", ["-n"] + pmset) != 0 {
                showError("The permission was added, but macOS still refused to change Low Power Mode without a password.")
            }
        case .alertSecondButtonReturn:
            _ = await runAsAdministrator(pmset.joined(separator: " "))
        default:
            break
        }
    }

    static func removeRule() async {
        _ = await runAsAdministrator("/bin/rm -f \(rulePath)")
    }

    /// Shell script (run as root) that writes the rule, checks it with visudo, then moves it into place.
    /// Files in sudoers.d whose names contain a dot are ignored, so the temporary file is never live.
    private static func installScript() -> String? {
        let user = NSUserName()
        guard !user.isEmpty, user.allSatisfy({ $0.isASCII && ($0.isLetter || $0.isNumber || "._-".contains($0)) }) else { return nil }
        let commands = ["-a", "-b", "-c"].flatMap { s in ["0", "1"].map { "/usr/bin/pmset \(s) lowpowermode \($0)" } }
        let lines = [
            "# Added by Classic Battery so it can turn Low Power Mode on and off without a password.",
            "# Delete this file to undo it.",
            "\(user) ALL = (root) NOPASSWD: " + commands.joined(separator: ", "),
        ]
        let tmp = rulePath + ".tmp"
        let writes = lines.map { "echo '\($0)' >> \(tmp)" }.joined(separator: " && ")
        return "mkdir -p /private/etc/sudoers.d && rm -f \(tmp) && (umask 077 && \(writes)) && "
            + "chown root:wheel \(tmp) && chmod 0440 \(tmp) && /usr/sbin/visudo -cf \(tmp) >/dev/null && "
            + "mv -f \(tmp) \(rulePath) || { rm -f \(tmp); exit 1; }"
    }

    /// Runs a shell command as root after the standard macOS administrator prompt.
    private static func runAsAdministrator(_ command: String) async -> Int32 {
        await run("/usr/bin/osascript", ["-e", "do shell script \"\(command)\" with administrator privileges"])
    }

    nonisolated private static func run(_ path: String, _ arguments: [String]) async -> Int32 {
        await withCheckedContinuation { continuation in
            let process = Process()
            process.executableURL = URL(fileURLWithPath: path)
            process.arguments = arguments
            process.standardOutput = FileHandle.nullDevice
            process.standardError = FileHandle.nullDevice
            process.terminationHandler = { continuation.resume(returning: $0.terminationStatus) }
            do { try process.run() } catch { continuation.resume(returning: -1) }
        }
    }

    private static func showError(_ text: String) {
        let alert = NSAlert()
        alert.messageText = "Couldn't change Low Power Mode"
        alert.informativeText = text
        NSApp.activate(ignoringOtherApps: true)
        alert.runModal()
    }
}
