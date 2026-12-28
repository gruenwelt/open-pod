import Foundation
import Security
final class MockRoute:URLProtocol {
    static var home = false
    override class func canInit(with request:URLRequest) -> Bool { true }
    override class func canonicalRequest(for request:URLRequest) -> URLRequest { request }
    override func startLoading() {
        let url = request.url!
        if url.host == "home.invalid" && !Self.home {
            client?.urlProtocol(self,didFailWithError:URLError(.cannotConnectToHost)); return
        }
        client?.urlProtocol(self,didReceive:HTTPURLResponse(url:url,statusCode:200,httpVersion:nil,headerFields:nil)!,cacheStoragePolicy:.notAllowed)
        client?.urlProtocol(self,didLoad:Data(#"{"subsonic-response":{"status":"ok"}}"#.utf8))
        client?.urlProtocolDidFinishLoading(self)
    }
    override func stopLoading() {}
}
@main struct CheckRoutes {
    static func main() async throws {
        let config = URLSessionConfiguration.ephemeral
        config.protocolClasses = [MockRoute.self]
        let routes = Routes(configuration:config)
        let s = try Server("https://home.invalid/base","test-"+UUID().uuidString,"test")
        let remote = "https://remote.invalid/music"
        let initial = s.scope
        try routes.update(s,[s.address,remote])
        defer { SecItemDelete(SecureData.query("routes."+s.scope) as CFDictionary) }
        let away = try await routes.resolve(s)
        precondition(away == remote && s.scope == initial)
        precondition(s.url("ping",at:away).path == "/music/rest/ping.view")
        MockRoute.home = true
        routes.invalidate()
        let home = try await routes.resolve(s)
        precondition(home == s.address)
        let restored = Routes(configuration:config)
        precondition(restored.list(s) == [s.address,remote])
        try routes.update(s,[s.address])
        precondition(routes.current(s) == s.address)
        print("PASS failover, base path, home recovery, persistence, removal")
    }
}
