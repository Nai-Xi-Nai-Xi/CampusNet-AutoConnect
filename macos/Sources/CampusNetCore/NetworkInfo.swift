import Darwin
import Foundation

public struct SystemNetworkInfo: LocalAddressProviding {
    public init() {}

    public func ipv4(interfaceName: String?) -> String? {
        var first: UnsafeMutablePointer<ifaddrs>?
        guard getifaddrs(&first) == 0, let first = first else { return nil }
        defer { freeifaddrs(first) }
        var pointer: UnsafeMutablePointer<ifaddrs>? = first
        while let current = pointer {
            defer { pointer = current.pointee.ifa_next }
            guard let address = current.pointee.ifa_addr,
                  address.pointee.sa_family == UInt8(AF_INET) else { continue }
            let name = String(cString: current.pointee.ifa_name)
            if name == "lo0" || name.hasPrefix("utun") || name.hasPrefix("awdl") { continue }
            if let interfaceName, !interfaceName.isEmpty, name != interfaceName { continue }
            let flags = Int32(current.pointee.ifa_flags)
            guard (flags & IFF_UP) != 0 else { continue }
            var host = [CChar](repeating: 0, count: Int(NI_MAXHOST))
            let result = getnameinfo(
                address,
                socklen_t(address.pointee.sa_len),
                &host,
                socklen_t(host.count),
                nil,
                0,
                NI_NUMERICHOST
            )
            if result == 0 {
                let value = String(cString: host)
                if !value.hasPrefix("169.254.") && value != "127.0.0.1" {
                    return value
                }
            }
        }
        return nil
    }
}
