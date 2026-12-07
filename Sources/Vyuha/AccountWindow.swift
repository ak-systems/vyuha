import AppKit
import SwiftUI

/// The Account window: which sync server, who is signed in, and how the
/// last sync went.
struct AccountView: View {
    @ObservedObject var account: Account
    @ObservedObject var sync: SyncEngine
    @State private var address: String
    @State private var problem: String?

    init(account: Account, sync: SyncEngine) {
        self.account = account
        self.sync = sync
        _address = State(initialValue: account.server?.absoluteString ?? "")
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            Text("Keep your layouts, and the layout each display uses, with your account, and the same on every Mac you sign in on.")
                .foregroundColor(.secondary)
                .fixedSize(horizontal: false, vertical: true)

            HStack {
                Text("Sync server")
                TextField("https://", text: $address)
                    .textFieldStyle(.roundedBorder)
                    .disableAutocorrection(true)
                    .onSubmit(save)
                Button("Save", action: save)
                    .disabled(Account.address(address) == account.server && !(address.isEmpty && account.server != nil))
            }

            HStack {
                if let tokens = account.tokens {
                    Label(tokens.name.map { "Signed in as \($0)" } ?? "Signed in", systemImage: "person.crop.circle.fill")
                    Spacer()
                    Button("Sign Out") {
                        account.signOut()
                        sync.forget()
                    }
                } else if account.isSigningIn {
                    ProgressView().controlSize(.small)
                    Text("Finish signing in in your browser…").foregroundColor(.secondary)
                    Spacer()
                } else {
                    Text("Not signed in").foregroundColor(.secondary)
                    Spacer()
                    Button("Sign In…", action: signIn).disabled(account.server == nil)
                }
            }

            if account.isSignedIn { statusRow }

            if let problem {
                Label(problem, systemImage: "exclamationmark.triangle.fill")
                    .foregroundColor(.orange)
                    .fixedSize(horizontal: false, vertical: true)
            }
            Spacer(minLength: 0)
        }
        .padding(20)
        .frame(width: 480)
        .frame(minHeight: 210)
    }

    @ViewBuilder
    private var statusRow: some View {
        HStack {
            switch sync.status {
            case .off:
                Text("Not synced yet").foregroundColor(.secondary)
            case .syncing:
                ProgressView().controlSize(.small)
                Text("Syncing…").foregroundColor(.secondary)
            case .synced(let date):
                Label("Synced at \(date.formatted(date: .omitted, time: .shortened))", systemImage: "checkmark.circle")
                    .foregroundColor(.secondary)
            case .failed(let why):
                Label(why, systemImage: "exclamationmark.triangle.fill").foregroundColor(.orange)
                    .fixedSize(horizontal: false, vertical: true)
            case .unreadable(let why):
                Label(why, systemImage: "exclamationmark.triangle.fill").foregroundColor(.orange)
                    .fixedSize(horizontal: false, vertical: true)
            }
            Spacer()
            if case .unreadable = sync.status {
                Button("Replace With This Mac's") { sync.replaceRemote() }
                    .help("Put this Mac's layouts in place of the copy kept for the account")
            }
            Button("Sync Now") { sync.sync() }.disabled(sync.status == .syncing)
        }
    }

    private func save() {
        do {
            let before = account.server
            try account.setServer(address)
            if account.server != before { sync.forget() }
            address = account.server?.absoluteString ?? ""
            problem = nil
        } catch {
            problem = error.localizedDescription
        }
    }

    private func signIn() {
        problem = nil
        Task {
            do {
                try await account.signIn()
                // The browser took the front; come back to show the result.
                NSApp.activate(ignoringOtherApps: true)
            } catch {
                problem = error.localizedDescription
            }
        }
    }
}

/// Owns the one Account window.
@MainActor
final class AccountWindow {
    private var window: NSWindow?

    func show(account: Account, sync: SyncEngine) {
        if window == nil {
            let created = NSWindow(contentViewController: NSHostingController(rootView: AccountView(account: account, sync: sync)))
            created.title = "Vyuha Account"
            created.styleMask = [.titled, .closable]
            created.isReleasedWhenClosed = false
            created.center()
            window = created
        }
        NSApp.activate(ignoringOtherApps: true)
        window?.makeKeyAndOrderFront(nil)
    }
}
