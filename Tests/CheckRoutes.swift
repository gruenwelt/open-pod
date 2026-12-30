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
        let body:String
        if url.path.hasSuffix("search3.view") {
            let title = String(repeating:"x",count:20000)
            body = #"{"subsonic-response":{"status":"ok","searchResult3":{"song":[{"id":"a","title":"\#(title)"}]}}}"#
        } else { body = #"{"subsonic-response":{"status":"ok"}}"# }
        client?.urlProtocol(self,didLoad:Data(body.utf8))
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
        do {
            _ = try await routes.measure(s,at:s.address,speed:false)
            fatalError("Unreachable address reported success")
        } catch { precondition((error as? URLError)?.code == .cannotConnectToHost) }
        let speed = try await routes.measure(s,at:remote,speed:true)
        precondition(speed.contains("Mbps") && speed.contains("ms"))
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
        let single = try await routes.measure(s,at:s.address,speed:false)
        precondition(single.contains("ms") && !single.contains("Mbps"))
        print("PASS speed, latency, failed and single address, failover, base path, home recovery, persistence, removal")
    }
}
