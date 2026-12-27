import SwiftUI

/// Centered over a canvas that can't come alive because a macOS privacy
/// permission is missing. Replaces what used to be a yellow one-line banner:
/// it names the permission, restates what granting it buys, and offers the
/// fix. `AppState.handleAppActivation` clears it automatically when the user
/// returns from System Settings with the box ticked.
struct PermissionCard: View {
    @Environment(AppState.self) private var appState
    let permission: PrivacyPermission
    /// It has one, and doesn't only go up to one. When macOS asks how small the window can get, everything is offered no
    /// width at all, and the words would be one letter wide and 2,000 points tall.
    let width: CGFloat

    var body: some View {
        // In a low window without the symbol and with less air, for all of the words and both buttons to be there.
        ViewThatFits(in: .vertical) {
            card(isCompact: false)
            card(isCompact: true)
        }
    }

    private func card(isCompact: Bool) -> some View {
        VStack(spacing: 8) {
            if !isCompact {
                Image(systemName: permission.symbol)
                    .font(.system(size: 32, weight: .medium))
                    .foregroundStyle(.ink(0.9))
                    .padding(.bottom, 6)
                    .accessibilityHidden(true)
            }
            Text(permission.actionTitle)
                .font(.title3.weight(.semibold))
            Text(permission.explanation)
                .font(.callout)
                .foregroundStyle(.ink(0.75))
                .multilineTextAlignment(.center)
                .fixedSize(horizontal: false, vertical: true)
            HStack(spacing: 10) {
                Button("Open System Settings…") {
                    appState.openPermissionSettings(permission)
                }
                .buttonStyle(.borderedProminent)
                Button("Try Again") {
                    appState.retryBlockedSource()
                }
            }
            .padding(.top, isCompact ? 4 : 12)
        }
        .chromeForeground()
        .padding(.horizontal, isCompact ? 20 : 32)
        .padding(.vertical, isCompact ? 16 : 28)
        .frame(width: width)
        .chromeGlass(in: .rect(cornerRadius: 24))
    }
}
