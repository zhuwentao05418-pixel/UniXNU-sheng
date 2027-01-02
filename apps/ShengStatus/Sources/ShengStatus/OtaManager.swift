import Foundation

struct RollbackNotice: Codable {
    let timestamp: String?
    let failedVersion: String?
    let restoredVersion: String?
    let message: String?

    enum CodingKeys: String, CodingKey {
        case timestamp
        case failedVersion = "failed_version"
        case restoredVersion = "restored_version"
        case message
    }
}

struct OtaStatus: Codable {
    let state: String
    let tries: Int
    let slot: String
    let next: String
    let activeVer: String
    let prevVer: String
    let hasPrevSlot: Bool
    let espTotalBytes: Int64
    let espFreeBytes: Int64
    let rollbackNotice: RollbackNotice?

    enum CodingKeys: String, CodingKey {
        case state, tries, slot, next
        case activeVer = "active_ver"
        case prevVer = "prev_ver"
        case hasPrevSlot = "has_prev_slot"
        case espTotalBytes = "esp_total_bytes"
        case espFreeBytes = "esp_free_bytes"
        case rollbackNotice = "rollback_notice"
    }
}

struct OtaCheckResult: Codable {
    let localVersion: String
    let remoteVersion: String
    let updateAvailable: Bool
    let vrootCompatible: Bool
    let osProfile: String
    let publishedAt: String
    let changelog: String
    let archiveSize: Int64

    enum CodingKeys: String, CodingKey {
        case localVersion = "local_version"
        case remoteVersion = "remote_version"
        case updateAvailable = "update_available"
        case vrootCompatible = "vroot_compatible"
        case osProfile = "os_profile"
        case publishedAt = "published_at"
        case changelog
        case archiveSize = "archive_size"
    }
}

private struct ProgressEvent: Codable {
    let step: String
    let percent: Int
    let message: String
}

@MainActor
final class OtaManager: ObservableObject {
    @Published var status: OtaStatus? = nil
    @Published var checkResult: OtaCheckResult? = nil
    @Published var isChecking: Bool = false
    @Published var isUpdating: Bool = false
    @Published var updateReadyToReboot: Bool = false
    @Published var progressPercent: Int = 0
    @Published var progressMessage: String = ""
    @Published var lastError: String? = nil

    private let updateBin = "/usr/local/bin/sheng-update"
    private let switchBin = "/usr/local/bin/sheng-boot-switch"

    init() {
        Task {
            await refreshStatus()
            await checkForUpdates()
        }
    }

    func refreshStatus() async {
        let res = await Self.runPrivileged(binary: updateBin, args: ["status", "--json"])
        if res.code == 0, let data = res.stdout.data(using: .utf8),
           let parsed = try? JSONDecoder().decode(OtaStatus.self, from: data) {
            status = parsed
            lastError = nil
        } else if !res.stderr.isEmpty {
            lastError = res.stderr.trimmingCharacters(in: .whitespacesAndNewlines)
        }
    }

    func checkForUpdates() async {
        guard !isChecking else { return }
        isChecking = true
        lastError = nil
        defer { isChecking = false }

        let res = await Self.runPrivileged(binary: updateBin, args: ["check", "--json"])
        if res.code == 0, let data = res.stdout.data(using: .utf8),
           let parsed = try? JSONDecoder().decode(OtaCheckResult.self, from: data) {
            checkResult = parsed
        } else {
            let msg = res.stderr.trimmingCharacters(in: .whitespacesAndNewlines)
            if !msg.isEmpty { lastError = msg }
        }
    }

    func startUpdate() {
        guard !isUpdating else { return }
        isUpdating = true
        updateReadyToReboot = false
        lastError = nil
        progressPercent = 2
        progressMessage = "准备启动更新..."

        Task.detached { [updateBin] in
            let proc = Process()
            proc.executableURL = URL(fileURLWithPath: "/usr/bin/sudo")
            proc.arguments = ["-n", updateBin, "apply", "--json-progress"]

            let outPipe = Pipe()
            let errPipe = Pipe()
            proc.standardOutput = outPipe
            proc.standardError = errPipe

            outPipe.fileHandleForReading.readabilityHandler = { handle in
                let data = handle.availableData
                guard !data.isEmpty, let chunk = String(data: data, encoding: .utf8) else { return }
                for line in chunk.split(separator: "\n") {
                    if let d = line.data(using: .utf8),
                       let ev = try? JSONDecoder().decode(ProgressEvent.self, from: d) {
                        Task { @MainActor in
                            if ev.percent >= 0 {
                                self.progressPercent = ev.percent
                                self.progressMessage = ev.message
                            } else {
                                self.lastError = ev.message
                            }
                        }
                    }
                }
            }

            do {
                try proc.run()
                proc.waitUntilExit()
                outPipe.fileHandleForReading.readabilityHandler = nil
                let errText = String(data: errPipe.fileHandleForReading.readDataToEndOfFile(), encoding: .utf8) ?? ""

                await MainActor.run {
                    self.isUpdating = false
                    if proc.terminationStatus == 0 {
                        self.progressPercent = 100
                        self.updateReadyToReboot = true
                    } else if self.lastError == nil {
                        self.lastError = errText.isEmpty ? "更新失败（请确认已通过 install-app.sh 配置免密更新权限）" : errText.trimmingCharacters(in: .whitespacesAndNewlines)
                    }
                }
                await self.refreshStatus()
            } catch {
                await MainActor.run {
                    self.isUpdating = false
                    self.lastError = error.localizedDescription
                }
            }
        }
    }

    func switchBootAndReboot(target: String) {
        Task {
            let res = await Self.runPrivileged(binary: switchBin, args: ["next", target, "--reboot"])
            if res.code != 0 {
                lastError = res.stderr.trimmingCharacters(in: .whitespacesAndNewlines)
            }
        }
    }

    func rollbackAndReboot() {
        Task {
            let res = await Self.runPrivileged(binary: updateBin, args: ["rollback", "--reboot"])
            if res.code != 0 {
                lastError = res.stderr.trimmingCharacters(in: .whitespacesAndNewlines)
            }
        }
    }

    func confirmCurrentBoot() {
        Task {
            let res = await Self.runPrivileged(binary: updateBin, args: ["confirm"])
            if res.code != 0 {
                lastError = res.stderr.trimmingCharacters(in: .whitespacesAndNewlines)
            }
            await refreshStatus()
        }
    }

    func rebootNow() {
        Task {
            _ = await Self.runPrivileged(binary: switchBin, args: ["next", "macos", "--reboot"])
        }
    }

    private nonisolated static func runPrivileged(binary: String, args: [String]) async -> (code: Int32, stdout: String, stderr: String) {
        await Task.detached(priority: .userInitiated) {
            // 1. Try non-interactive sudo (configured via /etc/sudoers.d/sheng-ota by install-app.sh)
            let proc = Process()
            proc.executableURL = URL(fileURLWithPath: "/usr/bin/sudo")
            proc.arguments = ["-n", binary] + args
            let outPipe = Pipe()
            let errPipe = Pipe()
            proc.standardOutput = outPipe
            proc.standardError = errPipe
            do {
                try proc.run()
                proc.waitUntilExit()
                let outStr = String(data: outPipe.fileHandleForReading.readDataToEndOfFile(), encoding: .utf8) ?? ""
                let errStr = String(data: errPipe.fileHandleForReading.readDataToEndOfFile(), encoding: .utf8) ?? ""
                if proc.terminationStatus == 0 || !errStr.contains("a password is required") {
                    return (proc.terminationStatus, outStr, errStr)
                }
            } catch {
                return (-1, "", error.localizedDescription)
            }

            // 2. Fallback to native macOS administrator authorization dialog (supports Touch ID)
            let escaped = ([binary] + args).map { "'\($0.replacingOccurrences(of: "'", with: "'\\''"))'" }.joined(separator: " ")
            let osa = Process()
            osa.executableURL = URL(fileURLWithPath: "/usr/bin/osascript")
            osa.arguments = ["-e", "do shell script \"\(escaped)\" with administrator privileges"]
            let oPipe = Pipe()
            let ePipe = Pipe()
            osa.standardOutput = oPipe
            osa.standardError = ePipe
            do {
                try osa.run()
                osa.waitUntilExit()
                let outStr = String(data: oPipe.fileHandleForReading.readDataToEndOfFile(), encoding: .utf8) ?? ""
                let errStr = String(data: ePipe.fileHandleForReading.readDataToEndOfFile(), encoding: .utf8) ?? ""
                return (osa.terminationStatus, outStr, errStr)
            } catch {
                return (-1, "", error.localizedDescription)
            }
        }.value
    }
}
