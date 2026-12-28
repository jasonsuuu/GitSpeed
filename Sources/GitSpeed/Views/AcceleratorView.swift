import SwiftUI
import AppKit
import GitSpeedCore

struct AcceleratorView: View {
    @ObservedObject var model: AppModel
    @State private var hostText = ""
    @State private var httpsPortText = ""
    @State private var httpPortText = ""
    @State private var loaded = false
    @State private var expandedGroups: Set<UUID> = []

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 18) {
                PageHeader(title: "加速服务", subtitle: "请求拦截、SNI 改写、镜像代理与 DNS 优选")

                Card {
                    VStack(alignment: .leading, spacing: 12) {
                        SectionTitle(title: "加速模式", subtitle: "安全模式仅做 DNS 优选与直连隧道，不会解密 HTTPS 流量")
                        ModeSelector(model: model)
                        if model.config.mode == .standard && !model.certInfo.trusted {
                            HStack(spacing: 8) {
                                Image(systemName: "exclamationmark.triangle.fill")
                                    .foregroundStyle(Theme.orange)
                                Text("默认模式需要信任根证书才能拦截 HTTPS，否则浏览器会提示证书不受信任。")
                                    .font(.system(size: 12))
                                    .foregroundStyle(Theme.textSecondary)
                                Spacer()
                                Button("去安装") { model.selectedPage = .certificate }
                                    .buttonStyle(.borderedProminent)
                                    .controlSize(.small)
                            }
                            .padding(10)
                            .background(Theme.orange.opacity(0.08))
                            .clipShape(RoundedRectangle(cornerRadius: 9, style: .continuous))
                        }
                    }
                }

                Card {
                    VStack(alignment: .leading, spacing: 14) {
                        SectionTitle(title: "功能开关")
                        ToggleRow(
                            title: "请求拦截（MITM）",
                            subtitle: "仅默认模式生效：对命中规则的 HTTPS 域名签发临时证书并应用 SNI / 代理 / 重定向规则",
                            isOn: Binding(
                                get: { model.config.enableIntercept },
                                set: { value in model.updateConfig { $0.enableIntercept = value } }
                            )
                        )
                        Divider().opacity(0.5)
                        ToggleRow(
                            title: "DNS 优选",
                            subtitle: "优先使用预设 IP 或 DoH 解析，并测速选择延迟最低的 IP 连接",
                            isOn: Binding(
                                get: { model.config.enableDnsOptimization },
                                set: { value in model.updateConfig { $0.enableDnsOptimization = value } }
                            )
                        )
                        Divider().opacity(0.5)
                        ToggleRow(
                            title: "IP 延迟测速",
                            subtitle: "对候选 IP 并发 TCP 握手测速，自动挑选最快的存活 IP",
                            isOn: Binding(
                                get: { model.config.enableSpeedTest },
                                set: { value in model.updateConfig { $0.enableSpeedTest = value } }
                            ),
                            disabled: !model.config.enableDnsOptimization
                        )
                        Divider().opacity(0.5)
                        ToggleRow(
                            title: "代理 HTTP 请求",
                            subtitle: "同时设置系统 HTTP 代理到本地端口；默认仅代理 HTTPS 请求",
                            isOn: Binding(
                                get: { model.config.enableHttpProxy },
                                set: { value in
                                    model.updateConfig { $0.enableHttpProxy = value }
                                    if model.systemProxyStatus?.enabledByUs == true {
                                        model.setSystemProxy(true)
                                    }
                                }
                            )
                        )
                    }
                }

                Card {
                    VStack(alignment: .leading, spacing: 14) {
                        SectionTitle(title: "监听端口", subtitle: "修改后需要重启本地代理服务；端口被占用时启动会失败")
                        HStack(alignment: .bottom, spacing: 12) {
                            field(title: "监听地址", text: $hostText, width: 150)
                            field(title: "HTTPS 代理端口", text: $httpsPortText, width: 130)
                            field(title: "HTTP 代理端口", text: $httpPortText, width: 130)
                            Spacer()
                            Button("应用并重启") {
                                model.applyNetworkSettings(
                                    host: hostText,
                                    httpsPort: Int(httpsPortText) ?? model.config.httpsPort,
                                    httpPort: Int(httpPortText) ?? model.config.httpPort
                                )
                            }
                            .buttonStyle(.borderedProminent)
                            .controlSize(.regular)
                        }
                    }
                }

                Card {
                    VStack(alignment: .leading, spacing: 12) {
                        HStack {
                            SectionTitle(
                                title: "拦截规则",
                                subtitle: "共 \(model.config.intercepts.filter { $0.enabled }.count) 组启用，\(totalRuleCount) 条规则 · 修改配置文件后可重新加载"
                            )
                            Spacer()
                            Button("在访达中显示配置") {
                                NSWorkspace.shared.activateFileViewerSelecting([AppPaths.configFile])
                            }
                            .buttonStyle(.bordered)
                            .controlSize(.small)
                            Button("重新加载配置") {
                                model.reloadConfigFromDisk()
                                syncFieldsFromConfig()
                            }
                            .buttonStyle(.bordered)
                            .controlSize(.small)
                        }

                        ForEach(model.config.intercepts) { group in
                            ruleGroupRow(group)
                        }
                    }
                }
            }
        }
        .onAppear {
            if !loaded {
                syncFieldsFromConfig()
                loaded = true
            }
        }
    }

    private var totalRuleCount: Int {
        model.config.intercepts.reduce(0) { $0 + $1.rules.count }
    }

    private func syncFieldsFromConfig() {
        hostText = model.config.listenHost
        httpsPortText = "\(model.config.httpsPort)"
        httpPortText = "\(model.config.httpPort)"
    }

    private func field(title: String, text: Binding<String>, width: CGFloat) -> some View {
        VStack(alignment: .leading, spacing: 5) {
            Text(title)
                .font(.system(size: 11.5, weight: .medium))
                .foregroundStyle(Theme.textSecondary)
            TextField("", text: text)
                .textFieldStyle(.plain)
                .font(.system(size: 12.5, design: .monospaced))
                .padding(.horizontal, 9)
                .padding(.vertical, 7)
                .frame(width: width)
                .background(Color.black.opacity(0.035))
                .clipShape(RoundedRectangle(cornerRadius: 8, style: .continuous))
                .overlay(RoundedRectangle(cornerRadius: 8, style: .continuous).stroke(Theme.border, lineWidth: 1))
        }
    }

    private func ruleGroupRow(_ group: InterceptGroup) -> some View {
        let isExpanded = expandedGroups.contains(group.id)
        return VStack(alignment: .leading, spacing: 0) {
            HStack(spacing: 10) {
                Button {
                    model.updateConfig { cfg in
                        if let idx = cfg.intercepts.firstIndex(where: { $0.id == group.id }) {
                            cfg.intercepts[idx].enabled.toggle()
                        }
                    }
                } label: {
                    Image(systemName: group.enabled ? "checkmark.circle.fill" : "circle")
                        .foregroundStyle(group.enabled ? Theme.accent : Theme.textTertiary)
                        .font(.system(size: 15))
                }
                .buttonStyle(.plain)

                Text(group.domainPattern)
                    .font(.system(size: 12.5, weight: .semibold, design: .monospaced))
                    .foregroundStyle(group.enabled ? Theme.textPrimary : Theme.textTertiary)

                Text("\(group.rules.count) 条")
                    .font(.system(size: 10.5, weight: .medium))
                    .foregroundStyle(Theme.textSecondary)
                    .padding(.horizontal, 7)
                    .padding(.vertical, 2)
                    .background(Color.black.opacity(0.05))
                    .clipShape(Capsule())

                Spacer()

                Button {
                    if isExpanded {
                        expandedGroups.remove(group.id)
                    } else {
                        expandedGroups.insert(group.id)
                    }
                } label: {
                    Image(systemName: isExpanded ? "chevron.up" : "chevron.down")
                        .font(.system(size: 11, weight: .semibold))
                        .foregroundStyle(Theme.textSecondary)
                        .frame(width: 24, height: 24)
                        .background(Color.black.opacity(0.04))
                        .clipShape(Circle())
                }
                .buttonStyle(.plain)
            }
            .padding(.vertical, 8)

            if isExpanded {
                VStack(alignment: .leading, spacing: 8) {
                    ForEach(group.rules) { rule in
                        VStack(alignment: .leading, spacing: 3) {
                            Text(rule.pathPattern)
                                .font(.system(size: 11, design: .monospaced))
                                .foregroundStyle(Theme.textSecondary)
                                .textSelection(.enabled)
                            Text(rule.action.summary)
                                .font(.system(size: 11.5, weight: .medium))
                                .foregroundStyle(Theme.textPrimary)
                        }
                        .padding(9)
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .background(Color.black.opacity(0.028))
                        .clipShape(RoundedRectangle(cornerRadius: 8, style: .continuous))
                    }
                }
                .padding(.bottom, 10)
            }

            Divider().opacity(0.45)
        }
    }
}
