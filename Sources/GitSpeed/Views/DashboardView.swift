import SwiftUI
import GitSpeedCore

struct DashboardView: View {
    @ObservedObject var model: AppModel

    private var proxyOn: Binding<Bool> {
        Binding(
            get: { model.systemProxyStatus?.enabledByUs ?? false },
            set: { model.setSystemProxy($0) }
        )
    }

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 18) {
                PageHeader(title: "首页", subtitle: "GitSpeed 正在本机提供 GitHub / Docker / Google 等开发资源加速")

                statusCard
                statsGrid
                modeCard
                dnsAndLogs
            }
        }
    }

    private var statusCard: some View {
        Card {
            HStack(spacing: 16) {
                BrandIcon(size: 56)
                    .saturation(model.engineRunning ? 1 : 0)
                    .opacity(model.engineRunning ? 1 : 0.55)
                VStack(alignment: .leading, spacing: 4) {
                    HStack(spacing: 8) {
                        Text(model.engineRunning ? "代理服务运行中" : "代理服务未运行")
                            .font(.system(size: 17, weight: .semibold))
                            .foregroundStyle(Theme.textPrimary)
                        StatusBadge(
                            text: model.config.mode.title,
                            color: model.config.mode == .standard ? Theme.accent : Theme.green
                        )
                    }
                    Text("本地代理 \(model.config.listenHost):\(model.config.httpsPort) · \(model.config.intercepts.filter { $0.enabled }.count) 组加速规则")
                        .font(.system(size: 12))
                        .foregroundStyle(Theme.textSecondary)
                    if let error = model.engineError {
                        Text(error)
                            .font(.system(size: 11.5))
                            .foregroundStyle(Theme.red)
                    }
                }
                Spacer()
                VStack(alignment: .trailing, spacing: 8) {
                    HStack(spacing: 10) {
                        VStack(alignment: .trailing, spacing: 2) {
                            Text("系统代理")
                                .font(.system(size: 13, weight: .semibold))
                                .foregroundStyle(Theme.textPrimary)
                            Text(proxyOn.wrappedValue ? "已接管系统流量" : "未开启")
                                .font(.system(size: 11))
                                .foregroundStyle(proxyOn.wrappedValue ? Theme.green : Theme.textSecondary)
                        }
                        if model.systemProxyBusy {
                            ProgressView().controlSize(.small).frame(width: 38)
                        } else {
                            Toggle("", isOn: proxyOn)
                                .labelsHidden()
                                .toggleStyle(.switch)
                                .tint(Theme.accent)
                        }
                    }
                    HStack(spacing: 8) {
                        if model.certInfo.trusted {
                            Button("还原根证书") { model.restoreCertificate() }
                                .buttonStyle(.bordered)
                                .controlSize(.small)
                                .disabled(model.certBusy || model.restoreAllBusy)
                        } else {
                            Button("安装并信任根证书") { model.installCertificate() }
                                .buttonStyle(.borderedProminent)
                                .controlSize(.small)
                                .disabled(model.certBusy || model.restoreAllBusy)
                        }
                        Button {
                            model.restoreAll()
                        } label: {
                            HStack(spacing: 4) {
                                if model.restoreAllBusy {
                                    ProgressView().controlSize(.small)
                                } else {
                                    Image(systemName: "arrow.counterclockwise")
                                }
                                Text("一键还原")
                            }
                        }
                        .buttonStyle(.bordered)
                        .tint(Theme.red)
                        .controlSize(.small)
                        .disabled(model.restoreAllBusy || model.certBusy || model.systemProxyBusy)
                    }
                }
            }
        }
    }

    private var statsGrid: some View {
        VStack(alignment: .leading, spacing: 10) {
            LazyVGrid(columns: Array(repeating: GridItem(.flexible(), spacing: 12), count: 4), spacing: 12) {
                StatCard(icon: "arrow.up.arrow.down", title: "总请求", value: "\(model.counters.totalRequests)", subtitle: "本次运行", tint: Theme.accent)
                StatCard(icon: "bolt.fill", title: "拦截加速", value: "\(model.counters.intercepted)", subtitle: "规则处理", tint: Theme.purple)
                StatCard(icon: "arrow.triangle.branch", title: "直连隧道", value: "\(model.counters.tunneled)", subtitle: "DNS 优选直连", tint: Theme.green)
                StatCard(icon: "hand.raised.fill", title: "已阻断", value: "\(model.counters.blocked)", subtitle: "失败 \(model.counters.failed) 次", tint: Theme.orange)
            }
            Text("下行 \(formatBytes(model.counters.bytesOut)) · 上行 \(formatBytes(model.counters.bytesIn))")
                .font(.system(size: 11.5))
                .foregroundStyle(Theme.textTertiary)
                .padding(.leading, 4)
        }
    }

    private var modeCard: some View {
        Card {
            VStack(alignment: .leading, spacing: 12) {
                SectionTitle(title: "加速模式", subtitle: "默认模式需要信任本地根证书，可随时在「根证书」页一键还原")
                ModeSelector(model: model)
            }
        }
    }

    private var dnsAndLogs: some View {
        HStack(alignment: .top, spacing: 14) {
            Card {
                VStack(alignment: .leading, spacing: 10) {
                    HStack {
                        SectionTitle(title: "DNS 优选")
                        Spacer()
                        Button("测速") {
                            model.selectedPage = .dns
                        }
                        .buttonStyle(.plain)
                        .font(.system(size: 12, weight: .medium))
                        .foregroundStyle(Theme.accent)
                    }
                    if model.recentResolutions.isEmpty {
                        Text("暂无解析记录，访问被加速域名后会自动测速并选择最快 IP。")
                            .font(.system(size: 12))
                            .foregroundStyle(Theme.textSecondary)
                            .fixedSize(horizontal: false, vertical: true)
                    } else {
                        ForEach(Array(model.recentResolutions.prefix(4).enumerated()), id: \.offset) { _, res in
                            HStack(spacing: 8) {
                                Text(res.host)
                                    .font(.system(size: 12, weight: .medium, design: .monospaced))
                                    .foregroundStyle(Theme.textPrimary)
                                    .lineLimit(1)
                                Spacer()
                                Text(res.summary)
                                    .font(.system(size: 11, design: .monospaced))
                                    .foregroundStyle(Theme.textSecondary)
                                    .lineLimit(1)
                            }
                        }
                    }
                }
            }

            Card {
                VStack(alignment: .leading, spacing: 10) {
                    HStack {
                        SectionTitle(title: "最近日志")
                        Spacer()
                        Button("全部") {
                            model.selectedPage = .logs
                        }
                        .buttonStyle(.plain)
                        .font(.system(size: 12, weight: .medium))
                        .foregroundStyle(Theme.accent)
                    }
                    let recent = Array(model.logs.suffix(6))
                    if recent.isEmpty {
                        Text("暂无日志")
                            .font(.system(size: 12))
                            .foregroundStyle(Theme.textSecondary)
                    } else {
                        ForEach(recent) { entry in
                            LogRow(entry: entry)
                        }
                    }
                }
            }
        }
    }
}
