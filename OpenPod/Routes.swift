import Foundation
import Security

final class NoServerRedirect:NSObject,URLSessionTaskDelegate {
    func urlSession(_ session:URLSession,task:URLSessionTask,willPerformHTTPRedirection response:HTTPURLResponse,newRequest request:URLRequest,completionHandler:@escaping (URLRequest?)->Void) { completionHandler(nil) }
}

enum SecureData {
    static func query(_ name:String) -> [String:Any] {
        [kSecClass as String:kSecClassGenericPassword,kSecAttrService as String:"OpenPod.preferences",kSecAttrAccount as String:name]
    }
    static func read<T:Decodable>(_ name:String,as type:T.Type) -> T? {
        var q = query(name)
        q[kSecReturnData as String] = true
        var item:CFTypeRef?
        guard SecItemCopyMatching(q as CFDictionary,&item) == errSecSuccess,let data = item as? Data else { return nil }
        return try? JSONDecoder().decode(type,from:data)
    }
    static func write<T:Encodable>(_ value:T,_ name:String) throws {
        let q = query(name)
        let changes:[String:Any] = [kSecValueData as String:try JSONEncoder().encode(value),kSecAttrAccessible as String:kSecAttrAccessibleAfterFirstUnlockThisDeviceOnly]
        var status = SecItemAdd(q.merging(changes){ _,b in b } as CFDictionary,nil)
        if status == errSecDuplicateItem { status = SecItemUpdate(q as CFDictionary,changes as CFDictionary) }
        guard status == errSecSuccess else { throw ConnectionIssue("Keychain update failed.") }
    }
}

final class Routes:@unchecked Sendable {
    static let shared = Routes()
    private let lock = NSLock()
    private var lists = [String:[String]]()
    private var active = [String:String]()
    private var checked = [String:Date]()
    private let probe:URLSession
    init(configuration:URLSessionConfiguration = .ephemeral) { probe = URLSession(configuration:configuration,delegate:NoServerRedirect(),delegateQueue:nil) }
    func list(_ s:Server) -> [String] {
        if s.isDemo { return [s.address] }
        let key = s.scope
        lock.lock(); defer { lock.unlock() }
        if let values = lists[key] { return values }
        guard let values = SecureData.read("routes."+key,as:[String].self),values.contains(s.address) else { return [s.address] }
        lists[key] = values
        return values
    }
    func current(_ s:Server) -> String {
        let values = list(s)
        lock.lock(); defer { lock.unlock() }
        return active[s.scope].flatMap { values.contains($0) ? $0:nil } ?? values[0]
    }
    func update(_ s:Server,_ values:[String]) throws {
        guard !s.isDemo,values.contains(s.address),Set(values).count == values.count else { throw ConnectionIssue("Keep one copy of the original address.") }
        for value in values {
            let route = try Server(value,s.user,s.password,apiKey:s.usesAPIKey == true)
            guard !route.isDemo,route.address == value else { throw ConnectionIssue("Invalid server route.") }
        }
        try SecureData.write(values,"routes."+s.scope)
        lock.lock(); defer { lock.unlock() }
        lists[s.scope] = values
        active[s.scope] = values.first
        checked[s.scope] = nil
    }
    private func select(_ s:Server,_ value:String) {
        lock.lock(); defer { lock.unlock() }
        guard lists[s.scope]?.contains(value) == true else { return }
        active[s.scope] = value
        checked[s.scope] = Date()
    }
    func invalidate() {
        lock.lock(); defer { lock.unlock() }
        checked.removeAll()
    }
    private func fresh(_ key:String) -> Bool {
        lock.lock(); defer { lock.unlock() }
        return Date().timeIntervalSince(checked[key] ?? .distantPast) < 60
    }
    @discardableResult func test(_ s:Server,_ address:String) async throws -> Int {
        guard !UserDefaults.standard.bool(forKey:"localPlayback") else { throw ConnectionIssue("Offline mode is on.") }
        var request = URLRequest(url:s.url("ping",at:address))
        request.cachePolicy = .reloadIgnoringLocalCacheData
        request.timeoutInterval = 5
        let start = ProcessInfo.processInfo.systemUptime
        let (data,response) = try await probe.data(for:request)
        _ = try Server.decode(data,(response as? HTTPURLResponse)?.statusCode ?? 0)
        return max(1,Int((ProcessInfo.processInfo.systemUptime-start)*1000))
    }

    func measure(_ server:Server,at address:String,speed:Bool) async throws -> String {
        guard !server.isDemo else { throw ConnectionIssue("Connect to your Navidrome server to run this test.") }
        let latency = try await test(server,address)
        let result = "Connected · \(latency) ms"
        guard speed else { return result }
        var request = URLRequest(url:server.url("search3",["query":"","songCount":"500","artistCount":"0","albumCount":"0"],at:address))
        request.timeoutInterval = 15
        request.cachePolicy = .reloadIgnoringLocalCacheData
        request.setValue("identity",forHTTPHeaderField:"Accept-Encoding")
        let start = ProcessInfo.processInfo.systemUptime
        let (data,response) = try await probe.data(for:request)
        let elapsed = ProcessInfo.processInfo.systemUptime-start
        let http = response as? HTTPURLResponse
        let reply = try Server.decode(data,http?.statusCode ?? 0)
        guard reply.searchResult3?.song?.isEmpty == false,data.count >= 16384,elapsed > 0 else {
            return result+" · Too little library data to estimate speed."
        }
        let encoding = http?.value(forHTTPHeaderField:"Content-Encoding")?.lowercased() ?? "identity"
        let bytes = encoding == "identity" ? data.count : Int(http?.value(forHTTPHeaderField:"Content-Length") ?? "") ?? 0
        guard bytes > 0 else { return result+" · Compressed response size unavailable." }
        return result+" · "+String(format:"%.2f Mbps",Double(bytes)*8/elapsed/1_000_000)
    }

    @discardableResult func resolve(_ s:Server,force:Bool = false,excluding:String? = nil) async throws -> String {
        let values = list(s)
        if values.count == 1 { return values[0] }
        if !force && fresh(s.scope) { return current(s) }
        for address in values where address != excluding {
            try Task.checkCancellation()
            guard list(s).contains(address) else { continue }
            do {
                try await test(s,address)
                try Task.checkCancellation()
                guard list(s).contains(address) else { continue }
                select(s,address)
                return address
            } catch { try Task.checkCancellation() }
        }
        throw ConnectionIssue("No saved address responded. Check Wi-Fi, VPN or server login.")
    }
}
