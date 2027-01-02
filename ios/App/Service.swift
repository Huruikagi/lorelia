import Foundation
import Security

struct Tokens: Decodable {
    let access_token: String
    let refresh_token: String?
    let expires_in: Int
    let scope: String?
    let id_token: String?

    func session(_ registration: Registration, prior: Session? = nil) throws -> Session {
        let allowed = scope?.split(separator: " ").contains(Substring(Attempt.permission)) ?? (prior != nil)
        guard allowed, !access_token.isEmpty else { throw Failure("ChatGPTプランの利用許可がありません。") }
        return Session(account: registration, access: access_token, refresh: refresh_token ?? prior?.refresh,
                       expiry: Date().addingTimeInterval(TimeInterval(expires_in)))
    }
}

struct Session: Codable {
    let account: Registration
    let access: String
    let refresh: String?
    let expiry: Date
}

struct Vault: Codable {
    var host = "urn:uuid:" + UUID().uuidString.lowercased()
    var accounts: [Registration] = []
    var session: Session?
    var welcomed = false
    var actingPreference: String?
    var mismatchPreference: String?
    var chancePreference: String?
    var diceDisplay: DiceDisplay?

    private static var query: [String: Any] {
        [kSecClass as String: kSecClassGenericPassword, kSecAttrService as String: "com.huruikagi.lorelia.phase0b",
         kSecAttrAccount as String: "local", kSecAttrSynchronizable as String: false]
    }

    static func load() throws -> Vault {
        var q = query
        q[kSecReturnData as String] = true
        var item: CFTypeRef?
        let status = SecItemCopyMatching(q as CFDictionary, &item)
        if status == errSecItemNotFound {
            let vault = Vault()
            try vault.save()
            return vault
        }
        guard status == errSecSuccess, let data = item as? Data else { throw Failure("キーチェーンを開けません。") }
        return try JSONDecoder().decode(Vault.self, from: data)
    }

    func save() throws {
        let values: [String: Any] = [kSecValueData as String: try JSONEncoder().encode(self),
                                      kSecAttrAccessible as String: kSecAttrAccessibleWhenUnlockedThisDeviceOnly]
        var status = SecItemUpdate(Self.query as CFDictionary, values as CFDictionary)
        if status == errSecItemNotFound {
            status = SecItemAdd(Self.query.merging(values) { _, new in new } as CFDictionary, nil)
        }
        guard status == errSecSuccess else { throw Failure("キーチェーンに保存できません。") }
    }
}

struct Model: Decodable {
    let slug: String
    let display_name: String?
    let visibility: String?
}

struct Entry: Codable {
    let role: String
    let content: String
}

struct StoryStream {
    var text = ""
    var first: Double?
    var completed = false
    var tokens: String = "未提供"
    #if LORELIA_DEBRIEF
    var usage = TokenCounts()
    #endif

    @discardableResult
    mutating func consume(_ data: String, seconds: Double) throws -> String? {
        guard data != "[DONE]", let obj = try JSONSerialization.jsonObject(with: Data(data.utf8)) as? [String: Any]
        else { throw Failure("応答が途中で終了しました。") }
        switch obj["type"] as? String {
        case "response.output_text.delta":
            if let delta = obj["delta"] as? String, !delta.isEmpty {
                first = first ?? seconds
                text += delta
                return delta
            }
        case "response.completed":
            guard let res = obj["response"] as? [String: Any], res["status"] as? String == "completed",
                  !text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
            else { throw Failure("完了した本文を取得できません。") }
            if let usage = res["usage"] as? [String: Any], let input = usage["input_tokens"] as? Int,
               let output = usage["output_tokens"] as? Int {
                tokens = "入力 \(input) ／ 出力 \(output) tokens"
                #if LORELIA_DEBRIEF
                self.usage = TokenCounts(input: input, output: output)
                #endif
            }
            completed = true
        case "error", "response.failed", "response.incomplete", "response.refusal.done":
            throw Failure("物語の生成が完了しませんでした。")
        default: break
        }
        return nil
    }
}

private final class DirectOnly: NSObject, URLSessionTaskDelegate {
    func urlSession(_ session: URLSession, task: URLSessionTask,
                    willPerformHTTPRedirection response: HTTPURLResponse, newRequest request: URLRequest,
                    completionHandler: @escaping (URLRequest?) -> Void) {
        completionHandler(nil)
    }
}

enum Service {
    private static let network = URLSession(configuration: .ephemeral, delegate: DirectOnly(), delegateQueue: nil)
    private static let auth = "https://auth.openai.com"
    private static func check(_ response: URLResponse) throws {
        let status = (response as? HTTPURLResponse)?.statusCode ?? 0
        switch status {
        case 200..<300: break
        case 401: throw Failure("認証の再接続が必要です（401）。")
        case 403: throw Failure("アカウントの利用権限を確認してください（403）。")
        case 429: throw Failure("利用状況を確認してください（429）。自動再試行しません。")
        default: throw Failure("通信先からエラーが返りました（\(status)）。")
        }
    }

    static func form(_ fields: [String: String]) -> Data {
        let allowed = CharacterSet(charactersIn: "abcdefghijklmnopqrstuvwxyzABCDEFGHIJKLMNOPQRSTUVWXYZ0123456789-._~")
        return Data(fields.map { key, value in
            key + "=" + value.addingPercentEncoding(withAllowedCharacters: allowed)!
        }.joined(separator: "&").utf8)
    }

    private static func post(_ path: String, _ fields: [String: String]) async throws -> Data {
        var req = URLRequest(url: URL(string: auth + "/api/accounts/oauth/" + path)!)
        req.httpMethod = "POST"
        req.setValue("application/x-www-form-urlencoded", forHTTPHeaderField: "Content-Type")
        req.httpBody = form(fields)
        let (data, response) = try await network.data(for: req)
        try check(response)
        return data
    }

    static func login(_ attempt: Attempt, redirect: String, fields: [URLQueryItem]) async throws -> (Registration, Tokens) {
        let (client, code) = try attempt.callback(fields)
        let data = try await post("token", ["grant_type":"authorization_code", "client_id":client,
            "code":code, "code_verifier":attempt.verifier, "redirect_uri":redirect, "resource":Attempt.resource])
        let tokens = try JSONDecoder().decode(Tokens.self, from: data)
        guard let id = tokens.id_token else { throw Failure("本人確認の応答がありません。") }
        let (publicKeys, response) = try await network.data(from: URL(string: auth + "/.well-known/jwks.json")!)
        try check(response)
        let keys = try JSONDecoder().decode(Identity.Keys.self, from: publicKeys)
        return (try Identity.verify(id, keys: keys, client: client, attempt: attempt), tokens)
    }

    static func renew(_ session: Session) async throws -> Session {
        guard let token = session.refresh else { throw Failure("サインインし直してください。") }
        let data = try await post("token", ["grant_type":"refresh_token", "refresh_token":token,
            "client_id":session.account.client, "resource":Attempt.resource])
        return try JSONDecoder().decode(Tokens.self, from: data).session(session.account, prior: session)
    }

    static func revoke(_ session: Session) async throws {
        guard let token = session.refresh else { return }
        _ = try await post("revoke", ["client_id":session.account.client, "token":token, "token_type_hint":"refresh_token"])
    }

    private static func request(_ path: String, _ session: Session) -> URLRequest {
        var req = URLRequest(url: URL(string: Attempt.resource + path)!)
        req.setValue("Bearer " + session.access, forHTTPHeaderField: "Authorization")
        return req
    }

    static func models(_ session: Session) async throws -> [Model] {
        struct Catalog: Decodable { let models: [Model] }
        let (data, response) = try await network.data(for: request("/models", session))
        try check(response)
        let choices = try JSONDecoder().decode(Catalog.self, from: data).models.filter { $0.visibility == "list" }
        guard !choices.isEmpty else { throw Failure("使用可能なモデルがありません。") }
        return choices
    }

    struct Payload: Encodable {
        let model: String
        let input: [Entry]
        let stream = true
        let store = false
        let instructions: String

        init(model: String, request: Generation) {
            self.model = model
            instructions = request.instructions
            input = request.input.map { Entry(role: $0.role, content: $0.content) }
        }
    }

    @MainActor static func generate(_ session: Session, payload: Payload, update: @escaping (String, String) -> Void) async throws -> (StoryStream, Double) {
        var req = request("/responses", session)
        req.httpMethod = "POST"
        req.httpBody = try JSONEncoder().encode(payload)
        req.setValue("application/json", forHTTPHeaderField: "Content-Type")
        req.timeoutInterval = 120
        let start = ProcessInfo.processInfo.systemUptime
        let (bytes, response) = try await network.bytes(for: req)
        try check(response)
        var story = StoryStream()
        for try await line in bytes.lines where line.hasPrefix("data:") {
            try Task.checkCancellation()
            let seconds = ProcessInfo.processInfo.systemUptime - start
            let data = String(line.dropFirst(5)).trimmingCharacters(in: .whitespaces)
            if let delta = try story.consume(data, seconds: seconds) {
                update(story.text, delta)
            }
            if story.completed { return (story, seconds) }
        }
        throw Failure("応答が中断されました。未確定の文章は会話に残りません。")
    }
}
