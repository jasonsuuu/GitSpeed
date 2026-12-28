import SwiftUI
import GitSpeedCore

struct CertificateView: View {
    @ObservedObject var model: AppModel
    @State private var showRegenerateConfirm = false

    private var canRestore: Bool {
        model.certInfo.certInSystemKeychain || model.certInfo.certInLoginKeychain || model.certInfo.trusted
    }

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 18) {
                PageHeader(title: "根证书", subtitle: "默认模式签发的本地根证书仅保存在本机，安装信任后可随时一键还原")

                statusCard
                actionsCard
                explainCard
                autoRestoreCard
            }
        }
        .confirmationDialog(
            "重新生成根证书？",
            isPresented: $showRegenerateConfirm,
            titleVisibility: .visible
        ) {
            Button("重新生成", role: .destructive) {
                model.regenerateCertificate()
            }
            Button("取消", role: .cancel) {}
        } message: {
            Text("将先还原旧根证书（如存在历史管理员域信任会请求授权），再生成新的根证书；新证书需要重新安装信任。")
        }
    }

    private var statusCard: some View {
        Card {
            VStack(alignment: .leading, spacing: 16) {
                HStack(spacing: 14) {
                    ZStack {
                        RoundedRectangle(cornerRadius: 12, style: .continuous)
                            .fill((model.certInfo.trusted ? Theme.green : Theme.orange).opacity(0.13))
                            .frame(width: 46, height: 46)
                        Image(systemName: model.certInfo.trusted ? "checkmark.shield.fill" : "shield.lefthalf.filled")
                            .font(.system(size: 20, weight: .semibold))
                            .foregroundStyle(model.certInfo.trusted ? Theme.green : Theme.orange)
                    }
                    VStack(alignment: .leading, spacing: 4) {
                        HStack(spacing: 8) {
                            Text(model.certInfo.trusted ? "根证书已安装并信任" : (model.certInfo.exists ? "根证书已生成，尚未信任" : "尚未生成根证书"))
                                .font(.system(size: 16, weight: .semibold))
                                .foregroundStyle(Theme.textPrimary)
                            if model.certInfo.trusted {
                                StatusBadge(text: "已信任", color: Theme.green, icon: "checkmark")
                            } else {
                                StatusBadge(text: "未信任", color: Theme.orange)
                            }
                        }
                        Text(model.certInfo.trusted ? "默认模式可以正常拦截并加速 HTTPS 请求" : "安装并信任后，默认模式的 HTTPS 加速才会生效")
                            .font(.system(size: 12))
                            .foregroundStyle(Theme.textSecondary)
                    }
                    Spacer()
                    if model.certBusy {
                        ProgressView().controlSize(.small)
                    }
                }

                Divider().opacity(0.5)

                VStack(alignment: .leading, spacing: 9) {
                    InfoRow(label: "证书名称", value: model.certInfo.subject.isEmpty ? "GitSpeed Local CA" : model.certInfo.subject)
                    InfoRow(label: "SHA-1", value: model.certInfo.sha1.isEmpty ? "-" : model.certInfo.sha1, mono: true)
                    InfoRow(label: "有效期至", value: model.certInfo.notAfter.isEmpty ? "-" : model.certInfo.notAfter, mono: true)
                    InfoRow(label: "系统钥匙串", value: model.certInfo.certInSystemKeychain ? "已存在" : "不存在")
                    InfoRow(label: "登录钥匙串", value: model.certInfo.certInLoginKeychain ? "已存在" : "不存在")
                    InfoRow(label: "证书路径", value: model.certInfo.certPath, mono: true)
                }
            }
        }
    }

    private var actionsCard: some View {
        Card {
            VStack(alignment: .leading, spacing: 14) {
                SectionTitle(title: "操作")
                HStack(spacing: 10) {
                    Button {
                        model.installCertificate()
                    } label: {
                        Label(model.certInfo.trusted ? "重新安装信任" : "安装并信任根证书", systemImage: "checkmark.shield")
                    }
                    .buttonStyle(.borderedProminent)
                    .controlSize(.large)
                    .disabled(model.certBusy)

                    Button {
                        model.restoreCertificate()
                    } label: {
                        Label("还原根证书（卸载信任）", systemImage: "arrow.uturn.backward.circle")
                    }
                    .buttonStyle(.bordered)
                    .controlSize(.large)
                    .tint(canRestore ? Theme.red : Theme.textTertiary)
                    .disabled(model.certBusy || !canRestore)

                    Spacer()

                    Button {
                        showRegenerateConfirm = true
                    } label: {
                        Label("重新生成", systemImage: "arrow.triangle.2.circlepath")
                    }
                    .buttonStyle(.bordered)
                    .controlSize(.large)
                    .disabled(model.certBusy)

                    Button {
                        model.exportCertificate()
                    } label: {
                        Label("导出证书", systemImage: "square.and.arrow.up")
                    }
                    .buttonStyle(.bordered)
                    .controlSize(.large)
                    .disabled(model.certBusy)
                }
                Text("安装与还原使用当前用户的信任设置（写入/移除登录钥匙串），通常无需管理员密码；还原会立即恢复到安装前的状态，之后可随时重新安装。")
                    .font(.system(size: 11.5))
                    .foregroundStyle(Theme.textSecondary)
                    .fixedSize(horizontal: false, vertical: true)
            }
        }
    }

    private var explainCard: some View {
        Card {
            VStack(alignment: .leading, spacing: 10) {
                SectionTitle(title: "工作原理")
                bullet("根证书在首次启动时于本机随机生成，仅保存在 ~/.git-speed/ca 目录，不会上传或共享。")
                bullet("默认模式下，仅对命中拦截规则的域名动态签发独立证书（缓存在 leaves 目录），其他域名直接隧道转发、不改证书。")
                bullet("安全模式不需要也不使用根证书；如需彻底清理，点击「还原根证书」即可。")
                bullet("Firefox 使用独立证书库，如需在 Firefox 中生效，可在其证书设置中手动导入导出的根证书。")
            }
        }
    }

    private var autoRestoreCard: some View {
        Card {
            VStack(alignment: .leading, spacing: 14) {
                SectionTitle(title: "自动还原选项")
                ToggleRow(
                    title: "退出应用时自动还原根证书",
                    subtitle: "退出 GitSpeed 时移除信任设置并删除证书",
                    isOn: Binding(
                        get: { model.config.autoRestoreCertOnQuit },
                        set: { value in model.updateConfig { $0.autoRestoreCertOnQuit = value } }
                    )
                )
                Divider().opacity(0.5)
                ToggleRow(
                    title: "切换到安全模式时自动还原根证书",
                    subtitle: "安全模式不拦截 HTTPS，切换后自动卸载根证书信任",
                    isOn: Binding(
                        get: { model.config.autoRestoreCertInSafeMode },
                        set: { value in model.updateConfig { $0.autoRestoreCertInSafeMode = value } }
                    )
                )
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
