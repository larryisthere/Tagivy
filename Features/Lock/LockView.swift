import AppKit
import SwiftUI

/// Shown in place of the library while it is locked. Touch ID is requested on its own when this
/// appears, so the one button here is the way to the password instead.
struct LockView: View {
    let isAuthenticating: Bool
    let canUseTouchID: Bool
    let usePassword: () -> Void

    var body: some View {
        VStack(spacing: 0) {
            icon
                .padding(.bottom, 16)

            Text(.lockTitle(AppConfiguration.displayName))
                .font(.system(size: 20, weight: .bold))

            Text(canUseTouchID ? .lockPromptTouchID : .lockPromptPassword)
                .font(.title3)
                .foregroundStyle(.secondary)
                .multilineTextAlignment(.center)
                .padding(.top, 2)

            Button(action: usePassword) {
                Text(.lockActionUsePassword)
                    .frame(width: 196)
            }
            .controlSize(.large)
            .buttonBorderShape(.capsule)
            .disabled(isAuthenticating)
            .padding(.top, 18)
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .padding(40)
    }

    private var icon: some View {
        Image(nsImage: NSApp.applicationIconImage)
            .resizable()
            .interpolation(.high)
            .frame(width: 64, height: 64)
            .overlay(alignment: .bottomTrailing) {
                if canUseTouchID {
                    Image(systemName: "touchid")
                        .font(.system(size: 34, weight: .regular))
                        .foregroundStyle(Color(nsColor: .systemPink))
                        .frame(width: 45, height: 45)
                        .background(Circle().fill(.white))
                        .offset(x: 16, y: 12)
                }
            }
            .accessibilityHidden(true)
    }
}
