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
    func test(_ s:Server,_ address:String) async throws {
        guard !UserDefaults.standard.bool(forKey:"localPlayback") else { throw ConnectionIssue("Offline mode is on.") }
        var request = URLRequest(url:s.url("ping",at:address))
        request.timeoutInterval = 3
        let (data,response) = try await probe.data(for:request)
        _ = try Server.decode(data,(response as? HTTPURLResponse)?.statusCode ?? 0)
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
