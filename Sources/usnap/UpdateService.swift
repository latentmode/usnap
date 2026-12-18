import AppKit
import Foundation

/// Ultra-lightweight (~5 KB) native GitHub Releases updater using only URLSession + hdiutil + codesign.
/// Zero third-party frameworks, zero background timers, zero idle CPU/RAM.
final class UpdateService {
    static let shared = UpdateService()

    private let repoSlug = "latentmode/usnap"
    private let expectedTeamID = "XVXDN6C6W5"
    private let lastCheckKey = "usnap.lastUpdateCheckTimestamp"
    private let checkIntervalSeconds: TimeInterval = 24 * 60 * 60
    private var isChecking = false

    private struct GitHubRelease: Decodable {
        let tag_name: String
        let html_url: String
        let body: String?
        let assets: [Asset]

        struct Asset: Decodable {
            let name: String
            let browser_download_url: String
        }
    }

    private init() {}

    var currentVersion: String {
        (Bundle.main.infoDictionary?["CFBundleShortVersionString"] as? String) ?? "1.0.0"
    }

    /// Throttled once-per-day silent check on app launch.
    func checkSilentlyIfDue() {
        let now = Date().timeIntervalSince1970
        let last = UserDefaults.standard.double(forKey: lastCheckKey)
        guard now - last >= checkIntervalSeconds else { return }
        UserDefaults.standard.set(now, forKey: lastCheckKey)
        checkForUpdates(userInitiated: false)
    }

    func checkForUpdates(userInitiated: Bool) {
        guard !isChecking else { return }
        isChecking = true

        guard let url = URL(string: "https://api.github.com/repos/\(repoSlug)/releases/latest") else {
            isChecking = false
            return
        }

        var req = URLRequest(url: url, cachePolicy: .reloadIgnoringLocalCacheData, timeoutInterval: 12)
        req.setValue("application/vnd.github+json", forHTTPHeaderField: "Accept")
        req.setValue("usnap/\(currentVersion)", forHTTPHeaderField: "User-Agent")

        URLSession.shared.dataTask(with: req) { [weak self] data, response, error in
            DispatchQueue.main.async {
                guard let self else { return }
                self.isChecking = false

                guard error == nil,
                      let http = response as? HTTPURLResponse,
                      (200...299).contains(http.statusCode),
                      let data,
                      let release = try? JSONDecoder().decode(GitHubRelease.self, from: data) else {
                    if userInitiated {
                        self.showInfoAlert(
                            title: "Couldn’t Check for Updates",
                            message: "Unable to reach GitHub Releases right now. Check your internet connection and try again."
                        )
                    }
                    return
                }

                let remoteVersion = release.tag_name.trimmingCharacters(in: CharacterSet(charactersIn: "vV "))
                guard Self.isVersion(remoteVersion, newerThan: self.currentVersion) else {
                    if userInitiated {
                        self.showInfoAlert(
                            title: "usnap is Up to Date",
                            message: "You’re running the latest version (v\(self.currentVersion))."
                        )
                    }
                    return
                }

                let dmgAsset = release.assets.first(where: { $0.name.hasSuffix(".dmg") })
                self.promptForUpdate(
                    remoteVersion: remoteVersion,
                    releaseNotes: release.body,
                    dmgURL: dmgAsset.flatMap { URL(string: $0.browser_download_url) },
                    releasePageURL: URL(string: release.html_url)
                )
            }
        }.resume()
    }

    private func promptForUpdate(
        remoteVersion: String,
        releaseNotes: String?,
        dmgURL: URL?,
        releasePageURL: URL?
    ) {
        NSApp.activate(ignoringOtherApps: true)
        let alert = NSAlert()
        alert.alertStyle = .informational
        alert.messageText = "usnap v\(remoteVersion) is Available"

        let summary = (releaseNotes ?? "")
            .components(separatedBy: .newlines)
            .prefix(4)
            .joined(separator: "\n")
            .trimmingCharacters(in: .whitespacesAndNewlines)

        alert.informativeText = "You’re on v\(currentVersion)." + (summary.isEmpty ? "" : "\n\n\(summary)")
        alert.addButton(withTitle: dmgURL != nil ? "Update & Relaunch" : "Download")
        alert.addButton(withTitle: "Later")

        guard alert.runModal() == .alertFirstButtonReturn else { return }
        if let dmgURL {
            downloadAndInstall(dmgURL: dmgURL, fallbackURL: releasePageURL)
        } else if let releasePageURL {
            NSWorkspace.shared.open(releasePageURL)
        }
    }

    private func downloadAndInstall(dmgURL: URL, fallbackURL: URL?) {
        let appBundleURL = Bundle.main.bundleURL
        let parentDir = appBundleURL.deletingLastPathComponent()

        // Ensure we are running from an actual writable .app bundle (e.g. /Applications/usnap.app)
        guard appBundleURL.pathExtension == "app",
              FileManager.default.isWritableFile(atPath: parentDir.path) else {
            if let fallbackURL {
                NSWorkspace.shared.open(fallbackURL)
            }
            return
        }

        let workDir = FileManager.default.temporaryDirectory
            .appendingPathComponent("usnap-update-\(UUID().uuidString)", isDirectory: true)
        try? FileManager.default.createDirectory(at: workDir, withIntermediateDirectories: true)
        let localDMG = workDir.appendingPathComponent("usnap-update.dmg")

        URLSession.shared.downloadTask(with: dmgURL) { [weak self] tempFile, response, error in
            guard let self else { return }
            let cleanup = {
                try? FileManager.default.removeItem(at: workDir)
            }

            guard error == nil,
                  let http = response as? HTTPURLResponse,
                  (200...299).contains(http.statusCode),
                  let tempFile else {
                cleanup()
                DispatchQueue.main.async {
                    self.showInfoAlert(title: "Update Download Failed", message: "Could not download the update DMG.")
                }
                return
            }

            do {
                try FileManager.default.moveItem(at: tempFile, to: localDMG)
                let mountPoint = workDir.appendingPathComponent("mnt", isDirectory: true)
                try FileManager.default.createDirectory(at: mountPoint, withIntermediateDirectories: true)

                guard Self.runTool("/usr/bin/hdiutil", ["attach", localDMG.path, "-mountpoint", mountPoint.path, "-nobrowse", "-readonly"]) == 0 else {
                    throw NSError(domain: "usnap.update", code: 1)
                }
                defer {
                    _ = Self.runTool("/usr/bin/hdiutil", ["detach", mountPoint.path, "-force"])
                }

                let mountedApp = mountPoint.appendingPathComponent("usnap.app")
                guard FileManager.default.fileExists(atPath: mountedApp.path),
                      self.verifySignedApp(mountedApp) else {
                    throw NSError(domain: "usnap.update", code: 2)
                }

                let stagedApp = workDir.appendingPathComponent("usnap.app")
                guard Self.runTool("/usr/bin/ditto", [mountedApp.path, stagedApp.path]) == 0 else {
                    throw NSError(domain: "usnap.update", code: 3)
                }

                // Swap atomically and relaunch after this process exits
                let pid = ProcessInfo.processInfo.processIdentifier
                let script = """
                while kill -0 \(pid) 2>/dev/null; do sleep 0.1; done
                rm -rf "\(appBundleURL.path)"
                mv "\(stagedApp.path)" "\(appBundleURL.path)"
                rm -rf "\(workDir.path)"
                open -n "\(appBundleURL.path)"
                """

                let launcher = Process()
                launcher.executableURL = URL(fileURLWithPath: "/bin/sh")
                launcher.arguments = ["-c", script]
                try launcher.run()

                DispatchQueue.main.async {
                    NSApp.terminate(nil)
                }
            } catch {
                cleanup()
                DispatchQueue.main.async {
                    self.showInfoAlert(
                        title: "Update Failed",
                        message: "The downloaded update could not be verified or installed. Opening the release page instead."
                    )
                    if let fallbackURL {
                        NSWorkspace.shared.open(fallbackURL)
                    }
                }
            }
        }.resume()
    }

    /// Ensures the downloaded app is strictly code-signed by the exact same Apple Developer Team ID.
    private func verifySignedApp(_ appURL: URL) -> Bool {
        guard Self.runTool("/usr/bin/codesign", ["--verify", "--deep", "--strict", appURL.path]) == 0 else {
            return false
        }
        let proc = Process()
        let pipe = Pipe()
        proc.executableURL = URL(fileURLWithPath: "/usr/bin/codesign")
        proc.arguments = ["-dv", "--verbose=2", appURL.path]
        proc.standardError = pipe
        do {
            try proc.run()
            proc.waitUntilExit()
            let errText = String(data: pipe.fileHandleForReading.readDataToEndOfFile(), encoding: .utf8) ?? ""
            return errText.contains("TeamIdentifier=\(expectedTeamID)")
        } catch {
            return false
        }
    }

    private static func runTool(_ path: String, _ args: [String]) -> Int32 {
        let proc = Process()
        proc.executableURL = URL(fileURLWithPath: path)
        proc.arguments = args
        proc.standardOutput = FileHandle.nullDevice
        proc.standardError = FileHandle.nullDevice
        do {
            try proc.run()
            proc.waitUntilExit()
            return proc.terminationStatus
        } catch {
            return -1
        }
    }

    private func showInfoAlert(title: String, message: String) {
        NSApp.activate(ignoringOtherApps: true)
        let alert = NSAlert()
        alert.alertStyle = .informational
        alert.messageText = title
        alert.informativeText = message
        alert.addButton(withTitle: "OK")
        alert.runModal()
    }

    static func isVersion(_ lhs: String, newerThan rhs: String) -> Bool {
        let a = lhs.split(separator: ".").map { Int($0) ?? 0 }
        let b = rhs.split(separator: ".").map { Int($0) ?? 0 }
        let count = max(a.count, b.count)
        for i in 0..<count {
            let av = i < a.count ? a[i] : 0
            let bv = i < b.count ? b[i] : 0
            if av != bv { return av > bv }
        }
        return false
    }
}
