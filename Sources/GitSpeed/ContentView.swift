import SwiftUI
import GitSpeedCore

struct ContentView: View {
    @ObservedObject var model: AppModel

    var body: some View {
        HStack(spacing: 0) {
            sidebar
            Rectangle().fill(Theme.border).frame(width: 1)
            ZStack {
                Theme.bg.ignoresSafeArea()
                pageContent
                    .padding(.horizontal, 28)
                    .padding(.vertical, 22)
            }
        }
        .frame(minWidth: 1020, minHeight: 700)
        .preferredColorScheme(.light)
        .alert(model.alertTitle, isPresented: Binding(
            get: { model.alertMessage != nil },
            set: { if !$0 { model.alertMessage = nil } }
        )) {
            Button("好", role: .cancel) {}
        } message: {
            Text(model.alertMessage ?? "")
        }
    }

    private var sidebar: some View {
        VStack(alignment: .leading, spacing: 0) {
            HStack(spacing: 10) {
                BrandIcon(size: 38)
                VStack(alignment: .leading, spacing: 1) {
                    Text("GitSpeed")
                        .font(.system(size: 16, weight: .bold))
                        .foregroundStyle(Theme.textPrimary)
                    Text("开发者边车 · 原生版")
                        .font(.system(size: 10.5))
                        .foregroundStyle(Theme.textTertiary)
                }
            }
            .padding(.horizontal, 18)
            .padding(.top, 18)
            .padding(.bottom, 18)

            VStack(spacing: 4) {
                ForEach(SidebarPage.allCases) { page in
                    SidebarRow(page: page, selected: model.selectedPage == page) {
                        model.selectedPage = page
                    }
                }
            }
            .padding(.horizontal, 10)

            Spacer()

            VStack(alignment: .leading, spacing: 7) {
                HStack(spacing: 7) {
                    Circle()
                        .fill(model.engineRunning ? Theme.green : Theme.red)
                        .frame(width: 7, height: 7)
                    Text(model.engineRunning ? "代理服务运行中" : "代理服务已停止")
                        .font(.system(size: 12, weight: .semibold))
                        .foregroundStyle(Theme.textPrimary)
                }
                Text("\(model.config.listenHost):\(model.config.httpsPort) · \(model.config.mode.title)")
                    .font(.system(size: 11, design: .monospaced))
                    .foregroundStyle(Theme.textSecondary)
                if model.certInfo.trusted {
                    HStack(spacing: 5) {
                        Image(systemName: "checkmark.shield.fill")
                            .font(.system(size: 10))
                        Text("根证书已信任")
                            .font(.system(size: 10.5, weight: .medium))
                    }
                    .foregroundStyle(Theme.green)
                }
            }
            .padding(12)
            .frame(maxWidth: .infinity, alignment: .leading)
            .background(Color.white.opacity(0.75))
            .clipShape(RoundedRectangle(cornerRadius: 10, style: .continuous))
            .overlay(RoundedRectangle(cornerRadius: 10, style: .continuous).stroke(Theme.border, lineWidth: 1))
            .padding(.horizontal, 12)
            .padding(.top, 12)
            .padding(.bottom, 8)

            Button {
                model.restoreAll()
            } label: {
                HStack(spacing: 6) {
                    if model.restoreAllBusy {
                        ProgressView().controlSize(.small)
                    } else {
                        Image(systemName: "arrow.counterclockwise")
                            .font(.system(size: 11.5, weight: .semibold))
                    }
                    Text("一键还原")
                        .font(.system(size: 12.5, weight: .semibold))
                }
                .frame(maxWidth: .infinity)
            }
            .buttonStyle(.borderedProminent)
            .tint(Theme.red)
            .controlSize(.regular)
            .disabled(model.restoreAllBusy)
            .padding(.horizontal, 12)
            .padding(.bottom, 12)
        }
        .frame(width: 212)
        .background(Theme.sidebarBg)
    }

    @ViewBuilder
    private var pageContent: some View {
        switch model.selectedPage {
        case .dashboard: DashboardView(model: model)
        case .accelerator: AcceleratorView(model: model)
        case .systemProxy: SystemProxyView(model: model)
        case .certificate: CertificateView(model: model)
        case .dns: DNSView(model: model)
        case .logs: LogsView(model: model)
        case .settings: SettingsView(model: model)
        }
    }
}

struct SidebarRow: View {
    let page: SidebarPage
    let selected: Bool
    let action: () -> Void

    var body: some View {
        Button(action: action) {
            HStack(spacing: 9) {
                Image(systemName: page.icon)
                    .font(.system(size: 12.5, weight: .semibold))
                    .frame(width: 18)
                Text(page.title)
                    .font(.system(size: 13, weight: selected ? .semibold : .medium))
                Spacer()
            }
            .foregroundStyle(selected ? Theme.accent : Theme.textSecondary)
            .padding(.horizontal, 10)
            .padding(.vertical, 8)
            .background(selected ? Theme.accent.opacity(0.12) : Color.clear)
            .clipShape(RoundedRectangle(cornerRadius: 9, style: .continuous))
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
    }
}

/// 模式选择卡片（默认模式 / 安全模式）
struct ModeSelector: View {
    @ObservedObject var model: AppModel

    var body: some View {
        HStack(spacing: 12) {
            ForEach(AppMode.allCases) { mode in
                Button {
                    model.setMode(mode)
                } label: {
                    VStack(alignment: .leading, spacing: 8) {
                        HStack {
                            Image(systemName: mode == .standard ? "bolt.shield.fill" : "lock.shield.fill")
                                .font(.system(size: 15, weight: .semibold))
                                .foregroundStyle(model.config.mode == mode ? Theme.accent : Theme.textSecondary)
                            Text(mode.title)
                                .font(.system(size: 13.5, weight: .semibold))
                                .foregroundStyle(Theme.textPrimary)
                            Spacer()
                            Image(systemName: model.config.mode == mode ? "checkmark.circle.fill" : "circle")
                                .foregroundStyle(model.config.mode == mode ? Theme.accent : Theme.textTertiary)
                        }
                        Text(mode.subtitle)
                            .font(.system(size: 11.5))
                            .foregroundStyle(Theme.textSecondary)
                            .multilineTextAlignment(.leading)
                            .fixedSize(horizontal: false, vertical: true)
                    }
                    .padding(14)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .background(model.config.mode == mode ? Theme.accent.opacity(0.07) : Color.white)
                    .clipShape(RoundedRectangle(cornerRadius: 12, style: .continuous))
                    .overlay(
                        RoundedRectangle(cornerRadius: 12, style: .continuous)
                            .stroke(model.config.mode == mode ? Theme.accent.opacity(0.5) : Theme.border, lineWidth: model.config.mode == mode ? 1.5 : 1)
                    )
                }
                .buttonStyle(.plain)
            }
        }
    }
}

struct LogRow: View {
    let entry: LogEntry
    var compact: Bool = false

    var body: some View {
        HStack(alignment: .top, spacing: 8) {
            Text(formatTime(entry.date))
                .font(.system(size: 10.5, design: .monospaced))
                .foregroundStyle(Theme.textTertiary)
                .frame(width: 58, alignment: .leading)
            Text(entry.level.rawValue)
                .font(.system(size: 10, weight: .bold, design: .monospaced))
                .foregroundStyle(levelColor)
                .frame(width: 40, alignment: .leading)
            Text(entry.category)
                .font(.system(size: 10.5, weight: .medium, design: .monospaced))
                .foregroundStyle(Theme.textSecondary)
                .frame(width: 62, alignment: .leading)
            Text(entry.message)
                .font(.system(size: 11, design: .monospaced))
                .foregroundStyle(Theme.textPrimary)
                .textSelection(.enabled)
                .fixedSize(horizontal: false, vertical: true)
            Spacer(minLength: 0)
        }
    }

    private var levelColor: Color {
        switch entry.level {
        case .debug: return Theme.textTertiary
        case .info: return Theme.accent
        case .warn: return Theme.orange
        case .error: return Theme.red
        }
    }
}
