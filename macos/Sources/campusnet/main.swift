import CampusNetCore
import Darwin
import Foundation

struct ParsedArguments {
    var command: String
    var options: [String: String] = [:]
    var flags: Set<String> = []
}

enum CLIError: Error, LocalizedError {
    case usage(String)
    case missingValue(String)
    case cancelled

    var errorDescription: String? {
        switch self {
        case let .usage(message), let .missingValue(message):
            return message
        case .cancelled:
            return "已取消。"
        }
    }
}

@main
struct CampusNetCLI {
    static func main() {
        do {
            let parsed = try parse(Array(CommandLine.arguments.dropFirst()))
            let status = try run(parsed)
            exit(status)
        } catch {
            fputs("错误：\(error.localizedDescription)\n", stderr)
            exit(1)
        }
    }

    static func parse(_ arguments: [String]) throws -> ParsedArguments {
        guard let command = arguments.first else { return ParsedArguments(command: "help") }
        if command == "--help" || command == "-h" {
            return ParsedArguments(command: "help", flags: ["--help"])
        }
        if command == "--version" {
            return ParsedArguments(command: "version")
        }
        var parsed = ParsedArguments(command: command)
        var index = 1
        while index < arguments.count {
            let value = arguments[index]
            if value == "--verbose" || value == "--help" || value == "-h" {
                parsed.flags.insert(value)
                index += 1
            } else if value == "--config" || value == "--executable" {
                guard index + 1 < arguments.count else {
                    throw CLIError.missingValue("\(value) 后缺少参数。")
                }
                parsed.options[value] = arguments[index + 1]
                index += 2
            } else if let equals = value.firstIndex(of: "="), value.hasPrefix("--") {
                parsed.options[String(value[..<equals])] = String(value[value.index(after: equals)...])
                index += 1
            } else if parsed.command == "credentials" || parsed.command == "help" {
                parsed.flags.insert(value)
                index += 1
            } else {
                throw CLIError.usage("无法识别的参数：\(value)")
            }
        }
        return parsed
    }

    static func run(_ arguments: ParsedArguments) throws -> Int32 {
        let paths = AppPaths()
        let configURL = URL(
            fileURLWithPath: NSString(string: arguments.options["--config"] ?? paths.defaultConfig.path).expandingTildeInPath
        ).standardizedFileURL

        if arguments.flags.contains("--help") || arguments.flags.contains("-h") || arguments.command == "help" {
            printHelp()
            return 0
        }
        switch arguments.command {
        case "version":
            print("CampusNet-AutoConnect macOS 0.1.0")
            return 0
        case "run", "test":
            let runner = Runner(
                configURL: configURL,
                verbose: arguments.command == "test" || arguments.flags.contains("--verbose")
            )
            return runner.execute()
        case "validate":
            let config = try ConfigLoader.load(from: configURL)
            print("配置有效：认证 \(config.campus.authAdapter.rawValue)，VPN \(config.vpn.enabled ? config.vpn.adapter.rawValue : "关闭")。")
            return 0
        case "credentials":
            return try handleCredentials(arguments, store: KeychainCredentialStore())
        case "setup":
            return try setup(configURL: configURL, paths: paths)
        case "install":
            let executable = try executableURL(arguments)
            let plist = try LaunchAgentInstaller(paths: paths).install(
                configSource: configURL,
                executableSource: executable
            )
            print("已安装登录启动项：\(plist.path)")
            return 0
        case "uninstall":
            try LaunchAgentInstaller(paths: paths).uninstall()
            print("已移除登录启动项；配置和钥匙串中的密码已保留。")
            return 0
        case "status":
            return status(configURL: configURL, paths: paths)
        default:
            throw CLIError.usage("未知命令：\(arguments.command)。运行 campusnet --help 查看帮助。")
        }
    }

    static func handleCredentials(_ arguments: ParsedArguments, store: CredentialWriting) throws -> Int32 {
        if arguments.flags.contains("delete") {
            try store.deletePassword()
            print("已从钥匙串删除校园网密码。")
            return 0
        }
        if arguments.flags.contains("set") || arguments.flags.isEmpty && arguments.flags.contains("credentials") {
            let first = readSecret(prompt: "校园网密码（输入时不显示）：")
            let second = readSecret(prompt: "再次输入密码：")
            guard !first.isEmpty else { throw CLIError.usage("密码不能为空。") }
            guard first == second else { throw CLIError.usage("两次输入的密码不一致。") }
            try store.savePassword(first)
            print("校园网密码已保存到 macOS 钥匙串。")
            return 0
        }
        throw CLIError.usage("用法：campusnet credentials set 或 campusnet credentials delete")
    }

    static func setup(configURL: URL, paths: AppPaths) throws -> Int32 {
        print("CampusNet-AutoConnect macOS 首次设置")
        let linkChoice = prompt("接入方式：[1] Wi-Fi  [2] 有线网卡", default: "1")
        let linkMode: CampusLinkMode = linkChoice == "2" ? .ethernet : .wifi
        var ssid = ""
        var interfaceName = ""
        if linkMode == .wifi {
            ssid = try requiredInput("校园 Wi-Fi 名称")
            interfaceName = prompt("Wi-Fi 接口（留空自动检测）", default: "")
        } else {
            interfaceName = try requiredInput("有线网卡接口名（例如 en6）")
        }
        let adapterChoice = prompt(
            "认证平台：[1] 深澜 SRun  [2] Dr.COM/ePortal  [3] 锐捷 QuickAuth（韶关学院社区适配）",
            default: "1"
        )
        let adapter: AuthenticationAdapter
        switch adapterChoice {
        case "2": adapter = .drcom
        case "3": adapter = .ruijieQuickAuth
        default: adapter = .srun
        }
        var portalBase = ""
        var portalPath = "cgi-bin"
        var acID = "1"
        var drcom = DrcomConfig()
        var ruijie = RuijieConfig()
        if adapter == .srun {
            portalBase = try requiredInput("校园认证登录页地址（例如 http://10.0.0.1）")
            portalPath = prompt("认证接口路径", default: "cgi-bin")
            acID = prompt("接入点编号 ac_id", default: "1")
        } else if adapter == .drcom {
            portalBase = try requiredInput("校园认证登录页地址")
            drcom.apiBase = prompt("Dr.COM API 地址（必须与登录页同主机）", default: portalBase)
            drcom.acIP = prompt("Dr.COM wlan_ac_ip（不知道可留空）", default: "")
            drcom.accountPrefix = prompt("账号前缀（不知道可留空）", default: "")
            let encoding = prompt("密码提交方式：[1] 原始文本  [2] Base64", default: "1")
            drcom.passwordEncoding = encoding == "2" ? .base64 : .plain
        } else {
            print("注意：当前韶关学院社区观察到的锐捷门户使用明文 HTTP，密码会进入请求网址。")
            print("该适配器来自公开社区协议观察，不是学校官方接口；只应在学校授权网络中使用。")
            guard askYesNo("已理解明文 HTTP 风险并确认继续", default: false) else {
                throw CLIError.cancelled
            }
            portalBase = try requiredInput("校内认证服务器基础地址（当前社区默认 http://172.16.253.121）")
            ruijie.probeURL = prompt("门户探测地址", default: "http://2.2.2.2/")
            ruijie.allowInsecureHTTP = true
        }
        let username = try requiredInput("校园网账号")
        let password = readSecret(prompt: "校园网密码（输入时不显示）：")
        let confirmation = readSecret(prompt: "再次输入密码：")
        guard !password.isEmpty else { throw CLIError.usage("密码不能为空。") }
        guard password == confirmation else { throw CLIError.usage("两次输入的密码不一致。") }

        var vpn = VPNConfig()
        let vpnChoice = prompt("VPN：[0] 不启动  [1] Clash Verge  [2] Tailscale  [3] OpenVPN  [4] macOS 自带  [5] 自定义", default: "1")
        switch vpnChoice {
        case "0":
            vpn.enabled = false
        case "2":
            vpn.adapter = .tailscale
            vpn.tailscale.executable = prompt("Tailscale 可执行文件（留空自动查找）", default: "")
            vpn.tailscale.arguments = splitArguments(prompt("Tailscale 参数", default: "up"))
        case "3":
            vpn.adapter = .openVPN
            vpn.openVPN.executable = prompt("OpenVPN 可执行文件", default: "/opt/homebrew/sbin/openvpn")
            vpn.openVPN.profilePath = try requiredInput("OpenVPN 配置文件的绝对路径")
            vpn.openVPN.arguments = splitArguments(
                prompt("OpenVPN 参数（{profile} 会替换为配置路径）", default: "--config {profile} --daemon campusnet")
            )
        case "4":
            vpn.adapter = .macOSVPN
            vpn.macOSVPN.serviceName = try requiredInput("macOS VPN 服务名称（可在“系统设置 → VPN”中查看）")
        case "5":
            vpn.adapter = .custom
            vpn.custom.executable = try requiredInput("VPN 命令的绝对路径")
            vpn.custom.arguments = splitArguments(prompt("命令参数（空格分隔，{configDir} 可用）", default: ""))
        default:
            vpn.enabled = vpnChoice != "0"
            vpn.adapter = .clashVerge
            vpn.clashVerge.appPath = prompt("Clash Verge 应用路径", default: "/Applications/Clash Verge.app")
            let port = prompt("Clash Verge 本地 HTTP 端口", default: "7897")
            vpn.clashVerge.port = Int(port) ?? 7897
            vpn.setSystemProxy = askYesNo("认证成功后，是否把当前接入网络服务的 HTTP/HTTPS 系统代理设为 Clash Verge？", default: false)
        }

        let config = AppConfig(
            campus: CampusConfig(
                ssid: ssid,
                interfaceName: interfaceName,
                linkMode: linkMode,
                authAdapter: adapter,
                portalBase: portalBase,
                portalPath: portalPath,
                acID: acID,
                username: username,
                drcom: drcom,
                ruijie: ruijie
            ),
            vpn: vpn
        )
        try ConfigLoader.validate(config)
        let store = KeychainCredentialStore()
        try store.savePassword(password)
        try ConfigLoader.save(config, to: configURL)
        print("配置已保存：\(configURL.path)")
        print("密码保存在 macOS 钥匙串，没有写入配置文件。")

        if askYesNo("现在登录后自动运行吗？", default: true) {
            let executable = URL(fileURLWithPath: CommandLine.arguments[0]).standardizedFileURL.resolvingSymlinksInPath()
            let plist = try LaunchAgentInstaller(paths: paths).install(configSource: configURL, executableSource: executable)
            print("已安装登录启动项：\(plist.path)")
        }
        print("可先运行：campusnet test --config \(configURL.path)")
        return 0
    }

    static func status(configURL: URL, paths: AppPaths) -> Int32 {
        let fileManager = FileManager.default
        print("配置文件：\(fileManager.fileExists(atPath: configURL.path) ? configURL.path : "尚未创建")")
        let installer = LaunchAgentInstaller(paths: paths)
        let plistExists = fileManager.fileExists(atPath: paths.launchAgent.path)
        print("登录启动项：\(plistExists ? (installer.isLoaded() ? "已安装并已加载" : "已安装但未加载") : "未安装")")
        if fileManager.fileExists(atPath: configURL.path),
           let config = try? ConfigLoader.load(from: configURL) {
            let logURL = ConfigLoader.resolvePath(config.runtime.logPath, relativeTo: configURL.deletingLastPathComponent())
            print("日志：\(logURL.path)")
        }
        return 0
    }

    static func executableURL(_ arguments: ParsedArguments) throws -> URL {
        if let configured = arguments.options["--executable"] {
            let url = URL(fileURLWithPath: NSString(string: configured).expandingTildeInPath).standardizedFileURL
            guard FileManager.default.isExecutableFile(atPath: url.path) else {
                throw CLIError.usage("指定的 campusnet 可执行文件不存在或不可执行。")
            }
            return url
        }
        let current = URL(fileURLWithPath: CommandLine.arguments[0]).standardizedFileURL.resolvingSymlinksInPath()
        guard FileManager.default.isExecutableFile(atPath: current.path) else {
            throw CLIError.usage("无法定位当前 campusnet 可执行文件；请用 --executable 指定。")
        }
        return current
    }

    static func requiredInput(_ label: String) throws -> String {
        let value = prompt(label, default: "").trimmingCharacters(in: .whitespacesAndNewlines)
        guard !value.isEmpty else { throw CLIError.usage("\(label)不能为空。") }
        return value
    }

    static func prompt(_ label: String, default defaultValue: String) -> String {
        if defaultValue.isEmpty {
            print("\(label)：", terminator: "")
        } else {
            print("\(label) [\(defaultValue)]：", terminator: "")
        }
        fflush(stdout)
        let value = readLine()?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        return value.isEmpty ? defaultValue : value
    }

    static func askYesNo(_ label: String, default defaultValue: Bool) -> Bool {
        let hint = defaultValue ? "Y/n" : "y/N"
        while true {
            let value = prompt("\(label) [\(hint)]", default: "").lowercased()
            if value.isEmpty { return defaultValue }
            if value == "y" || value == "yes" || value == "是" { return true }
            if value == "n" || value == "no" || value == "否" { return false }
            print("请输入 y 或 n。")
        }
    }

    static func readSecret(prompt label: String) -> String {
        let descriptor = STDIN_FILENO
        let isTerminal = isatty(descriptor) == 1
        var original = termios()
        if isTerminal, tcgetattr(descriptor, &original) == 0 {
            var hidden = original
            hidden.c_lflag &= ~tcflag_t(ECHO)
            tcsetattr(descriptor, TCSANOW, &hidden)
        }
        defer {
            if isTerminal {
                tcsetattr(descriptor, TCSANOW, &original)
                print("")
            }
        }
        print(label, terminator: "")
        fflush(stdout)
        return readLine() ?? ""
    }

    static func splitArguments(_ raw: String) -> [String] {
        raw.split(whereSeparator: { $0 == " " || $0 == "\t" }).map(String.init)
    }

    static func printHelp() {
        print("""
        CampusNet-AutoConnect macOS

        用法：
          campusnet setup [--config 路径]       首次设置并选择是否安装登录启动项
          campusnet test [--config 路径]        立即测试完整连接流程并显示进度
          campusnet run [--config 路径]         执行一次连接（登录启动项使用）
          campusnet validate [--config 路径]    验证配置
          campusnet credentials set             更新钥匙串中的校园网密码
          campusnet credentials delete          删除钥匙串中的校园网密码
          campusnet install [--config 路径]     安装或更新登录启动项
          campusnet uninstall                   移除登录启动项，保留配置和密码
          campusnet status                      查看配置、启动项和日志位置
          campusnet version                     显示版本
        """)
    }
}
