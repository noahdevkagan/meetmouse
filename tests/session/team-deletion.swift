import Foundation

/// In-memory Worker substitute. No team request leaves the test process.
private final class RemovalProtocol: URLProtocol, @unchecked Sendable {
    static let events = AsyncStream.makeStream(of: String.self)
    override class func canInit(with request: URLRequest) -> Bool { true }
    override class func canonicalRequest(for request: URLRequest) -> URLRequest { request }
    override func startLoading() {
        // "gone" stands for a team the server already swept: 404 on every call.
        let status = request.url!.lastPathComponent == "gone" ? 404
            : request.httpMethod == "PUT" ? 201 : 204
        Self.events.continuation.yield("\(request.httpMethod ?? "") \(request.url!.lastPathComponent)")
        let response = HTTPURLResponse(url: request.url!, statusCode: status,
                                       httpVersion: nil, headerFields: nil)!
        client?.urlProtocol(self, didReceive: response, cacheStoragePolicy: .notAllowed)
        client?.urlProtocolDidFinishLoading(self)
    }
    override func stopLoading() {}
}

@MainActor
func teamDeletionChecks(scratch: URL) async {
    let config = URLSessionConfiguration.ephemeral
    config.protocolClasses = [RemovalProtocol.self]
    let service = TeamService(session: URLSession(configuration: config))
    let store = TeamStore(storageURL: scratch.appendingPathComponent("test-team.json"))
    let vm = LiveSessionViewModel()
    vm.startLive(context: PreCallContext())
    for _ in 0..<100 where vm.sessionStartDate == nil { await Task.yield() }
    AudioCaptureManager.last?.onUtterance?(Utterance(t: 1, speaker: "You", text: "Update on Tuesday."))
    vm.stopLive()
    guard let path = vm.savedPath else { check(false, "saved team test meeting"); return }
    let url = URL(fileURLWithPath: path)
    var member = TeamMembership(teamID: "TEAMabcdefghijklmnopqr",
                                secret: WebShareCrypto.base64URL(Data(repeating: 7, count: 32)),
                                teamName: "Example", memberName: "Tester", memberID: "member",
                                apiBaseURL: "https://example.invalid/api/teams",
                                pageBaseURL: "https://example.invalid/t")
    member.shared[url.lastPathComponent] = "after-call"
    member.shared["library.md"] = "library"
    member.pendingRemovals = ["previous.md": "previous", "gone.md": "gone"]
    do {
        try store.save(member)
        let team = TeamSpace(store: store, service: service)
        var requests: [String] = []
        let collector = Task { @MainActor in
            for await event in RemovalProtocol.events.stream { requests.append(event) }
        }
        defer { collector.cancel() }
        vm.deleteSession()
        check(store.load()?.pendingRemovals?[url.lastPathComponent] == "after-call",
              "after-call delete queues team removal before returning")
        let library = scratch.appendingPathComponent("library.md")
        try "Example".write(to: library, atomically: true, encoding: .utf8)
        try TranscriptStore.deleteMeeting(at: library)
        for _ in 0..<100 where requests.count < 4 || team.membership?.pendingRemovals?.isEmpty != true {
            try? await Task.sleep(for: .milliseconds(10))
        }
        check(requests.sorted() == ["DELETE after-call", "DELETE gone", "DELETE library", "DELETE previous"]
              && store.load()?.pendingRemovals?.isEmpty == true && team.membership?.shared.isEmpty == true,
              "both delete paths and pending removals reach the team service exactly once; a gone team counts as removed",
              "\(requests)")
    } catch {
        check(false, "team deletion test", error.localizedDescription)
    }
}
