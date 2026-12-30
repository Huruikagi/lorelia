import AuthenticationServices
import Network
import UIKit

/// The authorization server returns to a loopback HTTP listener, not to a URL scheme.
/// Run on the main queue so the listener, browser dismissal and timeout finish only once.
@MainActor
final class Browser: NSObject, ASWebAuthenticationPresentationContextProviding {
    private var listener: NWListener?
    private var session: ASWebAuthenticationSession?
    private var connections: [ObjectIdentifier: NWConnection] = [:]
    private var continuation: CheckedContinuation<[URLQueryItem], Error>?
    private var timer: Task<Void, Never>?
    private(set) var redirect = ""
    private var port: UInt16 = 0

    func presentationAnchor(for session: ASWebAuthenticationSession) -> ASPresentationAnchor {
        UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }
            .compactMap(\.keyWindow).first ?? ASPresentationAnchor()
    }

    func wait(_ attempt: Attempt, ready: @escaping (String) -> Void) async throws -> [URLQueryItem] {
        guard listener == nil else { throw Failure("認証中です。") }
        let config = NWParameters.tcp
        config.requiredLocalEndpoint = .hostPort(host: "127.0.0.1", port: .any)
        let socket = try NWListener(using: config)
        listener = socket
        return try await withCheckedThrowingContinuation { next in
            continuation = next
            socket.stateUpdateHandler = { [weak self, weak socket] state in
                DispatchQueue.main.async {
                    guard let self, let socket, self.listener === socket else { return }
                    switch state {
                    case .ready:
                        guard let p = socket.port?.rawValue else {
                            self.finish(.failure(Failure("ポートを確保できません。"))); return
                        }
                        self.port = p
                        self.redirect = "http://127.0.0.1:\(p)/auth/callback"
                        ready(self.redirect)
                    case .failed: self.finish(.failure(Failure("端末内の待ち受けに失敗しました。")))
                    default: break
                    }
                }
            }
            socket.newConnectionHandler = { [weak self, weak socket] connection in
                DispatchQueue.main.async {
                    guard let self, let socket, self.listener === socket, self.connections.count < 8,
                          case .hostPort(let address, _) = connection.endpoint,
                          address == NWEndpoint.Host("127.0.0.1")
                    else { connection.cancel(); return }
                    self.connections[ObjectIdentifier(connection)] = connection
                    connection.start(queue: .main)
                    self.read(connection, buffer: Data(), state: attempt.state)
                    DispatchQueue.main.asyncAfter(deadline: .now() + 10) { [weak self] in self?.close(connection) }
                }
            }
            timer = Task { [weak self] in
                do { try await Task.sleep(for: .seconds(max(0, attempt.deadline.timeIntervalSinceNow))) }
                catch { return }
                self?.finish(.failure(Failure("認証の待ち時間を過ぎました。もう一度お試しください。")))
            }
            socket.start(queue: .main)
        }
    }

    func authenticate(_ attempt: Attempt) async throws -> [URLQueryItem] {
        try await wait(attempt) { [weak self] redirect in
            guard let self else { return }
            // Only a validated HTTP callback completes sign-in. A browser callback never supplies credentials.
            let browser = ASWebAuthenticationSession(url: attempt.authorize(redirect),
                callback: .customScheme("lorelia-dismiss")) { [weak self] _, _ in
                Task { @MainActor in
                    if self?.redirect == redirect { self?.cancel() }
                }
            }
            browser.presentationContextProvider = self
            session = browser
            if !browser.start() { finish(.failure(Failure("認証画面を開けません。"))) }
        }
    }

    static func parse(_ bytes: Data, port: UInt16, state: String) -> [URLQueryItem]? {
        let lines = String(decoding: bytes, as: UTF8.self).components(separatedBy: "\r\n")
        let head = lines[0].split(separator: " ")
        guard head.count == 3, head[0] == "GET", head[2] == "HTTP/1.1",
              lines.dropFirst().prefix(while: { !$0.isEmpty }).contains(where: {
                  $0.lowercased() == "host: 127.0.0.1:\(port)"
              }), let path = URLComponents(string: String(head[1])),
              path.host == nil, path.scheme == nil, path.path == "/auth/callback",
              let fields = path.queryItems, fields.filter({ $0.name == "state" }).count == 1,
              fields.first(where: { $0.name == "state" })?.value == state,
              fields.contains(where: { $0.name == "code" || $0.name == "error" })
        else { return nil }
        return fields
    }

    private func read(_ connection: NWConnection, buffer: Data, state: String) {
        connection.receive(minimumIncompleteLength: 1, maximumLength: 8192) { [weak self] data, _, done, error in
            DispatchQueue.main.async {
                guard let self, self.connections[ObjectIdentifier(connection)] != nil else { return }
                let bytes = buffer + (data ?? Data())
                guard bytes.count <= 32768, error == nil else { self.close(connection); return }
                guard bytes.range(of: Data("\r\n\r\n".utf8)) != nil else {
                    if done { self.close(connection) }
                    else { self.read(connection, buffer: bytes, state: state) }
                    return
                }
                let fields = Self.parse(bytes, port: self.port, state: state)
                let status = fields == nil ? "400 Bad Request" : "200 OK"
                let body = fields == nil ? "Invalid callback." : "Return to Lorelia."
                let reply = "HTTP/1.1 \(status)\r\nContent-Type: text/plain\r\nCache-Control: no-store\r\nReferrer-Policy: no-referrer\r\nConnection: close\r\nContent-Length: \(body.utf8.count)\r\n\r\n\(body)"
                connection.send(content: Data(reply.utf8), completion: .contentProcessed { [weak self] _ in
                    DispatchQueue.main.async {
                        guard let self, self.connections[ObjectIdentifier(connection)] != nil else { return }
                        self.close(connection)
                        if let fields { self.finish(.success(fields)) }
                    }
                })
            }
        }
    }

    private func close(_ connection: NWConnection) {
        connections.removeValue(forKey: ObjectIdentifier(connection))
        connection.cancel()
    }

    func cancel() { finish(.failure(CancellationError())) }

    private func finish(_ result: Result<[URLQueryItem], Error>) {
        timer?.cancel()
        timer = nil
        listener?.cancel()
        listener = nil
        for connection in connections.values { connection.cancel() }
        connections.removeAll()
        session?.cancel()
        session = nil
        continuation?.resume(with: result)
        continuation = nil
    }
}
