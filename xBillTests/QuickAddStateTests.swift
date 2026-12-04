import Testing
@testable import xBill

/// OFFLINE-01: adding works offline (the outbox sends it later), so Home's quick actions must
/// not switch off without a connection. The owner hit "Unavailable offline" on the 1.10 build.
@Suite("Home quick add availability")
@MainActor
struct QuickAddStateTests {
    @Test("Offline, with groups and signed in: enabled, and says it sends later")
    func offlineStaysEnabled() {
        let state = HomeView.quickAddState(isConnected: false, hasGroups: true, signedIn: true)
        #expect(state.isEnabled)
        #expect(state.subtitle == "Sends when you're back online")
    }

    @Test("Online, with groups and signed in: enabled")
    func onlineEnabled() {
        #expect(HomeView.quickAddState(isConnected: true, hasGroups: true, signedIn: true)
                == .init(isEnabled: true, subtitle: "Choose a group"))
    }

    @Test("No groups: disabled whatever the connection")
    func noGroupsDisabled() {
        for connected in [true, false] {
            #expect(HomeView.quickAddState(isConnected: connected, hasGroups: false, signedIn: true)
                    == .init(isEnabled: false, subtitle: "Create a group first"))
        }
    }

    @Test("Not signed in: disabled")
    func signedOutDisabled() {
        #expect(!HomeView.quickAddState(isConnected: true, hasGroups: true, signedIn: false).isEnabled)
        #expect(!HomeView.quickAddState(isConnected: false, hasGroups: true, signedIn: false).isEnabled)
    }
}
