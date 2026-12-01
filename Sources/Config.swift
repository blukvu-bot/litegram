import Foundation

enum Config {
    /// Ключи берутся из Secrets (CI), а если их там нет, то из того, что ввёл пользователь.
    static var apiId: Int {
        Secrets.apiId != 0 ? Secrets.apiId : UserDefaults.standard.integer(forKey: "lg_api_id")
    }

    static var apiHash: String {
        Secrets.apiHash.isEmpty ? (UserDefaults.standard.string(forKey: "lg_api_hash") ?? "") : Secrets.apiHash
    }

    static var keysAreBuiltIn: Bool {
        Secrets.apiId != 0 && !Secrets.apiHash.isEmpty
    }

    /// Сохранять и показывать удалённые сообщения (по умолчанию включено).
    static var keepDeleted: Bool {
        get { UserDefaults.standard.object(forKey: "lg_keep_deleted") as? Bool ?? true }
        set { UserDefaults.standard.set(newValue, forKey: "lg_keep_deleted") }
    }

    static func save(apiId: Int, apiHash: String) {
        UserDefaults.standard.set(apiId, forKey: "lg_api_id")
        UserDefaults.standard.set(apiHash, forKey: "lg_api_hash")
    }
}
