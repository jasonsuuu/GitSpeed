import SwiftUI
import GitSpeedCore

struct SettingsView: View {
    @ObservedObject var model: AppModel
    @State private var showResetConfirm = false

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 18) {
                PageHeader(title: "设置", subtitle: "本地数据、配置文件与关于信息")

                Card {
                    VStack(alignment: .leading, spacing: 12) {
                        SectionTitle(title: "本地数据", subtitle: "所有配置与证书都保存在本机用户目录，不会上传")
                        VStack(alignment: .leading, spacing: 9) {
                            InfoRow(label: "数据目录", value: AppPaths.baseDir.path, mono: true)
                            InfoRow(label: "配置文件", value: AppPaths.configFile.path, mono: true)
                            InfoRow(label: "证书目录", value: AppPaths.caDir.path, mono: true)
                            InfoRow(label: "日志文件", value: AppPaths.logFile.path, mono: true)
                        }
                        HStack(spacing: 10) {
                            Button("打开数据目录") { model.openDataFolder() }
                                .buttonStyle(.bordered)
                                .controlSize(.small)
                            Button("打开日志文件") { model.openLogFile() }
                                .buttonStyle(.bordered)
                                .controlSize(.small)
                            Button("重新加载配置") { model.reloadConfigFromDisk() }
                                .buttonStyle(.bordered)
                                .controlSize(.small)
                            Spacer()
                            Button("恢复默认配置") { showResetConfirm = true }
                                .buttonStyle(.bordered)
                                .controlSize(.small)
                                .tint(Theme.red)
                        }
                    }
                }

                Card {
                    VStack(alignment: .leading, spacing: 12) {
                        SectionTitle(title: "关于 GitSpeed")
                        InfoRow(label: "版本", value: GitSpeedInfo.version)
                        InfoRow(label: "实现", value: "Swift + SwiftNIO + SwiftUI 原生 macOS 应用（无 Electron / Web 前端）")
                        InfoRow(label: "参考", value: "https://github.com/docmirror/dev-sidecar")
                        Divider().opacity(0.5)
                        Text("GitSpeed 是一个本地开发者边车工具：通过本地 HTTP/HTTPS 代理、DNS 优选、SNI 改写、镜像代理与重定向规则，加速 GitHub、Docker Hub、Google 静态资源等开发资源的访问。默认模式会使用本地根证书做 HTTPS 拦截，根证书可随时一键还原。")
                            .font(.system(size: 12))
                            .foregroundStyle(Theme.textSecondary)
                            .fixedSize(horizontal: false, vertical: true)
                    }
                }
            }
        }
        .confirmationDialog("恢复默认配置？", isPresented: $showResetConfirm, titleVisibility: .visible) {
            Button("恢复默认", role: .destructive) { model.resetConfig() }
            Button("取消", role: .cancel) {}
        } message: {
            Text("将覆盖 config.json 中的自定义端口、规则与 DNS 设置，根证书文件不受影响。")
        }
    }
}
