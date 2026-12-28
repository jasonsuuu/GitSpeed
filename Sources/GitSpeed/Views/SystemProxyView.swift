import SwiftUI
import GitSpeedCore

struct SystemProxyView: View {
    @ObservedObject var model: AppModel
    @State private var bypassText = ""
    @State private var loaded = false

    private var proxyOn: Binding<Bool> {
        Binding(
            get: { model.systemProxyStatus?.enabledByUs ?? false },
            set: { model.setSystemProxy($0) }
        )
    }

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 18) {
                PageHeader(title: "系统代理", subtitle: "通过 networksetup 接管 macOS 系统代理，并自动备份原始设置以便还原")

                Card {
                    VStack(alignment: .leading, spacing: 16) {
                        HStack(spacing: 14) {
                            ZStack {
                                RoundedRectangle(cornerRadius: 12, style: .continuous)
                                    .fill(proxyOn.wrappedValue ? Theme.green.opacity(0.14) : Color.black.opacity(0.05))
                                    .frame(width: 46, height: 46)
                                Image(systemName: proxyOn.wrappedValue ? "network.badge.shield.half.filled" : "network")
                                    .font(.system(size: 19, weight: .semibold))
                                    .foregroundStyle(proxyOn.wrappedValue ? Theme.green : Theme.textSecondary)
                            }
                            VStack(alignment: .leading, spacing: 3) {
                                HStack(spacing: 8) {
                                    Text(proxyOn.wrappedValue ? "系统代理已开启" : "系统代理未开启")
                                        .font(.system(size: 16, weight: .semibold))
                                        .foregroundStyle(Theme.textPrimary)
                                    if proxyOn.wrappedValue {
                                        StatusBadge(text: "已接管", color: Theme.green)
                                    }
                                }
                                Text("HTTPS 请求将经由本地 GitSpeed 代理 \(model.config.listenHost):\(model.config.httpsPort)")
                                    .font(.system(size: 12))
                                    .foregroundStyle(Theme.textSecondary)
                            }
                            Spacer()
                            if model.systemProxyBusy {
                                ProgressView().controlSize(.small)
                            } else {
                                Toggle("", isOn: proxyOn)
                                    .labelsHidden()
                                    .toggleStyle(.switch)
                                    .tint(Theme.accent)
                                    .scaleEffect(1.1)
                            }
                        }

                        Divider().opacity(0.5)

                        VStack(alignment: .leading, spacing: 9) {
                            InfoRow(label: "网络服务", value: model.systemProxyStatus?.service ?? "未检测到")
                            InfoRow(
                                label: "HTTPS 代理",
                                value: proxyOn.wrappedValue
                                    ? "\(model.systemProxyStatus?.secureServer ?? "127.0.0.1"):\(model.systemProxyStatus?.securePort ?? model.config.httpsPort)"
                                    : "未设置",
                                mono: true
                            )
                            InfoRow(
                                label: "HTTP 代理",
                                value: model.config.enableHttpProxy
                                    ? "\(model.config.listenHost):\(model.config.httpPort)"
                                    : "关闭（可在加速服务中开启）",
                                mono: true
                            )
                            InfoRow(label: "原始设置", value: proxyOn.wrappedValue ? "已备份，关闭或退出时自动还原" : "尚未修改")
                        }

                        if model.config.mode == .standard && !model.certInfo.trusted {
                            HStack(spacing: 8) {
                                Image(systemName: "exclamationmark.triangle.fill")
                                    .foregroundStyle(Theme.orange)
                                Text("当前为默认模式但根证书未信任，开启系统代理后访问 HTTPS 会出现证书警告。")
                                    .font(.system(size: 12))
                                    .foregroundStyle(Theme.textSecondary)
                                Spacer()
                                Button("安装根证书") { model.selectedPage = .certificate }
                                    .buttonStyle(.bordered)
                                    .controlSize(.small)
                            }
                            .padding(10)
                            .background(Theme.orange.opacity(0.08))
                            .clipShape(RoundedRectangle(cornerRadius: 9, style: .continuous))
                        }
                    }
                }

                Card {
                    VStack(alignment: .leading, spacing: 12) {
                        SectionTitle(
                            title: "绕过代理的域名",
                            subtitle: "每行一个域名，支持 *.example.com 通配符；本地与国内域名默认直连"
                        )
                        TextEditor(text: $bypassText)
                            .font(.system(size: 12, design: .monospaced))
                            .scrollContentBackground(.hidden)
                            .padding(8)
                            .frame(height: 150)
                            .background(Color.black.opacity(0.03))
                            .clipShape(RoundedRectangle(cornerRadius: 9, style: .continuous))
                            .overlay(RoundedRectangle(cornerRadius: 9, style: .continuous).stroke(Theme.border, lineWidth: 1))

                        HStack {
                            Button("恢复默认列表") {
                                bypassText = DefaultConfig.defaultBypassDomains.joined(separator: "\n")
                            }
                            .buttonStyle(.bordered)
                            .controlSize(.small)
                            Spacer()
                            Button("保存并应用") {
                                let domains = bypassText
                                    .split(whereSeparator: \.isNewline)
                                    .map { $0.trimmingCharacters(in: .whitespaces) }
                                    .filter { !$0.isEmpty }
                                model.applyBypassDomains(domains)
                            }
                            .buttonStyle(.borderedProminent)
                            .controlSize(.small)
                        }
                    }
                }

                Card {
                    VStack(alignment: .leading, spacing: 8) {
                        SectionTitle(title: "还原保障")
                        bullet("开启前会自动备份当前网络服务的 HTTP / HTTPS 代理与绕过列表到 state.json")
                        bullet("关闭开关、退出应用时会还原为开启前的状态")
                        bullet("若应用异常退出，下次启动会自动检测并还原，避免断网")
                    }
                }
            }
        }
        .onAppear {
            if !loaded {
                bypassText = model.config.bypassDomains.joined(separator: "\n")
                loaded = true
            }
        }
    }

    private func bullet(_ text: String) -> some View {
        HStack(alignment: .top, spacing: 7) {
            Circle().fill(Theme.accent.opacity(0.6)).frame(width: 5, height: 5).padding(.top, 5)
            Text(text)
                .font(.system(size: 12))
                .foregroundStyle(Theme.textSecondary)
                .fixedSize(horizontal: false, vertical: true)
        }
    }
}
