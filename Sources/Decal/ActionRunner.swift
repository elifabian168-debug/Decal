import AppKit

/// Performs a widget's click action.
enum ActionRunner {
    /// `completion` is called on the main queue with nil on success, or a readable error message.
    static func run(_ action: WidgetAction, completion: ((String?) -> Void)? = nil) {
        let target = action.target.trimmingCharacters(in: .whitespacesAndNewlines)

        func finish(_ error: String?) {
            DispatchQueue.main.async {
                if error != nil { NSSound.beep() }
                completion?(error)
            }
        }

        switch action.kind {
        case .none:
            finish(nil)

        case .app:
            guard !target.isEmpty else { return finish("No app chosen yet.") }
            let url = URL(fileURLWithPath: (target as NSString).expandingTildeInPath)
            guard FileManager.default.fileExists(atPath: url.path) else {
                return finish("Can't find an app at \(url.path).")
            }
            let config = NSWorkspace.OpenConfiguration()
            config.activates = true
            NSWorkspace.shared.openApplication(at: url, configuration: config) { _, error in
                finish(error?.localizedDescription)
            }

        case .url:
            guard let url = normalizedURL(target) else {
                return finish("That doesn't look like a valid web address.")
            }
            finish(NSWorkspace.shared.open(url) ? nil : "Couldn't open \(url.absoluteString).")

        case .file:
            guard !target.isEmpty else { return finish("No file or folder chosen yet.") }
            let url = URL(fileURLWithPath: (target as NSString).expandingTildeInPath)
            guard FileManager.default.fileExists(atPath: url.path) else {
                return finish("Can't find \(url.path).")
            }
            finish(NSWorkspace.shared.open(url) ? nil : "Couldn't open \(url.lastPathComponent).")

        case .shortcut:
            guard !target.isEmpty else { return finish("No shortcut name entered yet.") }
            runProcess("/usr/bin/shortcuts", ["run", target], finish)

        case .shell:
            guard !target.isEmpty else { return finish("No command entered yet.") }
            runProcess("/bin/zsh", ["-lc", target], finish)
        }
    }

    /// Accepts "claude.ai", "https://claude.ai", "mailto:someone@example.com", "spotify:track:…".
    static func normalizedURL(_ text: String) -> URL? {
        let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return nil }
        var hasScheme = trimmed.contains("://")
        if !hasScheme, let colon = trimmed.firstIndex(of: ":") {
            let scheme = trimmed[..<colon]
            let rest = trimmed[trimmed.index(after: colon)...]
            let schemeLooksValid = !scheme.isEmpty
                && scheme.first!.isLetter
                && scheme.allSatisfy { $0.isLetter || $0.isNumber || "+-.".contains($0) }
            // "localhost:3000" is a host and port, not a scheme.
            hasScheme = schemeLooksValid && !(rest.first?.isNumber ?? true)
        }
        guard let url = URL(string: hasScheme ? trimmed : "https://" + trimmed), url.scheme != nil else { return nil }
        if url.scheme == "http" || url.scheme == "https" {
            guard let host = url.host, !host.isEmpty else { return nil }
        }
        return url
    }

    private static func runProcess(_ path: String, _ arguments: [String], _ finish: @escaping (String?) -> Void) {
        let process = Process()
        process.executableURL = URL(fileURLWithPath: path)
        process.arguments = arguments
        process.currentDirectoryURL = FileManager.default.homeDirectoryForCurrentUser
        let errors = Pipe()
        process.standardError = errors
        process.standardOutput = FileHandle.nullDevice
        process.standardInput = FileHandle.nullDevice
        do {
            try process.run()
        } catch {
            return finish(error.localizedDescription)
        }
        // Drain stderr off the main thread so a chatty or long-running command can't stall the app.
        DispatchQueue.global(qos: .utility).async {
            let data = errors.fileHandleForReading.readDataToEndOfFile()
            process.waitUntilExit()
            guard process.terminationStatus != 0 else { return finish(nil) }
            let message = String(data: data, encoding: .utf8)?
                .trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
            finish(message.isEmpty ? "Exited with status \(process.terminationStatus)." : String(message.prefix(300)))
        }
    }
}
