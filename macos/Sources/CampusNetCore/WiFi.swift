import CoreWLAN
import Foundation

public protocol WiFiControlling {
    func defaultInterfaceName() throws -> String
    func currentSSID(interfaceName: String?) throws -> String?
    func isVisible(ssid: String, interfaceName: String?) throws -> Bool
    func connect(to ssid: String, interfaceName: String?) throws
}

public final class SystemWiFi: WiFiControlling {
    private let commands: CommandExecuting

    public init(commands: CommandExecuting = SystemCommandRunner()) {
        self.commands = commands
    }

    public func defaultInterfaceName() throws -> String {
        let client = CWWiFiClient.shared()
        if let name = client.interface()?.interfaceName, !name.isEmpty {
            return name
        }
        if let name = client.interfaceNames()?.first {
            return name
        }
        throw CampusNetError.wifiUnavailable("没有找到可用的 Wi-Fi 接口。")
    }

    public func currentSSID(interfaceName: String?) throws -> String? {
        let interface = try resolvedInterface(interfaceName)
        if let current = interface.ssid(), !current.isEmpty {
            return current
        }

        let name: String
        if let interfaceName = interface.interfaceName, !interfaceName.isEmpty {
            name = interfaceName
        } else {
            name = try defaultInterfaceName()
        }
        let output = try commands.run(
            executable: "/usr/sbin/networksetup",
            arguments: ["-getairportnetwork", name],
            timeout: 8,
            currentDirectory: nil
        )
        guard output.status == 0 else {
            throw CampusNetError.wifiUnavailable("无法读取当前 Wi-Fi 网络。")
        }
        let text = output.stdout.trimmingCharacters(in: .whitespacesAndNewlines)
        let lower = text.lowercased()
        if lower.contains("not associated") || text.contains("未关联") || text.contains("没有关联") {
            return nil
        }
        for separator in [": ", "："] {
            if let range = text.range(of: separator) {
                let value = String(text[range.upperBound...]).trimmingCharacters(in: .whitespacesAndNewlines)
                return value.isEmpty ? nil : value
            }
        }
        throw CampusNetError.wifiUnavailable("无法识别当前 Wi-Fi 状态。")
    }

    public func isVisible(ssid: String, interfaceName: String?) throws -> Bool {
        let interface = try resolvedInterface(interfaceName)
        guard interface.powerOn() else {
            throw CampusNetError.wifiUnavailable("Wi-Fi 当前处于关闭状态。")
        }
        guard let data = ssid.data(using: .utf8), !data.isEmpty else {
            throw CampusNetError.invalidConfig("校园 Wi-Fi 名称无效。")
        }
        do {
            // A non-empty exact-SSID scan works without disclosing other nearby SSIDs.
            return try !interface.scanForNetworks(withSSID: data).isEmpty
        } catch {
            throw CampusNetError.wifiUnavailable("无法扫描指定校园 Wi-Fi；请在系统设置中允许终端或本工具访问无线网络。")
        }
    }

    public func connect(to ssid: String, interfaceName: String?) throws {
        let interface = try resolvedInterface(interfaceName)
        let name: String
        if let interfaceName = interface.interfaceName, !interfaceName.isEmpty {
            name = interfaceName
        } else {
            name = try defaultInterfaceName()
        }
        let output = try commands.run(
            executable: "/usr/sbin/networksetup",
            arguments: ["-setairportnetwork", name, ssid],
            timeout: 20,
            currentDirectory: nil
        )
        guard output.status == 0 else {
            throw CampusNetError.wifiUnavailable(
                "系统未能加入“\(ssid)”。请先在“系统设置 → Wi-Fi”中手动连接并保存该网络，再重试。"
            )
        }
    }

    private func resolvedInterface(_ configuredName: String?) throws -> CWInterface {
        let client = CWWiFiClient.shared()
        if let configuredName, !configuredName.isEmpty {
            guard let interface = client.interface(withName: configuredName) else {
                throw CampusNetError.wifiUnavailable("找不到配置的 Wi-Fi 接口 \(configuredName)。")
            }
            return interface
        }
        if let interface = client.interface() {
            return interface
        }
        if let firstName = client.interfaceNames()?.first,
           let interface = client.interface(withName: firstName) {
            return interface
        }
        throw CampusNetError.wifiUnavailable("没有找到可用的 Wi-Fi 接口。")
    }
}
