import CryptoKit
import Foundation

public enum SRunCrypto {
    public static func hmacMD5Hex(key: String, message: String) -> String {
        let code = HMAC<Insecure.MD5>.authenticationCode(
            for: Data(message.utf8),
            using: SymmetricKey(data: Data(key.utf8))
        )
        return hex(Array(code))
    }

    public static func sha1Hex(_ value: String) -> String {
        let digest = Insecure.SHA1.hash(data: Data(value.utf8))
        return hex(Array(digest))
    }

    public static func srunInfo(json: String, token: String) throws -> String {
        var words = toWords(json, includeLength: true)
        var key = toWords(token, includeLength: false)
        if key.count < 4 {
            key.append(contentsOf: repeatElement(UInt32(0), count: 4 - key.count))
        }

        let lastIndex = words.count - 1
        var z = words[lastIndex]
        var y = words[0]
        let delta: UInt32 = 0x9E37_79B9
        var sum: UInt32 = 0
        var rounds = 6 + 52 / (lastIndex + 1)

        while rounds > 0 {
            sum = sum &+ delta
            let shift = Int((sum >> 2) & 3)
            for index in 0..<lastIndex {
                y = words[index + 1]
                var mixed = (z >> 5) ^ (y << 2)
                mixed = mixed &+ (((y >> 3) ^ (z << 4)) ^ (sum ^ y))
                mixed = mixed &+ (key[(index & 3) ^ shift] ^ z)
                z = words[index] &+ mixed
                words[index] = z
            }
            y = words[0]
            var mixed = (z >> 5) ^ (y << 2)
            mixed = mixed &+ (((y >> 3) ^ (z << 4)) ^ (sum ^ y))
            mixed = mixed &+ (key[(lastIndex & 3) ^ shift] ^ z)
            z = words[lastIndex] &+ mixed
            words[lastIndex] = z
            rounds -= 1
        }

        var bytes = Data()
        for word in words {
            bytes.append(UInt8(truncatingIfNeeded: word))
            bytes.append(UInt8(truncatingIfNeeded: word >> 8))
            bytes.append(UInt8(truncatingIfNeeded: word >> 16))
            bytes.append(UInt8(truncatingIfNeeded: word >> 24))
        }
        return "{SRBX1}" + customBase64(bytes)
    }

    private static func toWords(_ value: String, includeLength: Bool) -> [UInt32] {
        let bytes = Array(value.utf8)
        let count = (bytes.count + 3) / 4
        var words = [UInt32](repeating: 0, count: count + (includeLength ? 1 : 0))
        for (index, byte) in bytes.enumerated() {
            words[index >> 2] |= UInt32(byte) << UInt32((index & 3) * 8)
        }
        if includeLength {
            words[count] = UInt32(bytes.count)
        }
        return words
    }

    private static func customBase64(_ data: Data) -> String {
        let standard = "ABCDEFGHIJKLMNOPQRSTUVWXYZabcdefghijklmnopqrstuvwxyz0123456789+/"
        let custom = Array("LVoJPiCN2R8G90yg+hmFHuacZ1OWMnrsSTXkYpUq/3dlbfKwv6xztjI7DeBE45QA")
        let encoded = data.base64EncodedString()
        let standardBytes = Array(standard.utf8)
        return String(encoded.utf8.map { byte -> Character in
            guard let index = standardBytes.firstIndex(of: byte) else {
                return Character(UnicodeScalar(byte))
            }
            return custom[index]
        })
    }

    private static func hex(_ bytes: [UInt8]) -> String {
        bytes.map { String(format: "%02x", $0) }.joined()
    }
}
