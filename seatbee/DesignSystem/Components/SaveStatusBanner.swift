import SwiftUI

/// Shown only when an edit hasn't reached the server.
struct SaveStatusBanner: View {
    let status: PlanSync.Status
    let retry: () -> Void

    var body: some View {
        Group {
            switch status {
            case .waiting:
                Button(action: retry) {
                    label("icloud.slash", "Not saved yet. Keep Seatbee open and we'll keep trying.")
                }
                .buttonStyle(.plain)
                .accessibilityHint("Tries to save again now")
            case .notAllowed:
                label("lock", "You can view this plan but not change it.")
            case .saved, .saving:
                EmptyView()
            }
        }
        .animation(.easeInOut(duration: 0.2), value: status)
    }

    private func label(_ icon: String, _ text: String) -> some View {
        Label(text, systemImage: icon)
            .font(SBFont.caption)
            .foregroundStyle(Color.sbIvory)
            .padding(.horizontal, 14)
            .padding(.vertical, 9)
            .background(Color.sbCharcoal, in: Capsule())
            .padding(.horizontal, 16)
            .padding(.top, 4)
    }
}
