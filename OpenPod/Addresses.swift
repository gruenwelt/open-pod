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
    func verify(_ values:[String]? = nil,add:String? = nil) {
        busy = true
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
                            if address == current { Label("Current route",systemImage:"checkmark.circle.fill").font(.caption).foregroundStyle(.green) }
                        }
                        Spacer()
                        Menu {
                            if address != addresses.first {
                                Button("Try first") { verify([address]+addresses.filter{$0 != address}) }
                            }
                            if address != server.address {
                                Button("Remove",role:.destructive) { verify(addresses.filter{$0 != address}) }
                            }
                        } label: { Image(systemName:"ellipsis.circle").frame(width:44,height:44) }
                    }
                }
                Button("Test addresses in order") { verify() }
                if busy { ProgressView() }
                if !status.isEmpty { Text(status).font(.footnote) }
            } header: { Text("Connection priority") } footer: {
                Text("Put your home address first and your remote address second. Open Pod tries the next address when a connection fails. The original account keeps its downloads and queue.")
            }
            Section {
                TextField("https://server.example.ts.net",text:$input).keyboardType(.URL).textInputAutocapitalization(.never).autocorrectionDisabled()
                Button("Add address") {
                    do {
                        let other = try Server(input,server.user,server.password)
                        guard !other.isDemo,!addresses.contains(other.address),other.address.lowercased().hasPrefix("https://") else { throw ConnectionIssue("Enter a new HTTPS address for this server.") }
                        candidate = other.address
                        confirming = true
                    } catch { status = error.localizedDescription }
                }.disabled(input.isEmpty || addresses.count >= 5)
            } footer: { Text("Use HTTPS, including for Tailscale. Only add addresses you control for this same Navidrome library. A successful login cannot prove two libraries are identical.") }
        }.disabled(busy).navigationTitle("Server addresses").keepNavigationBarVisible().onAppear { refresh() }
        .alert("Trust this address?",isPresented:$confirming) {
            Button("Cancel",role:.cancel) {}
            Button("Verify and add") { verify(addresses+[candidate],add:candidate) }
        } message: { Text("Open Pod will send your username and a login token to \(candidate) now and on future connections.") }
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
