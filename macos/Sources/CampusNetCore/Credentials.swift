import Foundation
import Security

public protocol CredentialWriting: CredentialStoring {
    func savePassword(_ password: String) throws
    func deletePassword() throws
}

public final class KeychainCredentialStore: CredentialWriting {
    public static let defaultService = "io.github.campusnet.autoconnect"
    public static let defaultAccount = "campus-password"

    private let service: String
    private let account: String

    public init(service: String = defaultService, account: String = defaultAccount) {
        self.service = service
        self.account = account
    }

    private var baseQuery: [String: Any] {
        [
            kSecClass as String: kSecClassGenericPassword,
            kSecAttrService as String: service,
            kSecAttrAccount as String: account
        ]
    }

    public func savePassword(_ password: String) throws {
        let data = Data(password.utf8)
        var addQuery = baseQuery
        addQuery[kSecValueData as String] = data
        addQuery[kSecAttrLabel as String] = "CampusNet-AutoConnect campus password"
        let status = SecItemAdd(addQuery as CFDictionary, nil)
        if status == errSecDuplicateItem {
            let updateStatus = SecItemUpdate(
                baseQuery as CFDictionary,
                [kSecValueData as String: data] as CFDictionary
            )
            guard updateStatus == errSecSuccess else {
                throw CampusNetError.credentialStore("无法更新钥匙串中的校园网密码（\(updateStatus)）。")
            }
        } else if status != errSecSuccess {
            throw CampusNetError.credentialStore("无法把校园网密码保存到钥匙串（\(status)）。")
        }
    }

    public func readPassword() throws -> String {
        var query = baseQuery
        query[kSecReturnData as String] = true
        query[kSecMatchLimit as String] = kSecMatchLimitOne
        var result: CFTypeRef?
        let status = SecItemCopyMatching(query as CFDictionary, &result)
        guard status == errSecSuccess else {
            if status == errSecItemNotFound {
                throw CampusNetError.credentialMissing
            }
            throw CampusNetError.credentialStore("无法读取钥匙串中的校园网密码（\(status)）。")
        }
        guard let data = result as? Data, let password = String(data: data, encoding: .utf8) else {
            throw CampusNetError.credentialStore("钥匙串中的校园网密码格式无效。")
        }
        return password
    }

    public func deletePassword() throws {
        let status = SecItemDelete(baseQuery as CFDictionary)
        guard status == errSecSuccess || status == errSecItemNotFound else {
            throw CampusNetError.credentialStore("无法删除钥匙串中的校园网密码（\(status)）。")
        }
    }
}
