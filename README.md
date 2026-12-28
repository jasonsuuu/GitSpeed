# GitSpeed

> macOS 本地开发者边车 —— 用本地代理 + 规则引擎，让 GitHub、Docker Hub、Google 等开发资源的访问与下载更快。

原生 **Swift + SwiftNIO + SwiftUI** 实现，无 Electron、无 Web 前端、无云端依赖，所有配置与证书都只保存在本机。

## 功能特性

- **本地 HTTPS 代理**：默认监听 `127.0.0.1:32181`（可选同时开启 HTTP `32180`），按域名 + 路径规则执行
  - 重定向到加速镜像、SNI 改写直连、反向代理镜像、忽略证书校验、直接成功 / 阻断等
- **内置加速规则**（整理自 [dev-sidecar](https://github.com/docmirror/dev-sidecar) 默认配置，可在「加速服务」页按组开关，或在 `config.json` 中自定义规则）：
  - GitHub：Release / 源码压缩包下载、API、静态资源、Raw / 头像、Gist、GitHub Pages
  - Docker Hub、Google Fonts / GStatic / Google APIs、reCAPTCHA、HuggingFace、jsDelivr、Gravatar 等
- **DNS 优选**：预设 IP + DoH（Cloudflare / Quad9 / 阿里 / Rubyfish）解析，并发 TCP 延迟测速，自动选最快可用 IP 并做短期缓存
- **系统代理一键接管**：自动识别当前网络服务，备份原有代理设置；关闭开关或退出应用时自动还原
- **本地根证书**：首次启动自动生成 CA，一键安装信任 / 一键还原 / 重新生成，按域名签发并缓存临时证书
- **两种加速模式**
  - **默认模式**：MITM 拦截 + SNI 加速，需要信任本地根证书
  - **安全模式**：仅 DNS 优选 + 直连隧道，不解密 HTTPS，无需安装证书
- **一键还原**：首页或侧边栏点击「一键还原」，停止代理服务并还原、强制清理所有网络服务上的本机代理，清空 DNS 缓存、还原根证书信任并刷新系统 DNS 缓存，快速回到干净状态
- **原生界面**：首页仪表盘（拦截 / 隧道 / 阻断计数与流量）、加速服务（规则组与单条规则开关）、系统代理、根证书、DNS 优选测速、日志、设置；统一品牌图标
- **菜单栏常驻**：快速查看状态、开关系统代理

## 系统要求

- macOS 14 Sonoma 及以上
- 当前 Release 为 Apple Silicon（arm64）构建

## 安装（DMG）

1. 前往 [Releases](https://github.com/jasonsuuu/GitSpeed/releases) 下载最新版 `GitSpeed-<版本>-macOS-arm64.dmg`
2. 打开 DMG，把 `GitSpeed.app` 拖入「应用程序」
3. 首次启动：应用为本地 ad-hoc 签名、未经 Apple 公证，若被 Gatekeeper 拦截：
   - 在「应用程序」中 **右键 → 打开**；或
   - 在终端执行 `xattr -dr com.apple.quarantine /Applications/GitSpeed.app`
   - 若仍被拦截，到「系统设置 → 隐私与安全性」底部点击「仍要打开」

## 快速开始

1. 启动 GitSpeed，在首页或「加速服务」选择模式（推荐先用 **默认模式**）
2. 点击 **安装并信任根证书**（写入当前用户信任设置；如系统要求授权则输入登录密码）
3. 打开 **系统代理** 开关（菜单栏图标里也可以切换），状态变为「已接管系统流量」
4. 正常访问 `github.com`、下载 Release 或克隆仓库，回到首页查看拦截统计与流量
5. 不需要时：关闭系统代理开关即可还原原代理设置；根证书可在「根证书」页一键还原；也可以在首页或侧边栏点击「**一键还原**」一次性停止服务、清理系统代理、清空 DNS 缓存并还原根证书

> 应用退出时会自动还原由它开启的系统代理；根证书默认不会自动还原，如需退出时自动还原，可在配置中开启 `autoRestoreCertOnQuit`。

## 界面导览

| 页面 | 作用 |
|---|---|
| 首页 | 运行状态、系统代理开关、一键还原、请求统计、加速模式切换 |
| 加速服务 | 模式切换、功能开关（请求拦截 / DNS 优选 / 延迟测速 / HTTP 代理）、监听地址与端口、规则组开关与规则明细（应用并重启 / 在访达中显示配置 / 重新加载配置） |
| 系统代理 | 查看当前网络服务、代理状态、绕过域名列表（保存并应用 / 恢复默认列表） |
| 根证书 | 根证书信息与信任状态、安装并信任 / 还原（卸载信任）/ 重新生成 / 导出证书、自动还原选项 |
| DNS 优选 | 对任意域名测速（预设 IP 或 DoH），查看候选 IP 延迟与最近记录、DNS 配置 |
| 日志 | 查看运行日志，按级别筛选与搜索、自动滚动、打开日志文件、清空 |
| 设置 | 数据目录与配置文件位置、打开日志、重新加载 / 恢复默认配置、关于信息 |

## 从源码构建

依赖 Xcode 命令行工具（Swift 5.10+，已在 Swift 6.2 工具链验证）与 macOS 14 SDK。

```bash
# 编译并运行（调试）
swift run

# 打包成 .app（release）
./scripts/build-app.sh
open dist/GitSpeed.app
```

`scripts/build-app.sh` 会执行 `swift build -c release`，把二进制、`scripts/Info.plist` 与 `scripts/AppIcon.icns` 组装为 `dist/GitSpeed.app`，并做 ad-hoc 签名。

> ⚠️ 测试套件包含会实际修改系统代理与证书信任的集成测试（`SystemProxyTests`、`CertificateTrustTests`），运行 `swift test` 前请确认可接受。

## 数据与配置

所有本地数据位于 `~/.git-speed/`（可用环境变量 `GITSPEED_HOME` 覆盖）：

```
~/.git-speed/
├── config.json          # 运行配置（端口、模式、规则组、DNS 配置等）
├── state.json           # 运行时状态（系统代理备份等）
├── ca/                  # 本地根证书与按域名缓存的临时证书
│   ├── git-speed.ca.crt
│   ├── git-speed.ca.key.pem
│   └── leaves/
└── logs/app.log         # 应用日志
```

常用配置项（`~/.git-speed/config.json`，修改后可在「设置」页重新加载）：

| 字段 | 默认值 | 说明 |
|---|---|---|
| `mode` | `"default"` | `default` 默认模式（MITM）/ `safe` 安全模式（仅隧道） |
| `listenHost` | `"127.0.0.1"` | 本地监听地址 |
| `httpsPort` | `32181` | HTTPS 代理端口 |
| `httpPort` | `32180` | HTTP 代理端口（`enableHttpProxy` 开启时使用） |
| `enableIntercept` | `true` | 默认模式下启用请求拦截（MITM） |
| `enableDnsOptimization` | `true` | 启用 DNS 优选 |
| `enableSpeedTest` | `true` | 对候选 IP 并发测速 |
| `enableHttpProxy` | `false` | 同时代理 HTTP 请求 |
| `autoRestoreCertOnQuit` | `false` | 退出时自动还原根证书信任 |
| `autoRestoreCertInSafeMode` | `false` | 切到安全模式时自动还原根证书信任 |
| `bypassDomains` | `localhost`、`127.0.0.1`、`*.local`、`*.cn`、`*.lan` 等 | 不经过代理的域名 |
| `intercepts` | 见「加速服务」页 | 规则组：`domainPattern` + 规则列表（`pathPattern` + `action`） |
| `dns` | — | DoH 提供方、域名→提供方映射、预设 IP 列表 |

规则 `action` 支持的字段：`redirect`、`proxy`、`sni`、`verifyHost`、`unVerifySsl`、`abort`、`success`、`status`、`cacheDays`、`exclusions`、`requestReplace`、`desc`。

## 工作原理

```
应用 / 浏览器 ──(系统代理 127.0.0.1:32181)──▶ GitSpeed 本地代理
                                               ├── 命中拦截规则 → 本地 CA 签发临时证书（MITM）
                                               │                  ├─ redirect / proxy / sni / abort / success …
                                               │                  └─ 未命中或仅隧道 → DNS 优选 + 直连上游
                                               └── 其它域名 → 直连隧道
```

- 代理基于 SwiftNIO / SwiftNIO-SSL 实现，支持 HTTP/1.1 隧道与 MITM 解密转发。
- DNS 优选在连接上游前解析候选 IP（预设 IP、DoH、系统解析），对其 443 端口并发 TCP 握手测速，择优连接并短期缓存结果。
- 根证书仅在本机生成与保存（`ca/` 目录权限由系统保护），不会上传或同步到任何服务。

## 常见问题

**开启系统代理后浏览器提示证书不受信任？**
默认模式需要先信任根证书，请到「根证书」页安装；或切换到「安全模式」（不解密 HTTPS）。

**访问 HTTPS 站点出现证书警告，但我不希望被解密？**
把该域名加入规则组并关闭对应拦截，或在系统代理页的绕过列表中加入该域名，或直接使用安全模式。

**如何彻底恢复系统状态？**
关闭系统代理开关 → 「根证书」页点还原 → 退出应用。正常退出时系统代理会自动还原；若异常退出，可在系统设置 → 网络 → 代理中手动关闭，或重启应用后它会自动恢复备份的代理配置。

**Release 里的某些镜像打不开？**
内置镜像（如 `ghp.ci` 等）是第三方公共服务，可用性随时间变化。可在「加速服务」页修改规则或关闭对应规则。

## 免责声明

GitSpeed 仅用于加速访问公开的开发资源，不改写任何受版权保护的内容。请遵守所在地法律法规及目标网站的服务条款；内置第三方镜像与 DoH 服务由对应提供方运营，本项目不保证其可用性与安全性。

## 致谢

- 规则思路与默认配置参考 [docmirror/dev-sidecar](https://github.com/docmirror/dev-sidecar)（MPL-2.0）
- 代理实现基于 [apple/swift-nio](https://github.com/apple/swift-nio) 与 [apple/swift-nio-ssl](https://github.com/apple/swift-nio-ssl)

## 许可证

本项目以 [GNU Affero General Public License v3.0](LICENSE)（SPDX：`AGPL-3.0-only`）开源。

- 可以自由使用、修改和分发本项目；
- 分发本项目或其衍生作品时，必须以同一协议开放全部源代码并保留版权声明；
- 若将修改后的版本部署为网络服务供他人使用，也必须向这些用户提供对应的完整源代码；
- 本软件按「原样」提供，不附带任何明示或暗示的担保。

Copyright (C) 2026 jasonsuuu
