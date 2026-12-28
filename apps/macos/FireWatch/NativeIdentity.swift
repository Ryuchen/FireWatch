import CryptoKit
import CryptoSwift
import Foundation

extension NativeWorkspace {
    /// Authenticate against the existing scrypt records. Never hold a SQLite writer lock during derivation.
    func authenticate(_ body: JSONValue?, register: Bool) throws -> String {
        func label(_ value: JSONValue?, limit: Int, name: String) throws -> String {
            let text = value?.stringValue?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
            guard (1...limit).contains(text.unicodeScalars.count) else {
                throw APIError.http(status: 422, detail: "请填写\(name)，最多 \(limit) 个字符")
            }
            return text
        }
        let username = try label(body?["username"], limit: 48, name: "用户名")
        guard let password = body?["password"]?.stringValue, (8...128).contains(password.unicodeScalars.count) else {
            throw APIError.http(status: 422, detail: "密码长度须为 8 至 128 个字符")
        }
        let login = username.folding(options: .caseInsensitive, locale: Locale(identifier: "en_US_POSIX"))
        let db = try WorkspaceDatabase(file: database, write: true)
        let current = try db.transaction(write: false) {
            try db.rows("SELECT id,hex(salt) AS salt,hex(password) AS hash FROM users WHERE login=?", [login]).first
        }
        let salt: [UInt8]
        if register {
            salt = SymmetricKey(size: .bits128).withUnsafeBytes { Array($0) }
        } else {
            salt = current?["salt"]?.stringValue.map { [UInt8](hex: $0) } ?? [UInt8](repeating: 0, count: 16)
        }
        guard salt.count == 16 else { throw APIError.invalidResponse }
        let hash = try Self.passwordHash(password, salt: salt)
        try Task.checkCancellation()
        let invalid = APIError.unauthorized
        return try db.transaction(write: true) {
            let id: String
            if register {
                let broker = try label(body?["broker"], limit: 64, name: "首个证券公司名称")
                let name = try label(body?["name"]?.stringValue?.isEmpty == false ? body?["name"] : .text(broker), limit: 32, name: "账户名称")
                guard try db.rows("SELECT 1 FROM users WHERE login=?", [login]).isEmpty else {
                    throw APIError.http(status: 409, detail: "用户名已被使用")
                }
                id = UUID().uuidString.lowercased()
                try db.rows("INSERT INTO users(id,username,login,salt,password) VALUES(?,?,?,?,?)",
                            [id, username, login], blobs: [Data(salt), Data(hash)])
                try db.rows("INSERT INTO brokerage_accounts(id,user,name,broker) VALUES(?,?,?,?)",
                            [UUID().uuidString.lowercased(), id, name, broker])
            } else {
                guard let user = current?["id"]?.stringValue, let saved = current?["hash"]?.stringValue,
                      SymmetricKey(data: [UInt8](hex: saved)) == SymmetricKey(data: hash),
                      try !db.rows("SELECT 1 FROM users WHERE id=? AND password=?", [user], blobs: [Data(hash)]).isEmpty
                else { throw invalid }
                id = user
            }
            return try Self.issueSession(db, id: id)
        }
    }

    private static func issueSession(_ db: WorkspaceDatabase, id: String) throws -> String {
        let token = SymmetricKey(size: .bits256).withUnsafeBytes { Data($0) }.base64EncodedString()
            .replacingOccurrences(of: "+", with: "-").replacingOccurrences(of: "/", with: "_").replacingOccurrences(of: "=", with: "")
        let digest = Data(CryptoKit.SHA256.hash(data: Data(token.utf8)))
        try db.rows("DELETE FROM sessions WHERE expires<=unixepoch()")
        try db.rows("INSERT INTO sessions(user,expires,token) VALUES(?,unixepoch()+604800,?)", [id], blobs: [digest])
        return token
    }

    func changePassword(_ body: JSONValue?, client: String, token: String?) throws -> String {
        guard let token, client.hasPrefix("user:") else { throw APIError.unauthorized }
        guard let previous = body?["previous"]?.stringValue, let password = body?["password"]?.stringValue,
              [previous, password].allSatisfy({ (8...128).contains($0.unicodeScalars.count) }) else {
            throw APIError.http(status: 422, detail: "密码长度须为 8 至 128 个字符")
        }
        let db = try WorkspaceDatabase(file: database, write: true)
        let id = String(client.dropFirst(5))
        let digest = Data(CryptoKit.SHA256.hash(data: Data(token.utf8)))
        let row = try db.transaction(write: false) {
            try db.rows("""
                SELECT hex(u.salt) AS salt, hex(u.password) AS hash FROM users u JOIN sessions s ON s.user=u.id
                WHERE u.id=? AND s.token=? AND s.expires>unixepoch()
                """, [id], blobs: [digest]).first
        }
        guard let saved = row?["hash"]?.stringValue, let old = row?["salt"]?.stringValue, old.count == 32 else {
            throw APIError.unauthorized
        }
        let hash = try Self.passwordHash(previous, salt: [UInt8](hex: old))
        guard SymmetricKey(data: [UInt8](hex: saved)) == SymmetricKey(data: hash) else {
            throw APIError.http(status: 403, detail: "当前密码错误")
        }
        let salt = SymmetricKey(size: .bits128).withUnsafeBytes { Array($0) }
        let next = try Self.passwordHash(password, salt: salt)
        try Task.checkCancellation()
        return try db.transaction(write: true) {
            let changed = try db.rows("""
                UPDATE users SET salt=?2,password=?3 WHERE id=?1 AND password=?4
                AND EXISTS(SELECT 1 FROM sessions WHERE user=?1 AND token=?5 AND expires>unixepoch()) RETURNING id
                """, [id], blobs: [Data(salt), Data(next), Data(hash), digest])
            guard !changed.isEmpty else { throw APIError.http(status: 409, detail: "凭据已更新，请重新登录") }
            try db.rows("DELETE FROM sessions WHERE user=?", [id])
            return try Self.issueSession(db, id: id)
        }
    }

    private static func passwordHash(_ password: String, salt: [UInt8]) throws -> [UInt8] {
        try Scrypt(password: Array(password.utf8), salt: salt, dkLen: 32, N: 32768, r: 8, p: 1).calculate()
    }
}
