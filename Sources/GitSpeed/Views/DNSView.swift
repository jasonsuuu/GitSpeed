import SwiftUI
import GitSpeedCore

struct DNSView: View {
    @ObservedObject var model: AppModel

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 18) {
                PageHeader(title: "DNS 优选", subtitle: "预设 IP / DoH 解析 + 并发 TCP 测速，自动选择延迟最低的可用 IP")

                testCard
                if let result = model.dnsTestResult {
                    resultCard(result)
                }
                recentCard
                configCard
            }
        }
    }

    private var testCard: some View {
        Card {
            VStack(alignment: .leading, spacing: 14) {
                SectionTitle(title: "域名测速", subtitle: "输入域名测试预设 IP 或 DoH 解析结果（端口 443）")
                HStack(spacing: 10) {
                    TextField("例如 github.com / api.github.com", text: $model.dnsTestHost)
                        .textFieldStyle(.plain)
                        .font(.system(size: 13, design: .monospaced))
                        .padding(.horizontal, 11)
                        .padding(.vertical, 9)
                        .background(Color.black.opacity(0.035))
                        .clipShape(RoundedRectangle(cornerRadius: 9, style: .continuous))
                        .overlay(RoundedRectangle(cornerRadius: 9, style: .continuous).stroke(Theme.border, lineWidth: 1))
                        .onSubmit { model.runDNSTest() }
                    Button {
                        model.runDNSTest()
                    } label: {
                        HStack(spacing: 6) {
                            if model.dnsTesting {
                                ProgressView().controlSize(.small)
                            }
                            Text(model.dnsTesting ? "测速中…" : "开始测速")
                        }
                    }
                    .buttonStyle(.borderedProminent)
                    .controlSize(.large)
                    .disabled(model.dnsTesting)
                }
            }
        }
    }

    private func resultCard(_ result: DNSResolution) -> some View {
        Card {
            VStack(alignment: .leading, spacing: 12) {
                HStack(spacing: 10) {
                    SectionTitle(title: "测速结果 · \(result.host)", subtitle: "来源：\(result.source)")
                    Spacer()
                    if let chosen = result.chosen {
                        StatusBadge(text: "优选 \(chosen)", color: Theme.green, icon: "checkmark")
                    } else if let error = result.error {
                        StatusBadge(text: error, color: Theme.red)
                    }
                }
                if result.candidates.isEmpty {
                    Text(result.error ?? "没有解析到可用 IP")
                        .font(.system(size: 12))
                        .foregroundStyle(Theme.textSecondary)
                } else {
                    VStack(spacing: 0) {
                        ForEach(result.candidates) { candidate in
                            HStack(spacing: 10) {
                                Image(systemName: candidate.ip == result.chosen ? "checkmark.circle.fill" : "circle")
                                    .font(.system(size: 13))
                                    .foregroundStyle(candidate.ip == result.chosen ? Theme.green : Theme.textTertiary)
                                Text(candidate.ip)
                                    .font(.system(size: 12.5, weight: .medium, design: .monospaced))
                                    .foregroundStyle(Theme.textPrimary)
                                Text(candidate.source)
                                    .font(.system(size: 11))
                                    .foregroundStyle(Theme.textTertiary)
                                Spacer()
                                if let latency = candidate.latencyMs {
                                    Text(String(format: "%.0f ms", latency))
                                        .font(.system(size: 12, weight: .semibold, design: .monospaced))
                                        .foregroundStyle(latency < 200 ? Theme.green : (latency < 600 ? Theme.orange : Theme.red))
                                } else {
                                    Text(candidate.error ?? "未测速")
                                        .font(.system(size: 11.5))
                                        .foregroundStyle(Theme.red)
                                }
                            }
                            .padding(.vertical, 8)
                            Divider().opacity(0.4)
                        }
                    }
                }
            }
        }
    }

    private var recentCard: some View {
        Card {
            VStack(alignment: .leading, spacing: 10) {
                SectionTitle(title: "最近解析记录")
                if model.recentResolutions.isEmpty {
                    Text("暂无记录")
                        .font(.system(size: 12))
                        .foregroundStyle(Theme.textSecondary)
                } else {
                    ForEach(Array(model.recentResolutions.sorted { $0.host < $1.host }.enumerated()), id: \.offset) { _, res in
                        HStack(spacing: 8) {
                            Text(res.host)
                                .font(.system(size: 12, weight: .medium, design: .monospaced))
                                .foregroundStyle(Theme.textPrimary)
                            Spacer()
                            if let chosen = res.chosen, let best = res.candidates.first(where: { $0.ip == chosen }), let latency = best.latencyMs {
                                Text(String(format: "%.0f ms", latency))
                                    .font(.system(size: 11, design: .monospaced))
                                    .foregroundStyle(Theme.textSecondary)
                            }
                            Text(res.summary)
                                .font(.system(size: 11.5, design: .monospaced))
                                .foregroundStyle(Theme.textSecondary)
                                .lineLimit(1)
                        }
                        .padding(.vertical, 3)
                    }
                }
            }
        }
    }

    private var configCard: some View {
        Card {
            VStack(alignment: .leading, spacing: 14) {
                SectionTitle(title: "当前 DNS 配置", subtitle: "配置保存在 config.json，可手动编辑后重新加载")

                VStack(alignment: .leading, spacing: 6) {
                    Text("DoH 提供方")
                        .font(.system(size: 12, weight: .semibold))
                        .foregroundStyle(Theme.textPrimary)
                    ForEach(Array(model.config.dns.providers.keys.sorted()), id: \.self) { name in
                        HStack(spacing: 8) {
                            Text(name)
                                .font(.system(size: 11.5, weight: .medium, design: .monospaced))
                                .foregroundStyle(Theme.accent)
                                .frame(width: 80, alignment: .leading)
                            Text(model.config.dns.providers[name]?.server ?? "")
                                .font(.system(size: 11.5, design: .monospaced))
                                .foregroundStyle(Theme.textSecondary)
                        }
                    }
                }

                Divider().opacity(0.5)

                VStack(alignment: .leading, spacing: 6) {
                    Text("域名映射（\(model.config.dns.mapping.count) 条）")
                        .font(.system(size: 12, weight: .semibold))
                        .foregroundStyle(Theme.textPrimary)
                    ForEach(Array(model.config.dns.mapping.keys.sorted().prefix(12)), id: \.self) { key in
                        HStack(spacing: 8) {
                            Text(key)
                                .font(.system(size: 11.5, design: .monospaced))
                                .foregroundStyle(Theme.textPrimary)
                            Spacer()
                            Text("→ \(model.config.dns.mapping[key] ?? "")")
                                .font(.system(size: 11.5, design: .monospaced))
                                .foregroundStyle(Theme.textSecondary)
                        }
                    }
                }

                Divider().opacity(0.5)

                VStack(alignment: .leading, spacing: 8) {
                    Text("预设 IP（\(model.config.dns.preSetIpList.count) 组）")
                        .font(.system(size: 12, weight: .semibold))
                        .foregroundStyle(Theme.textPrimary)
                    ForEach(Array(model.config.dns.preSetIpList.keys.sorted()), id: \.self) { domain in
                        VStack(alignment: .leading, spacing: 4) {
                            Text(domain)
                                .font(.system(size: 11.5, weight: .medium, design: .monospaced))
                                .foregroundStyle(Theme.textPrimary)
                            Text((model.config.dns.preSetIpList[domain] ?? []).joined(separator: "  "))
                                .font(.system(size: 10.5, design: .monospaced))
                                .foregroundStyle(Theme.textSecondary)
                                .textSelection(.enabled)
                        }
                    }
                }
            }
        }
    }
}
