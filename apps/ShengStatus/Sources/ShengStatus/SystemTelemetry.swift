import Foundation
import Darwin

@MainActor
final class SystemTelemetry: ObservableObject {
    @Published var batteryPercent: Int = -1
    @Published var isCharging: Bool = false
    @Published var powerWatts: Double? = nil
    @Published var temperatureC: Double? = nil
    @Published var memoryUsedGB: Double = 0
    @Published var memoryTotalGB: Double = 0
    @Published var loadAverage1m: Double = 0
    @Published var uptimeText: String = "-"
    @Published var keepAwake: Bool = false {
        didSet { updateCaffeinate() }
    }

    private var timer: Timer?
    private var caffeinateProc: Process?

    init() {
        memoryTotalGB = Double(ProcessInfo.processInfo.physicalMemory) / 1_073_741_824.0
        refresh()
        timer = Timer.scheduledTimer(withTimeInterval: 3.0, repeats: true) { [weak self] _ in
            Task { @MainActor in
                self?.refresh()
            }
        }
    }

    deinit {
        timer?.invalidate()
        caffeinateProc?.terminate()
    }

    func refresh() {
        refreshMemory()
        refreshLoadAndUptime()
        refreshBatteryAsync()
    }

    private func refreshMemory() {
        var vmStats = vm_statistics64()
        var count = mach_msg_type_number_t(MemoryLayout<vm_statistics64>.size / MemoryLayout<integer_t>.size)
        let hostPort = mach_host_self()
        let kr = withUnsafeMutablePointer(to: &vmStats) {
            $0.withMemoryRebound(to: integer_t.self, capacity: Int(count)) {
                host_statistics64(hostPort, HOST_VM_INFO64, $0, &count)
            }
        }
        if kr == KERN_SUCCESS {
            let pageSize = Double(vm_kernel_page_size)
            let usedPages = Double(vmStats.active_count + vmStats.wire_count + vmStats.compressor_page_count)
            memoryUsedGB = (usedPages * pageSize) / 1_073_741_824.0
        }
    }

    private func refreshLoadAndUptime() {
        var loads = [Double](repeating: 0, count: 3)
        if getloadavg(&loads, 3) > 0 {
            loadAverage1m = loads[0]
        }
        let up = Int(ProcessInfo.processInfo.systemUptime)
        let hours = up / 3600
        let mins = (up % 3600) / 60
        if hours > 0 {
            uptimeText = "\(hours)h \(mins)m"
        } else {
            uptimeText = "\(mins)m"
        }
    }

    private func refreshBatteryAsync() {
        Task.detached(priority: .utility) {
            let output = Self.runReadOnly("/usr/sbin/ioreg", ["-r", "-c", "AppleSmartBattery", "-w0"])
            var pct = -1
            var charging = false
            var voltageMv: Double? = nil
            var amperageMa: Double? = nil
            var tempRaw: Double? = nil

            for line in output.split(separator: "\n") {
                let s = line.trimmingCharacters(in: .whitespaces)
                if s.hasPrefix("\"CurrentCapacity\" =") {
                    pct = Self.extractInt(s) ?? pct
                } else if s.hasPrefix("\"IsCharging\" =") {
                    charging = s.contains("Yes")
                } else if s.hasPrefix("\"Voltage\" =") {
                    if let v = Self.extractInt(s) { voltageMv = Double(v) }
                } else if s.hasPrefix("\"InstantAmperage\" =") || s.hasPrefix("\"Amperage\" =") {
                    if let a = Self.extractInt(s) {
                        // Signed 64-bit value in ioreg
                        amperageMa = Double(a)
                    }
                } else if s.hasPrefix("\"Temperature\" =") {
                    if let t = Self.extractInt(s), t > 0 {
                        // AppleSmartBattery reports 0.01 Kelvin or 0.1 C depending on driver
                        let val = Double(t)
                        tempRaw = val > 2000 ? (val / 100.0 - 273.15) : (val / 10.0)
                    }
                }
            }

            // Fallback to pmset -g batt if AppleSmartBattery CurrentCapacity wasn't percentage
            if pct < 0 || pct > 100 {
                let pm = Self.runReadOnly("/usr/bin/pmset", ["-g", "batt"])
                if let range = pm.range(of: #"\d+%"#, options: .regularExpression) {
                    pct = Int(pm[range].dropLast()) ?? pct
                }
                if pm.contains("AC Power") || pm.contains("charging;") {
                    charging = true
                }
            }

            var watts: Double? = nil
            if let v = voltageMv, let a = amperageMa {
                watts = (v * a) / 1_000_000.0
            }

            await MainActor.run { [pct, charging, watts, tempRaw] in
                self.batteryPercent = pct
                self.isCharging = charging
                self.powerWatts = watts
                self.temperatureC = tempRaw
            }
        }
    }

    private func updateCaffeinate() {
        if keepAwake {
            if caffeinateProc?.isRunning == true { return }
            let proc = Process()
            proc.executableURL = URL(fileURLWithPath: "/usr/bin/caffeinate")
            proc.arguments = ["-d", "-i"]
            try? proc.run()
            caffeinateProc = proc
        } else {
            caffeinateProc?.terminate()
            caffeinateProc = nil
        }
    }

    private nonisolated static func runReadOnly(_ path: String, _ args: [String]) -> String {
        let proc = Process()
        proc.executableURL = URL(fileURLWithPath: path)
        proc.arguments = args
        let pipe = Pipe()
        proc.standardOutput = pipe
        proc.standardError = Pipe()
        do {
            try proc.run()
            proc.waitUntilExit()
            let data = pipe.fileHandleForReading.readDataToEndOfFile()
            return String(data: data, encoding: .utf8) ?? ""
        } catch {
            return ""
        }
    }

    private nonisolated static func extractInt(_ line: String) -> Int? {
        guard let eq = line.firstIndex(of: "=") else { return nil }
        let rhs = line[line.index(after: eq)...].trimmingCharacters(in: .whitespaces)
        if let signed = Int64(rhs) {
            return Int(signed)
        }
        if let unsigned = UInt64(rhs) {
            return Int(Int64(bitPattern: unsigned))
        }
        return nil
    }
}
