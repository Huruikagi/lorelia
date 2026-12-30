import Foundation
import CryptoKit
import Security

struct Failure: LocalizedError {
    let errorDescription: String?
    init(_ text: String) { errorDescription = text }
}

extension Data {
    var url64: String {
        base64EncodedString().replacingOccurrences(of: "+", with: "-")
            .replacingOccurrences(of: "/", with: "_").replacingOccurrences(of: "=", with: "")
    }

    init(url64: String) throws {
        let value = url64.replacingOccurrences(of: "-", with: "+").replacingOccurrences(of: "_", with: "/")
        guard let decoded = Data(base64Encoded: value + String(repeating: "=", count: (4 - value.count % 4) % 4))
        else { throw Failure("認証データの形式が不正です。") }
        self = decoded
    }

    static func secret() throws -> String {
        var bytes = [UInt8](repeating: 0, count: 32)
        guard SecRandomCopyBytes(kSecRandomDefault, bytes.count, &bytes) == errSecSuccess
        else { throw Failure("認証を開始できません。") }
        return Data(bytes).url64
    }
}

struct Registration: Codable {
    let client: String
    let subject: String
    let label: String
}

struct Attempt {
    static let resource = "https://api.openai.com/v1"
    static let permission = "chatgpt.tokens.use.direct"
    static let dynamic = "dynamic_agent_client"
    let state: String
    let nonce: String
    let verifier: String
    let hostID: String
    let previous: Registration?
    let deadline: Date

    init(hostID: String, previous: Registration?, now: Date = Date()) throws {
        self.hostID = hostID
        self.previous = previous
        state = try Data.secret()
        nonce = try Data.secret()
        verifier = try Data.secret()
        deadline = now.addingTimeInterval(1800)
    }

    func authorize(_ redirect: String) -> URL {
        var fields = [
            "client_id": previous?.client ?? Self.dynamic, "ext_agent_host_id": hostID,
            "response_type": "code", "redirect_uri": redirect, "resource": Self.resource,
            "scope": "openid profile email offline_access resource.invoke " + Self.permission,
            "state": state, "nonce": nonce, "code_challenge_method": "S256",
            "code_challenge": Data(SHA256.hash(data: Data(verifier.utf8))).url64
        ]
        if previous == nil { fields["agent_name_hint"] = "Lorelia" }
        var url = URLComponents(string: "https://auth.openai.com/api/accounts/authorize")!
        url.queryItems = fields.map { URLQueryItem(name: $0.key, value: $0.value) }
        return url.url!
    }

    func callback(_ items: [URLQueryItem], now: Date = Date()) throws -> (client: String, code: String) {
        func one(_ name: String) -> String? { items.first { $0.name == name }?.value }
        guard Set(items.map(\.name)).count == items.count, one("state") == state
        else { throw Failure("接続開始時と認可の情報が一致しません。") }
        guard now < deadline else { throw Failure("30分が経過しました。再度接続してください。") }
        guard one("error") == nil else { throw Failure("接続が許可されませんでした。") }
        guard let client = one("client_id") ?? previous?.client, !client.isEmpty, client != Self.dynamic,
              previous == nil || previous?.client == client, let code = one("code"), !code.isEmpty
        else { throw Failure("登録IDまたは認可コードを確認できません。") }
        return (client, code)
    }
}

struct Identity {
    struct Header: Decodable { let alg: String; let kid: String }
    struct JWK: Decodable {
        let kid: String
        let kty: String
        let alg: String?
        let use: String?
        let n: String?
        let e: String?
    }
    struct Keys: Decodable { let keys: [JWK] }

    // SecKey accepts an RSA public key as a PKCS#1 DER sequence of two positive integers.
    private static func der(_ tag: UInt8, _ body: Data) throws -> Data {
        let n = body.count
        guard n <= 65535 else { throw Failure("公開鍵の形式が不正です。") }
        var result = Data([tag])
        if n < 128 { result.append(UInt8(n)) }
        else if n < 256 { result.append(contentsOf: [0x81, UInt8(n)]) }
        else { result.append(contentsOf: [0x82, UInt8(n >> 8), UInt8(n & 255)]) }
        result.append(body)
        return result
    }

    private static func integer(_ encoded: String) throws -> Data {
        var bytes = try Data(url64: encoded)
        if let first = bytes.first, first >= 128 { bytes.insert(0, at: 0) }
        return try der(2, bytes)
    }

    static func verify(_ token: String, keys: Keys, client: String, attempt: Attempt) throws -> Registration {
        let parts = token.components(separatedBy: ".")
        let invalid = Failure("IDトークンを検証できません。")
        guard parts.count == 3 else { throw invalid }
        let header = try JSONDecoder().decode(Header.self, from: Data(url64: parts[0]))
        guard header.alg == "RS256",
              let key = keys.keys.first(where: { $0.kid == header.kid && $0.kty == "RSA" }),
              key.alg == nil || key.alg == "RS256", key.use == nil || key.use == "sig",
              let n = key.n, let e = key.e else { throw invalid }
        let pkcs = try der(0x30, integer(n) + integer(e))
        let attrs = [kSecAttrKeyType: kSecAttrKeyTypeRSA, kSecAttrKeyClass: kSecAttrKeyClassPublic] as CFDictionary
        guard let rsa = SecKeyCreateWithData(pkcs as CFData, attrs, nil),
              SecKeyVerifySignature(rsa, .rsaSignatureMessagePKCS1v15SHA256,
                                    Data((parts[0] + "." + parts[1]).utf8) as CFData,
                                    try Data(url64: parts[2]) as CFData, nil) else { throw invalid }
        return try claims(Data(url64: parts[1]), client: client, attempt: attempt)
    }

    static func claims(_ payload: Data, client: String, attempt: Attempt) throws -> Registration {
        guard let fields = try JSONSerialization.jsonObject(with: payload) as? [String: Any],
              fields["iss"] as? String == "https://auth.openai.com",
              fields["nonce"] as? String == attempt.nonce,
              let sub = fields["sub"] as? String, !sub.isEmpty,
              let exp = fields["exp"] as? Double, exp > Date().timeIntervalSince1970,
              (fields["nbf"] as? Double ?? 0) <= Date().timeIntervalSince1970,
              attempt.previous == nil || attempt.previous?.subject == sub
        else { throw Failure("発行元・本人・期限を照合できません。") }
        let audience = fields["aud"] as? [String] ?? [fields["aud"] as? String ?? ""]
        guard audience.contains(client),
              (audience.count == 1 && fields["azp"] == nil) || fields["azp"] as? String == client
        else { throw Failure("認可の宛先を照合できません。") }
        return Registration(client: client, subject: sub, label: fields["email"] as? String ?? "登録済み")
    }
}
