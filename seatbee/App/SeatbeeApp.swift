import SwiftUI
import SwiftData

@main
struct SeatbeeApp: App {
    @State private var appState = AppState()
    @Environment(\.scenePhase) private var scenePhase
    @State private var wasInBackground = false

    var body: some Scene {
        WindowGroup {
            RootView()
                .environment(appState)
                .onChange(of: scenePhase) { _, phase in
                    if phase == .background { wasInBackground = true }
                    if phase == .active, wasInBackground {
                        wasInBackground = false
                        Task { await appState.resume() }
                    }
                }
                .onOpenURL { url in
                    Task {
                        await appState.auth.handleDeepLink(url: url)
                    }
                }
        }
    }
}

struct RootView: View {
    @Environment(AppState.self) private var appState

    var body: some View {
        Group {
            if !appState.auth.isAuthenticated {
                AuthView()
            } else if appState.auth.needsSignupConsent {
                // First-time signup on this device. Mirrors web's
                // PlannerAuthModal — collect role + marketing + TOS
                // before letting the user into the dashboard.
                SignupConsentView()
            } else {
                AppRouter()
            }
        }
        // The next person to sign in must not land on the last person's plan.
        .onChange(of: appState.auth.isAuthenticated) { _, signedIn in
            if !signedIn { appState.clearSession() }
        }
        .preferredColorScheme(.light)
        .animation(.seatbeeScreen, value: appState.auth.isAuthenticated)
        .animation(.seatbeeScreen, value: appState.auth.needsSignupConsent)
    }
}
