import SwiftUI

struct ServerAddresses:View {
    let server:Server
    @State private var addresses:[String] = []
    @State private var current = ""
    @State private var input = ""
    @State private var candidate = ""
    @State private var confirming = false
    @State private var busy = false
    @State private var status = ""
    let routes = Routes.shared
    func refresh() { addresses = routes.list(server); current = routes.current(server) }
    @State private var results = [String:String]()
    func check(_ targets:[String],speed:Bool = false) {
        busy = true
        status = ""
        results = [:]
        Task {
            defer { busy = false; refresh() }
            for address in targets {
                results[address] = speed ? "Measuring speed…" : "Testing connection…"
                do { results[address] = try await routes.measure(server,at:address,speed:speed) }
                catch { results[address] = "Test failed · "+error.localizedDescription }
            }
        }
    }
    func verify(_ values:[String]? = nil,add:String? = nil) {
        busy = true
        results = [:]; status = "Verifying…"
        Task {
            defer { busy = false;refresh() }
            do {
                if let add { try await routes.test(server,add) }
                if let values { try routes.update(server,values); input = "" }
                if routes.list(server).count == 1 { try await routes.test(server,server.address) }
                else { try await routes.resolve(server,force:true) }
                status = "Connected"
            } catch { status = error.localizedDescription }
        }
    }
    var body:some View {
        List {
            Section {
                ForEach(addresses,id:\.self) { address in
                    HStack {
                        VStack(alignment:.leading) {
                            Text(address).font(.subheadline)
                            if let result = results[address] { Text(result).font(.footnote).monospacedDigit() }
                            if address == current { Label("Current route",systemImage:"checkmark.circle.fill").font(.caption).foregroundStyle(.green) }
                        }
                        Spacer()
                        Menu {
                            if addresses.count > 1 {
                            Button("Test connection") { check([address]) }
                            Button("Test download speed") { check([address],speed:true) }
                            }
                            Button("Copy address") { UIPasteboard.general.string = address }
                            if address != addresses.first {
                                Button("Try first") { verify([address]+addresses.filter{$0 != address}) }
                            }
                            if address != server.address {
                                Button("Remove",role:.destructive) { verify(addresses.filter{$0 != address}) }
                            }
                        } label: { Image(systemName:"ellipsis.circle").frame(width:44,height:44) }
                    }
                }
                Button(addresses.count > 1 ? "Test addresses in order" : "Test connection") { check(addresses) }
                Button(addresses.count > 1 ? "Test speed of all addresses" : "Test download speed") { check(addresses,speed:true) }
                Text("Estimates speed using up to 500 song descriptions per address. Includes server processing time.").font(.caption).foregroundStyle(.secondary)
                if busy { ProgressView() }
                if !status.isEmpty { Text(status).font(.footnote) }
            } header: { Text("Connection priority") } footer: {
                Text("Put your home address first and your remote address second. Open Pod tries the next address when a connection fails. The original account keeps its downloads and queue.")
            }
            Section {
                TextField("https://server.example.ts.net",text:$input).keyboardType(.URL).textInputAutocapitalization(.never).autocorrectionDisabled()
                Button("Add address") {
                    do {
                        let other = try Server(input,server.user,server.password,apiKey:server.usesAPIKey == true)
                        guard !other.isDemo,!addresses.contains(other.address) else { throw ConnectionIssue("Enter a different address for this server.") }
                        candidate = other.address
                        confirming = true
                    } catch { status = error.localizedDescription }
                }.disabled(input.isEmpty || addresses.count >= 5)
            } footer: { Text("Private LAN addresses can use http:// with password login on trusted Wi-Fi. Tailscale and API keys require HTTPS. Only add addresses you control for this same Navidrome library. A successful login cannot prove two libraries are identical.") }
        }.disabled(busy).navigationTitle("Server addresses").keepNavigationBarVisible().onAppear { refresh() }
        .alert("Trust this address?",isPresented:$confirming) {
            Button("Cancel",role:.cancel) {}
            Button("Verify and add") { verify(addresses+[candidate],add:candidate) }
        } message: { Text((candidate.hasPrefix("http://") ? "HTTP is unencrypted. Login tokens and music can be intercepted. Only use this route on a trusted network. " : "") + "Open Pod will send your login credentials to \(candidate) now and on future connections.") }
    }
}

enum SavedAccounts {
    static var all:[Server] { SecureData.read("accounts",as:[Server].self) ?? [] }
}
struct AccountList:View {
    let server:Server
    @State private var accounts = SavedAccounts.all
    @State private var issue = ""
    func set(_ list:[Server]) {
        do { try SecureData.write(list,"accounts"); accounts = list }
        catch { issue = error.localizedDescription }
    }
    var body:some View {
        List {
            Section {
                Button("Save current account") { set([server]+accounts.filter{$0.scope != server.scope}) }
                ForEach(accounts,id:\.scope) { item in
                    VStack(alignment:.leading) {
                        Text(item.user).bold()
                        Text(item.address).font(.caption)
                        Button("Forget saved login",role:.destructive) { set(accounts.filter{$0.scope != item.scope}) }
                    }
                }
                if !issue.isEmpty { Text(issue) }
            } footer: { Text("Saved logins stay in this device’s Keychain until forgotten, even after disconnecting. Switch under Change server → Saved accounts. Use Server addresses for another route to this same library.") }
        }.navigationTitle("Saved accounts").keepNavigationBarVisible()
    }
}

struct ServerTests:View {
    let server:Server
    @State private var busy = false
    @State private var result = ""
    var body:some View {
        if !server.isDemo {
            Button { check(false) } label: { Label("Test server connection",systemImage:"network") }.disabled(busy)
            Button { check(true) } label: { Label("Test download speed",systemImage:"speedometer") }.disabled(busy)
            if !result.isEmpty {
                HStack {
                    if busy { ProgressView() }
                    Text(result).font(.footnote).monospacedDigit()
                }
            }
            Text("Tests the current address. Speed includes server processing and uses up to 500 song descriptions.").font(.caption).foregroundStyle(.secondary)
        }
    }
    private func check(_ speed:Bool) {
        busy = true
        result = speed ? "Measuring speed…" : "Testing connection…"
        Task {
            defer { busy = false }
            do { result = try await Routes.shared.measure(server,at:Routes.shared.current(server),speed:speed) }
            catch { result = "Test failed · "+error.localizedDescription }
        }
    }
}
