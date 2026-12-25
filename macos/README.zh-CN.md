# macOS 版

macOS 版保留 Windows 版的核心顺序：Wi‑Fi 模式只在发现指定校园网络时尝试加入，有线模式只在本机有线接口取得 IPv4 后继续；等待所选认证平台确认当前账号和设备在线；确认成功后，才启动所选 VPN。没有发现目标、认证失败或认证期间接入断开时，都会跳过 VPN。

实现使用 macOS 自带的 CoreWLAN、钥匙串、`launchd` 和系统命令，不依赖 Python、Node.js 或第三方 Swift 包。程序以命令行方式安装和运行；首次设置时会启动终端输入账号和密码。

## 需要什么

- macOS 13 或更高版本。
- Apple 命令行开发者工具（Xcode Command Line Tools）。在终端运行 `xcode-select --install`。
- Wi‑Fi 模式需要校园网络名称；有线模式需要网卡接口名，例如 `en6`。两种模式都需要学校认证参数、账号和密码。
- 已安装并完成配置的 VPN 或代理软件。

macOS 版目前支持深澜 `srun_bx1`、Dr.COM/ePortal 的相同网页接口，以及一个可选的锐捷 QuickAuth 网页适配器。后者依据韶关学院学生社区的公开协议观察实现，方便在学校授权的宿舍有线环境做验证，不是学校官方 SDK。验证码、短信、二维码、锐捷桌面客户端协议、Dr.COM UDP 客户端协议以及学校自定义加密方式不在支持范围内。

VPN 支持：

| 类型 | macOS 行为 | 首次准备 |
| --- | --- | --- |
| Clash Verge | 后台打开应用；可选等待本地端口并设置当前接入网络服务的 HTTP/HTTPS 系统代理 | 安装应用、准备节点和混合端口 |
| Tailscale | 运行配置的 `tailscale up` 或等效命令 | 已登录一次；命令行版或包含 CLI 的应用 |
| OpenVPN | 运行命令行客户端，默认使用 `--config {profile} --daemon campusnet` | 安装支持 `--daemon` 的命令行客户端，并确保当前用户有权创建隧道 |
| macOS 自带 VPN | 用 `scutil --nc start` 启动，并等待状态显示 `Connected` | 已在系统设置中保存 VPN |
| 自定义 | 运行指定的可执行文件和参数 | 提供一个无需终端交互、权限已解决的命令 |

macOS 的 WireGuard 应用没有与 Windows 服务相同的通用命令行控制方式，因此没有直接列出 WireGuard 类型。已有 `wg-quick` 或受权限控制的包装命令时，可以通过“自定义”调用。程序不会保存或提示输入 VPN 密码，也不会绕过 `sudo` 或其他权限控制。

Dr.COM 的 `Plain` 和 `Base64` 只是学校接口要求的密码提交格式。`Base64` 可逆，不等于加密；如果登录页或 API 使用 HTTP，密码在局域网传输中可能被读取。学校提供 HTTPS 时应把 `portalBase` 和 `drcom.apiBase` 都设为同一主机的 HTTPS 地址，配置验证会拒绝从 HTTPS 降级到 HTTP。深澜也不提供传输层加密，`srun_bx1` 数据不能代替 HTTPS。

### 韶关学院社区锐捷网页适配

公开学生项目观察到的宿舍流程需要使用网线接入，通过 `2.2.2.2` 探测门户，再由校内 `172.16.253.121` 完成 `PortalJsonAction.do` 与 `quickauth.do` 请求。程序把这一流程实现为单独的 `RuijieQuickAuth` 类型，默认配置不会选择它。

该门户当前观察到的认证请求是明文 HTTP，密码会进入请求网址。首次设置选择该类型时必须明确确认；配置文件还必须设置 `ruijie.allowInsecureHTTP=true`，且 `portalBase` 必须是私有 IPv4 地址。`127.0.0.0/8` 回环地址只用于本机模拟门户测试，不适用于真实学校认证。该适配器不能把学校门户升级成 HTTPS，也不会绕过终端数量、共享、账号锁定或 RSA 登录限制。收到这类状态时会停止并跳过 VPN。

如果 Clash Verge 或其他代理已经启用 TUN，认证流量可能被送往代理而到不了校内门户。使用 TUN 时，需要把 `2.2.2.2/32`、实际校内认证服务器地址以及 `campusnet` 进程设为直连；程序只自动启动其配置的 Clash Verge，不能替其他 TUN 软件修改规则。

## 快速开始

1. 克隆本仓库。
2. 双击 `macos/setup.command`，或者在终端运行：

   ```bash
   cd macos
   ./setup.command
   ```

3. 按提示填写校园网参数、密码和 VPN。密码通过不回显输入保存到 macOS 钥匙串，不写入 `config.json`。
4. 设置结束时可选择安装登录启动项。也可以稍后手动安装：

   ```bash
   .build/release/campusnet install
   ```

5. 先测试一次完整流程：

   ```bash
   .build/release/campusnet test
   ```

安装后会复制程序和配置到：

```text
~/Library/Application Support/CampusNet-AutoConnect/
~/Library/LaunchAgents/io.github.campusnet.autoconnect.plist
```

登录启动项只运行一次，不常驻监控断线。Wi‑Fi 模式登录时不在目标网络附近，或有线模式没有 IPv4 时，不会执行认证或启动 VPN；条件具备后可运行已安装的程序再试一次：

```bash
"$HOME/Library/Application Support/CampusNet-AutoConnect/bin/campusnet" test
```

## 常用命令

在 `macos` 源码目录构建后：

```bash
swift build -c release
.build/release/campusnet status
.build/release/campusnet test
.build/release/campusnet validate
.build/release/campusnet credentials set
.build/release/campusnet install
.build/release/campusnet uninstall
```

`build.sh` 生成当前 Mac 架构的 Release 二进制，并为它写入带固定标识 `io.github.campusnet.autoconnect` 的本机临时签名。需要同时支持 Apple Silicon 与 Intel 时运行：

```bash
./build-universal.sh
```

通用构建脚本会编译 `arm64 + x86_64`，再对合并后的 Mach-O 重新签名并验证。该签名只是 macOS 允许本机运行的 ad-hoc 签名，不是 Apple Developer ID 签名，也没有经过公证。

`uninstall` 只移除登录启动项，保留配置和钥匙串中的密码。更新或删除密码使用 `credentials set` / `credentials delete`。配置、日志、VPN 配置和钥匙串项不要提交到 Git 或发送给他人。

## macOS 特有限制

- CoreWLAN 对 Wi‑Fi 名称有位置权限限制。本程序只请求精确的目标 SSID 并判断是否扫描到该网络，不读取或记录周围其他网络名称；当前网络名称优先由 CoreWLAN 读取，权限不允许时回退到 `networksetup -getairportnetwork`。若系统拒绝扫描或接口已关闭，本次会失败并写入日志，不会把“无法检查”当作“附近没有网络”。
- 受密码保护的校园 Wi‑Fi 需要先在“系统设置 → Wi‑Fi”中成功连接并保存一次。网页认证密码与 Wi‑Fi 预共享密钥是两件事，程序不保存后者。
- 有线模式不会修改网卡服务顺序、DHCP 或 DNS。用 `networksetup -listallhardwareports` 查看 USB、雷雳或内置网卡对应的设备名，并把它写入 `campus.interfaceName`。
- `networksetup` 设置 HTTP/HTTPS 系统代理时，如当前用户无权修改，流程会报错并尝试恢复原代理设置。不会请求或保存管理员密码。
- OpenVPN、`wg-quick` 或自定义命令若需要 root 权限，必须由使用者预先配置受控的提权方式；登录启动项本身不运行在 root 下。
- 从源码重新构建后，macOS 可能把新二进制视为新的钥匙串访问者并要求再次允许。更新后先运行一次 `campusnet test`，确认钥匙串可读再依赖下次登录启动。
- 当前提供源码构建和本机登录启动项，不包含已签名、公证的 `.app` 或 `.pkg` 安装包。

## 日志与排错

日志默认位于：

```text
~/Library/Application Support/CampusNet-AutoConnect/runtime/campusnet.log
```

日志只记录运行阶段、固定错误说明和 Wi‑Fi SSID 或有线接口名，不记录认证 URL、请求正文、密码、密钥或 VPN 配置内容。没有发现目标网络或没有 IPv4 时不会创建本次日志。

常见情况：

- **找不到校园 Wi‑Fi**：确认 Wi‑Fi 已打开、SSID 拼写完全一致，并在“系统设置 → 隐私与安全性 → 定位服务”中允许终端访问无线网络信息。
- **系统未能加入校园 Wi‑Fi**：先手动连接一次受密码保护的校园 Wi‑Fi；程序只负责在之后自动加入已保存的网络。
- **没有检测到有线网络**：确认接口名正确、转接器已枚举、网线已经插好，并且系统自动取得 IPv4 地址。程序不会在 DHCP 尚未完成时提交登录。
- **登录请求被拒绝或状态未确认**：检查学校登录页地址、`ac_id`、账号后缀、Dr.COM API 主机和密码提交方式。不同学校可能使用本程序未实现的参数。
- **VPN 没有启动**：先看日志确认前面是否已经出现 `Campus authentication confirmed.`。出现该行却仍失败时，再检查 VPN 的可执行文件、参数、端口和权限。

## 检查

不需要真实校园网或 VPN 的检查：

```bash
swift run CampusNetChecks
```

有完整 Xcode 时还可以运行标准 XCTest：

```bash
swift test
```

检查覆盖深澜加密向量、深澜/Dr.COM/社区锐捷网页适配的在线确认顺序、锐捷适配明确同意明文 HTTP 和私有门户限制、测试密码不进入日志、目标 Wi‑Fi 不存在或有线接口无 IPv4 时不动作、认证失败不启动 VPN、认证中断开不启动 VPN、系统代理失败回滚、登录启动项内容和真实本机 HTTP 往返。它们不能代替在具体学校、macOS 版本、无线网卡和 VPN 客户端上的实机验证。
