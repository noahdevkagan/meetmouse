import Foundation

/// The Mouse+Rhino Sync API on meetmouse.com (web-share/src/accounts.js,
/// billing.js, sync.js). Only sealed bytes and the sealed key envelope are
/// sent; the account key never leaves this Mac in the clear.
struct SyncService: Sendable {
    let baseURL: URL
    let session: URLSession

    init(baseURL: URL? = nil, session: URLSession = .shared) {
        // Overridable for a local `wrangler dev` Worker.
        self.baseURL = baseURL
            ?? ProcessInfo.processInfo.environment["MC_SYNC_API_BASE_URL"].flatMap(URL.init(string:))
            ?? URL(string: "https://meetmouse.com")!
        self.session = session
    }

    enum Failure: Error, Equatable {
        case signedOut
        case needsSubscription
        case notFound
        case conflict
        case server(status: Int, message: String?)
    }

    struct Me: Decodable, Sendable {
        let email: String
        let entitled: Bool
        let plan: String?
        let status: String?
        /// False once the account has had a subscription: Checkout then
        /// charges right away, so the app mustn't offer a trial.
        let trialAvailable: Bool?

        enum CodingKeys: String, CodingKey {
            case email, entitled, plan, status
            case trialAvailable = "trial_available"
        }
    }

    struct Change: Decodable, Sendable {
        let id: String
        let version: Int
        let size: Int
        let deleted: Bool
        let seq: Int
    }

    struct ChangesPage: Decodable, Sendable {
        let items: [Change]
        let cursor: Int
        let more: Bool
        let writable: Bool
    }

    struct PutResult: Decodable, Sendable {
        let version: Int
        let seq: Int
    }

    // MARK: Sign-in and billing

    /// Emails a 6-digit code. The email's link also works: it comes back
    /// as meetmouse://auth?grant=…, traded with `exchange` and the verifier
    /// whose SHA-256 is `challenge`.
    func startSignIn(email: String, challenge: String) async throws {
        let body: [String: Any] = ["email": email, "app": "meetmouse",
                                   "returnUrl": "meetmouse://auth", "challenge": challenge]
        _ = try await json("api/auth/start", method: "POST", body: body, token: nil, expecting: [200, 202])
    }

    func exchange(grant: String, verifier: String, deviceName: String) async throws -> String {
        struct Reply: Decodable { let session: String }
        let body: [String: Any] = ["grant": grant, "verifier": verifier,
                                   "device": ["app": "meetmouse", "name": deviceName]]
        let data = try await json("api/auth/exchange", method: "POST", body: body, token: nil, expecting: [200])
        return try JSONDecoder().decode(Reply.self, from: data).session
    }

    /// The 6-digit code from the email → a session token.
    func verify(email: String, code: String, deviceName: String) async throws -> String {
        struct Reply: Decodable { let session: String }
        let body: [String: Any] = ["email": email, "code": code,
                                   "device": ["app": "meetmouse", "name": deviceName]]
        let data = try await json("api/auth/verify", method: "POST", body: body, token: nil, expecting: [200])
        return try JSONDecoder().decode(Reply.self, from: data).session
    }

    func me(token: String) async throws -> Me {
        try JSONDecoder().decode(Me.self, from: await json("api/me", token: token, expecting: [200]))
    }

    /// Stripe Checkout (or the Billing Portal when the account already has
    /// a subscription), opened in the browser.
    func checkoutURL(token: String, plan: String = "monthly") async throws -> URL {
        // A 409 carries the billing page's url when there's already a
        // subscription, or just an error message when there's nothing to open.
        struct Reply: Decodable { let url: String?; let error: String? }
        let data = try await json("api/billing/checkout", method: "POST", body: ["plan": plan],
                                  token: token, expecting: [200, 409])
        let reply = try? JSONDecoder().decode(Reply.self, from: data)
        guard let link = reply?.url, let url = URL(string: link) else {
            throw Failure.server(status: 409, message: reply?.error ?? "No checkout link.")
        }
        return url
    }

    func logout(token: String) async {
        _ = try? await json("api/auth/logout", method: "POST", body: [:], token: token, expecting: [200, 204])
    }

    // MARK: Account key envelope

    func keyEnvelope(token: String) async throws -> SyncKeyEnvelope? {
        struct Reply: Decodable { let envelope: SyncKeyEnvelope }
        do {
            let data = try await json("api/sync/key", token: token, expecting: [200])
            return try JSONDecoder().decode(Reply.self, from: data).envelope
        } catch Failure.notFound {
            return nil
        }
    }

    /// Create-only: `.conflict` when another Mac set Sync up first.
    func putKeyEnvelope(_ envelope: SyncKeyEnvelope, token: String) async throws {
        let body: [String: Any] = ["envelope": ["v": envelope.v, "salt": envelope.salt,
                                                "nonce": envelope.nonce, "ciphertext": envelope.ciphertext]]
        _ = try await json("api/sync/key", method: "PUT", body: body, token: token, expecting: [201])
    }

    /// Start over: deletes the envelope and every synced item.
    func deleteEverything(token: String) async throws {
        _ = try await json("api/sync/key", method: "DELETE", token: token, expecting: [204])
    }

    // MARK: One-time pairing

    /// Parks the sealed items key for one fetch by a browser signed in to
    /// this account (10 minutes). Returns the pairing id.
    func createPairing(wrapped: String, token: String) async throws -> String {
        struct Reply: Decodable { let id: String }
        let data = try await json("api/sync/pairings", method: "POST", body: ["wrapped": wrapped],
                                  token: token, expecting: [201])
        return try JSONDecoder().decode(Reply.self, from: data).id
    }

    // MARK: Items

    func putItem(_ blob: Data, app: String = "meetmouse", itemID: String, token: String) async throws -> PutResult {
        var request = request("api/sync/items/\(app)/\(itemID)", method: "PUT", token: token)
        request.setValue("application/octet-stream", forHTTPHeaderField: "Content-Type")
        request.httpBody = blob
        request.timeoutInterval = 60
        return try JSONDecoder().decode(PutResult.self, from: await send(request, expecting: [200, 201]))
    }

    func getItem(app: String = "meetmouse", itemID: String, token: String) async throws -> Data? {
        var request = request("api/sync/items/\(app)/\(itemID)", method: "GET", token: token)
        request.timeoutInterval = 60
        do {
            return try await send(request, expecting: [200])
        } catch Failure.notFound {
            return nil
        }
    }

    func deleteItem(app: String = "meetmouse", itemID: String, token: String) async throws {
        _ = try await send(request("api/sync/items/\(app)/\(itemID)", method: "DELETE", token: token),
                           expecting: [204])
    }

    func changes(app: String = "meetmouse", since: Int, token: String) async throws -> ChangesPage {
        let data = try await json("api/sync/changes?app=\(app)&since=\(since)", token: token, expecting: [200])
        return try JSONDecoder().decode(ChangesPage.self, from: data)
    }

    // MARK: Team spaces (Teams are part of Sync)

    /// Where `TeamService.create` posts a team made from this account.
    func teamCreate(token: String) -> TeamService.SyncCreate {
        TeamService.SyncCreate(url: URL(string: "api/sync/teams", relativeTo: baseURL)!.absoluteURL,
                               sessionToken: token)
    }

    /// One free year of Sync for a member of a team from before Sync: when
    /// it ends, or the server's reason it won't (not an eligible team, seats
    /// used up, the year already used). Signed out throws `signedOut`.
    func claimTeamYear(teamID: String, teamAccessToken: String, token: String) async throws -> TeamClaimReply.Outcome {
        var request = request("api/sync/teams/\(teamID)/claim", method: "POST", token: token)
        request.setValue(teamAccessToken, forHTTPHeaderField: "X-Team-Access")
        let (data, response) = try await session.data(for: request)
        let status = (response as? HTTPURLResponse)?.statusCode ?? 0
        if status == 401 { throw Failure.signedOut }
        return TeamClaimReply.parse(status: status, body: data)
    }

    // MARK: Plumbing

    private func request(_ path: String, method: String, token: String?) -> URLRequest {
        var request = URLRequest(url: URL(string: path, relativeTo: baseURL)!)
        request.httpMethod = method
        request.timeoutInterval = 15
        if let token { request.setValue("Bearer \(token)", forHTTPHeaderField: "Authorization") }
        return request
    }

    private func json(_ path: String, method: String = "GET", body: [String: Any]? = nil,
                      token: String?, expecting: Set<Int>) async throws -> Data {
        var request = request(path, method: method, token: token)
        if let body {
            request.setValue("application/json", forHTTPHeaderField: "Content-Type")
            request.httpBody = try JSONSerialization.data(withJSONObject: body)
        }
        return try await send(request, expecting: expecting)
    }

    private func send(_ request: URLRequest, expecting: Set<Int>) async throws -> Data {
        let (data, response) = try await session.data(for: request)
        let status = (response as? HTTPURLResponse)?.statusCode ?? 0
        if expecting.contains(status) { return data }
        switch status {
        case 401: throw Failure.signedOut
        case 402: throw Failure.needsSubscription
        case 404: throw Failure.notFound
        case 409: throw Failure.conflict
        default:
            struct ErrorBody: Decodable { let error: String }
            throw Failure.server(status: status,
                                 message: (try? JSONDecoder().decode(ErrorBody.self, from: data))?.error)
        }
    }
}
