import XCTest
@testable import Lorelia

final class LoreliaTests: XCTestCase {
    @MainActor func testModelChoiceSurvivesRelaunchPerAccount() throws {
        let suite = "model-test-" + UUID().uuidString
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        let first = Model(slug: "first", display_name: "First", visibility: "list")
        let second = Model(slug: "second", display_name: "Second", visibility: "list")
        let renamed = Model(slug: "second", display_name: "New name", visibility: "list")
        let third = Model(slug: "third", display_name: "Third", visibility: "list")

        @MainActor func launch(_ subject: String, _ items: [Model]) throws -> Book {
            let book = Book(defaults: try XCTUnwrap(UserDefaults(suiteName: suite)))
            book.local = LocalStory(subject: subject)
            book.applyCatalog(items)
            return book
        }

        let original = try launch("a", [first, second])
        XCTAssertEqual(original.model, "first")
        original.draft = "門を開ける"
        original.selectModel("second")
        XCTAssertEqual(original.model, "second")
        XCTAssertEqual(original.draft, "門を開ける")
        original.applyCatalog([])
        XCTAssertTrue(original.model.isEmpty)

        let other = try launch("b", [first, second])
        XCTAssertEqual(other.model, "first")
        other.selectModel("first")
        let restored = try launch("a", [third, first, renamed])
        XCTAssertEqual(restored.model, "second")
        restored.applyCatalog([third, first])
        XCTAssertEqual(restored.model, "third")
        restored.selectModel("unavailable")
        XCTAssertEqual(restored.model, "third")
        restored.applyCatalog([third, renamed])
        XCTAssertEqual(restored.model, "second")
        restored.selectModel("third")
        XCTAssertEqual(try launch("a", [first, second, third]).model, "third")
    }

    func testRegistration() throws {
        let a = try Attempt(hostID:"urn:uuid:" + UUID().uuidString, previous:nil)
        let url = a.authorize("http://127.0.0.1:3456/auth/callback")
        let query = URLComponents(url:url, resolvingAgainstBaseURL:false)!.queryItems!
        XCTAssertTrue(query.contains(URLQueryItem(name:"client_id",value:Attempt.dynamic)))
        XCTAssertFalse(url.absoluteString.contains(a.verifier))
        let fields = [URLQueryItem(name:"state",value:a.state), URLQueryItem(name:"client_id",value:"client"),URLQueryItem(name:"code",value:"code")]
        XCTAssertEqual(try a.callback(fields).client,"client")
        XCTAssertThrowsError(try a.callback(fields, now:a.deadline))
        XCTAssertThrowsError(try a.callback(fields + [fields[0]]))
        XCTAssertThrowsError(try a.callback(Array(fields.dropFirst())))
        XCTAssertThrowsError(try a.callback(fields + [URLQueryItem(name:"error",value:"access_denied")]))
    }

    func testIdentityAndScopes() throws {
        let reg = Registration(client:"abc", subject:"local", label:"profile")
        let attempt = try Attempt(hostID:"test", previous:reg)
        let claims: [String:Any] = ["iss":"https://auth.openai.com", "aud":"abc", "nonce":attempt.nonce, "sub":"local", "exp":Date().timeIntervalSince1970+60]
        func verify(_ values: [String:Any]) throws -> Registration {
            try Identity.claims(JSONSerialization.data(withJSONObject:values), client:"abc", attempt:attempt)
        }
        XCTAssertEqual(try verify(claims).subject,"local")
        for name in ["sub","aud","iss","nonce","exp"] {
            var invalid = claims
            invalid[name] = "wrong"
            XCTAssertThrowsError(try verify(invalid))
        }
        let login = Tokens(access_token:"test", refresh_token:nil, expires_in:3600, scope:"openid", id_token:nil)
        XCTAssertThrowsError(try login.session(reg))
        XCTAssertEqual(String(data:Service.form(["code":"x&+ ?"]),encoding:.utf8),"code=x%26%2B%20%3F")
    }

    @MainActor func testLocalCallback() async throws {
        let receiver = Browser()
        let attempt = try Attempt(hostID:"test",previous:nil)
        let timeout = Task { @MainActor in
            do { try await Task.sleep(for:.seconds(12)) } catch { return }
            receiver.cancel()
        }
        defer { timeout.cancel() }
        let fields = try await receiver.wait(attempt) { url in
            XCTAssertTrue(url.hasPrefix("http://127.0.0.1:"))
            Task {
                do {
                    let endpoint = url + "?client_id=sim&code=local&state="
                    let session = URLSession(configuration:.ephemeral)
                    let (_, response) = try await session.data(from:URL(string:endpoint + "wrong")!)
                    XCTAssertEqual((response as? HTTPURLResponse)?.statusCode,400)
                    _ = try await session.data(from:URL(string:endpoint + attempt.state)!)
                } catch { XCTFail("Loopback failed: \(error)"); receiver.cancel() }
            }
        }
        XCTAssertEqual(try attempt.callback(fields).client, "sim")
    }

    func testStream() throws {
        var stream = StoryStream()
        try stream.consume(#"{"type":"response.output_text.delta","delta":"北門"}"#, seconds:1)
        XCTAssertFalse(stream.completed)
        try stream.consume(#"{"type":"response.completed","response":{"status":"completed","usage":{"input_tokens":2,"output_tokens":1}}}"#, seconds:2)
        XCTAssertTrue(stream.completed)
        XCTAssertEqual(stream.first,1)
        XCTAssertEqual(stream.text,"北門")
        var empty = StoryStream()
        XCTAssertThrowsError(try empty.consume(#"{"type":"response.incomplete"}"#,seconds:3))
        XCTAssertThrowsError(try empty.consume(#"{"type":"response.completed","response":{"status":"completed"}}"#,seconds:4))
    }

    func testKeychain() throws {
        let saved = try Vault.load()
        XCTAssertEqual(try Vault.load().host, saved.host)
    }
}
