import SwiftUI
import AppKit

struct StatusPopoverView: View {
    @ObservedObject var telemetry: SystemTelemetry
    @ObservedObject var ota: OtaManager
    @State private var showUpdateDrawer: Bool = false
    @State private var pendingConfirmAction: String? = nil

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            headerSection
            rollbackBannerIfNeeded
            telemetryGrid
            if showUpdateDrawer || ota.isUpdating || ota.updateReadyToReboot || ota.checkResult?.updateAvailable == true {
                otaDrawer
            }
            Divider()
            quickActionsSection
            footerSection
        }
        .padding(14)
    }

    private var headerSection: some View {
        HStack(alignment: .center) {
            VStack(alignment: .leading, spacing: 2) {
                Text("小米平板 6S Pro")
                    .font(.system(size: 14, weight: .semibold))
                Text("UniXNU · sheng")
                    .font(.system(size: 11))
                    .foregroundStyle(.secondary)
            }
            Spacer()
            Button {
                withAnimation(.easeInOut(duration: 0.18)) {
                    showUpdateDrawer.toggle()
                }
            } label: {
                HStack(spacing: 5) {
                    Circle()
                        .fill(versionBadgeColor)
                        .frame(width: 7, height: 7)
                    Text(ota.status?.activeVer ?? "检测中")
                        .font(.system(size: 11, weight: .medium, design: .monospaced))
                        .lineLimit(1)
                }
                .padding(.horizontal, 8)
                .padding(.vertical, 4)
                .background(.quaternary.opacity(0.6), in: Capsule())
            }
            .buttonStyle(.plain)
            .help("点击展开/收起 OTA 更新面板")
        }
    }

    private var versionBadgeColor: Color {
        if ota.status?.rollbackNotice != nil { return .orange }
        if ota.checkResult?.updateAvailable == true { return .blue }
        if ota.status?.state == "pending" { return .yellow }
        return .green
    }

    @ViewBuilder
    private var rollbackBannerIfNeeded: some View {
        if let notice = ota.status?.rollbackNotice {
            VStack(alignment: .leading, spacing: 6) {
                Label("已自动回退到上一稳定版本", systemImage: "exclamationmark.triangle.fill")
                    .font(.system(size: 12, weight: .semibold))
                    .foregroundStyle(.orange)
                Text(notice.message ?? "新版本连续启动失败，已由 UEFI 守卫自动回滚。")
                    .font(.system(size: 11))
                    .foregroundStyle(.secondary)
                Button("确认当前版本并关闭提示") {
                    ota.confirmCurrentBoot()
                }
                .font(.system(size: 11))
                .buttonStyle(.bordered)
                .controlSize(.small)
            }
            .padding(10)
            .frame(maxWidth: .infinity, alignment: .leading)
            .background(Color.orange.opacity(0.12), in: RoundedRectangle(cornerRadius: 10))
        }
    }

    private var telemetryGrid: some View {
        LazyVGrid(columns: [GridItem(.flexible()), GridItem(.flexible())], spacing: 8) {
            metricCard(
                title: telemetry.isCharging ? "充电中" : "电池电量",
                value: telemetry.batteryPercent >= 0 ? "\(telemetry.batteryPercent)%" : "--",
                subtitle: powerSubtitle,
                icon: telemetry.isCharging ? "bolt.batteryblock.fill" : "battery.75",
                tint: telemetry.isCharging ? .green : .primary
            )
            metricCard(
                title: "内存占用",
                value: String(format: "%.1f GB", telemetry.memoryUsedGB),
                subtitle: String(format: "共 %.0f GB", telemetry.memoryTotalGB),
                icon: "memorychip",
                tint: .blue
            )
            metricCard(
                title: "系统负载",
                value: String(format: "%.2f", telemetry.loadAverage1m),
                subtitle: "已运行 \(telemetry.uptimeText)",
                icon: "cpu",
                tint: .purple
            )
            metricCard(
                title: "ESP 空间",
                value: espFreeText,
                subtitle: ota.status?.hasPrevSlot == true ? "含回退槽位" : "单槽位",
                icon: "internaldrive",
                tint: .teal
            )
        }
    }

    private var powerSubtitle: String {
        var parts: [String] = []
        if let w = telemetry.powerWatts {
            parts.append(String(format: "%.1fW", abs(w)))
        }
        if let t = telemetry.temperatureC {
            parts.append(String(format: "%.1f°C", t))
        }
        return parts.isEmpty ? "SM8550" : parts.joined(separator: " · ")
    }

    private var espFreeText: String {
        guard let free = ota.status?.espFreeBytes else { return "--" }
        return "\(free / (1024 * 1024)) MB"
    }

    private func metricCard(title: String, value: String, subtitle: String, icon: String, tint: Color) -> some View {
        VStack(alignment: .leading, spacing: 4) {
            HStack(spacing: 4) {
                Image(systemName: icon)
                    .font(.system(size: 11))
                    .foregroundStyle(tint)
                Text(title)
                    .font(.system(size: 11))
                    .foregroundStyle(.secondary)
            }
            Text(value)
                .font(.system(size: 15, weight: .semibold, design: .rounded))
            Text(subtitle)
                .font(.system(size: 10))
                .foregroundStyle(.secondary)
                .lineLimit(1)
        }
        .padding(9)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(.quaternary.opacity(0.45), in: RoundedRectangle(cornerRadius: 10))
    }

    private var otaDrawer: some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack {
                Label("系统在线更新 (OTA)", systemImage: "arrow.triangle.2.circlepath")
                    .font(.system(size: 12, weight: .semibold))
                Spacer()
                Button {
                    Task {
                        await ota.refreshStatus()
                        await ota.checkForUpdates()
                    }
                } label: {
                    if ota.isChecking {
                        ProgressView().controlSize(.small)
                    } else {
                        Text("检查")
                            .font(.system(size: 11))
                    }
                }
                .buttonStyle(.bordered)
                .controlSize(.small)
                .disabled(ota.isChecking || ota.isUpdating)
            }

            if let ck = ota.checkResult {
                HStack {
                    Text(ck.updateAvailable ? "发现新版本：\(ck.remoteVersion)" : "已是最新：\(ck.remoteVersion)")
                        .font(.system(size: 11, weight: .medium))
                    Spacer()
                    Text(ck.vrootCompatible ? "支持原地热更" : "需离线升底包")
                        .font(.system(size: 10, weight: .medium))
                        .padding(.horizontal, 6)
                        .padding(.vertical, 2)
                        .background((ck.vrootCompatible ? Color.green : Color.orange).opacity(0.18), in: Capsule())
                        .foregroundStyle(ck.vrootCompatible ? .green : .orange)
                }

                if !ck.changelog.isEmpty {
                    Text(ck.changelog)
                        .font(.system(size: 11))
                        .foregroundStyle(.secondary)
                        .lineLimit(3)
                }

                if ota.isUpdating {
                    VStack(alignment: .leading, spacing: 4) {
                        ProgressView(value: Double(ota.progressPercent), total: 100.0)
                        Text(ota.progressMessage)
                            .font(.system(size: 10))
                            .foregroundStyle(.secondary)
                    }
                } else if ota.updateReadyToReboot {
                    HStack {
                        Text("升级已写入 ESP，重启后生效")
                            .font(.system(size: 11, weight: .medium))
                            .foregroundStyle(.green)
                        Spacer()
                        Button("立即重启") {
                            ota.rebootNow()
                        }
                        .buttonStyle(.borderedProminent)
                        .controlSize(.small)
                    }
                } else if ck.updateAvailable && ck.vrootCompatible {
                    HStack {
                        let mb = ck.archiveSize / (1024 * 1024)
                        Text(mb > 0 ? "约 \(mb) MB · 自动保留数据与私有 UID" : "自动保留数据与私有 UID")
                            .font(.system(size: 10))
                            .foregroundStyle(.secondary)
                        Spacer()
                        Button("更新…") {
                            ota.startUpdate()
                        }
                        .buttonStyle(.borderedProminent)
                        .controlSize(.small)
                    }
                }
            } else {
                Text("点击右上角“检查”以查询 GitHub Release 最新版本")
                    .font(.system(size: 11))
                    .foregroundStyle(.secondary)
            }

            if let err = ota.lastError {
                Text(err)
                    .font(.system(size: 10))
                    .foregroundStyle(.red)
                    .lineLimit(3)
            }
        }
        .padding(10)
        .background(Color.accentColor.opacity(0.08), in: RoundedRectangle(cornerRadius: 10))
    }

    private var quickActionsSection: some View {
        VStack(alignment: .leading, spacing: 8) {
            Toggle(isOn: $telemetry.keepAwake) {
                Label("保持屏幕唤醒 (caffeinate)", systemImage: "cup.and.saucer.fill")
                    .font(.system(size: 12))
            }
            .toggleStyle(.switch)
            .controlSize(.small)

            if let action = pendingConfirmAction {
                HStack {
                    Text(confirmText(for: action))
                        .font(.system(size: 11, weight: .medium))
                    Spacer()
                    Button("取消") { pendingConfirmAction = nil }
                        .buttonStyle(.bordered)
                        .controlSize(.small)
                    Button("确认重启") {
                        let act = action
                        pendingConfirmAction = nil
                        executeSwitchAction(act)
                    }
                    .buttonStyle(.borderedProminent)
                    .controlSize(.small)
                }
                .padding(8)
                .background(.quaternary.opacity(0.5), in: RoundedRectangle(cornerRadius: 8))
            } else {
                HStack(spacing: 6) {
                    Button {
                        pendingConfirmAction = "hyperos"
                    } label: {
                        Label("切澎湃 OS", systemImage: "arrow.triangle.swap")
                            .font(.system(size: 11))
                            .frame(maxWidth: .infinity)
                    }
                    .buttonStyle(.bordered)
                    .controlSize(.small)

                    Button {
                        pendingConfirmAction = "menu"
                    } label: {
                        Label("启动菜单", systemImage: "list.bullet.rectangle")
                            .font(.system(size: 11))
                            .frame(maxWidth: .infinity)
                    }
                    .buttonStyle(.bordered)
                    .controlSize(.small)

                    if ota.status?.hasPrevSlot == true {
                        Button {
                            pendingConfirmAction = "rollback"
                        } label: {
                            Label("回退旧版", systemImage: "clock.arrow.circlepath")
                                .font(.system(size: 11))
                                .frame(maxWidth: .infinity)
                        }
                        .buttonStyle(.bordered)
                        .controlSize(.small)
                    }
                }
            }
        }
    }

    private var footerSection: some View {
        HStack {
            Text("ShengStatus 1.0")
                .font(.system(size: 10))
                .foregroundStyle(.tertiary)
            Spacer()
            Button("退出") {
                NSApplication.shared.terminate(nil)
            }
            .font(.system(size: 11))
            .buttonStyle(.plain)
            .foregroundStyle(.secondary)
        }
    }

    private func confirmText(for action: String) -> String {
        switch action {
        case "hyperos": return "重启并进入小米澎湃 OS？"
        case "menu": return "重启并停留在双启动菜单？"
        case "rollback": return "回退到上一版本 macOS 并重启？"
        default: return "确认重启？"
        }
    }

    private func executeSwitchAction(_ action: String) {
        switch action {
        case "hyperos": ota.switchBootAndReboot(target: "hyperos")
        case "menu": ota.switchBootAndReboot(target: "menu")
        case "rollback": ota.rollbackAndReboot()
        default: break
        }
    }
}
