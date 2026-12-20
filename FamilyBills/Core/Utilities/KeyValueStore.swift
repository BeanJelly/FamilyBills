import Foundation

/// 本地键值存储（UserDefaults + JSON），对应 Web 端 localStorage 的轻量键
@MainActor
enum KeyValueStore {
    static func save<T: Encodable>(_ value: T, key: String) {
        guard let data = try? APIJSON.encoder.encode(value) else { return }
        UserDefaults.standard.set(data, forKey: key)
    }

    static func load<T: Decodable>(_ type: T.Type, key: String) -> T? {
        guard let data = UserDefaults.standard.data(forKey: key) else { return nil }
        return try? APIJSON.decoder.decode(T.self, from: data)
    }

    static func remove(key: String) {
        UserDefaults.standard.removeObject(forKey: key)
    }

    /// 清除某前缀的全部键（登出时用）；空前缀会匹配所有键，防御性拒绝
    static func removeAll(withPrefix prefix: String) {
        guard !prefix.isEmpty else { return }
        let defaults = UserDefaults.standard
        for name in defaults.dictionaryRepresentation().keys where name.hasPrefix(prefix) {
            defaults.removeObject(forKey: name)
        }
    }
}
