import SwiftUI
import AppKit

@main
struct ShengStatusApp: App {
    @StateObject private var telemetry = SystemTelemetry()
    @StateObject private var ota = OtaManager()

    var body: some Scene {
        MenuBarExtra {
            StatusPopoverView(telemetry: telemetry, ota: ota)
                .frame(width: 340)
        } label: {
            HStack(spacing: 4) {
                Image(systemName: menuBarIconName)
                if telemetry.batteryPercent >= 0 {
                    Text("\(telemetry.batteryPercent)%")
                        .font(.system(size: 11, weight: .medium, design: .rounded))
                }
            }
        }
        .menuBarExtraStyle(.window)
    }

    private var menuBarIconName: String {
        if ota.status?.rollbackNotice != nil {
            return "exclamationmark.triangle.fill"
        }
        if ota.checkResult?.updateAvailable == true {
            return "arrow.down.circle.fill"
        }
        return telemetry.isCharging ? "bolt.fill" : "ipad.landscape"
    }
}
