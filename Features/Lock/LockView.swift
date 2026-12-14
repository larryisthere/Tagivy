import AppKit
import LocalAuthentication
import LocalAuthenticationEmbeddedUI
import SwiftUI

/// What the lock screen offers, as in Passwords: Touch ID, or a password field in its place.
enum LockScreenMode: Equatable {
    case touchID
    case password
}

/// Shown in place of the library while it is locked. Touch ID is taken in this screen itself,
/// and Use Password… turns the screen into a password field, so there is never a system dialog.
struct LockView: View {
    let mode: LockScreenMode
    /// The context Touch ID waits on while `mode` is `.touchID`.
    let touchIDContext: LAContext?
    let isVerifying: Bool
    /// Goes up by one each time a password isn't accepted.
    let passwordRejections: Int
    let usePassword: () -> Void
    let submitPassword: (String) -> Void
    /// Back to Touch ID from the password field, when Touch ID can be used.
    let cancelPassword: (() -> Void)?

    @State private var password = ""

    var body: some View {
        VStack(spacing: 0) {
            icon
                .padding(.bottom, 16)

            Text(.lockTitle(AppConfiguration.displayName))
                .font(.system(size: 20, weight: .bold))

            Text(message)
                .font(.title3)
                .foregroundStyle(.secondary)
                .multilineTextAlignment(.center)
                .padding(.top, 2)

            Group {
                switch mode {
                case .touchID:
                    Button(action: usePassword) {
                        Text(.lockActionUsePassword)
                            .frame(width: 196)
                    }
                    .buttonBorderShape(.capsule)
                    .disabled(isVerifying)
                case .password:
                    PasswordField(
                        text: $password,
                        isEnabled: !isVerifying,
                        focusRequest: passwordRejections,
                        onSubmit: submit,
                        onCancel: cancelPassword
                    )
                    .frame(width: 224)
                    .modifier(Shake(animatableData: CGFloat(passwordRejections)))
                    .animation(.linear(duration: 0.4), value: passwordRejections)
                }
            }
            .controlSize(.large)
            // The button and the field take the same height, so switching doesn't move the screen.
            .frame(height: 32)
            .padding(.top, 18)
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .padding(40)
        .onExitCommand(perform: mode == .password ? cancelPassword : nil)
        .onChange(of: passwordRejections) {
            password = ""
        }
        .onChange(of: mode) {
            password = ""
        }
    }

    private var message: LocalizedStringResource {
        switch mode {
        case .touchID: .lockPromptTouchID
        case .password: .lockPromptPassword(NSFullUserName())
        }
    }

    private func submit() {
        guard !password.isEmpty, !isVerifying else { return }
        submitPassword(password)
    }

    private var icon: some View {
        Image(nsImage: NSApp.applicationIconImage)
            .resizable()
            .interpolation(.high)
            .frame(width: 64, height: 64)
            .overlay(alignment: .bottomTrailing) {
                badge.offset(x: 16, y: 12)
            }
            .accessibilityHidden(true)
    }

    private var badge: some View {
        ZStack {
            Circle()
                .fill(.white)
            if mode == .touchID, let touchIDContext {
                // Like Passwords, the badge is the system Touch ID view itself; macOS takes the
                // finger there instead of in a dialog while its context is evaluated.
                TouchIDView(context: touchIDContext)
                    .clipShape(Circle())
                    .id(ObjectIdentifier(touchIDContext))
            } else {
                Image(systemName: "lock.fill")
                    .font(.system(size: 22, weight: .medium))
                    .foregroundStyle(.black)
            }
        }
        .frame(width: 45, height: 45)
    }
}

/// The system's Touch ID view. While its context evaluates a biometric policy, macOS takes the
/// finger here instead of showing a dialog.
private struct TouchIDView: NSViewRepresentable {
    let context: LAContext

    func makeNSView(context representableContext: Context) -> TouchIDBadgeView {
        TouchIDBadgeView(context: context)
    }

    func updateNSView(_ view: TouchIDBadgeView, context representableContext: Context) {}
}

/// Holds the system Touch ID view drawn smaller than its natural size, so its fingerprint fills
/// the badge as in Passwords, and clips its animation to the badge's circle.
final class TouchIDBadgeView: NSView {
    /// The system view's natural size, and the size it is drawn at inside the badge.
    private static let naturalSize: CGFloat = 64
    private static let drawnSize: CGFloat = 37

    private let touchIDView: LAAuthenticationView

    init(context: LAContext) {
        touchIDView = LAAuthenticationView(context: context, controlSize: .regular)
        super.init(frame: .zero)
        wantsLayer = true
        layer?.masksToBounds = true
        addSubview(touchIDView)
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError("init(coder:) is not supported") }

    override func layout() {
        super.layout()
        layer?.cornerRadius = min(bounds.width, bounds.height) / 2
        let size = Self.naturalSize
        touchIDView.frame = NSRect(x: bounds.midX - size / 2, y: bounds.midY - size / 2, width: size, height: size)
        // Scale what the container draws around its center; the system view keeps its own size.
        let scale = Self.drawnSize / Self.naturalSize
        var transform = CATransform3DMakeTranslation(bounds.midX, bounds.midY, 0)
        transform = CATransform3DScale(transform, scale, scale, 1)
        transform = CATransform3DTranslate(transform, -bounds.midX, -bounds.midY, 0)
        layer?.sublayerTransform = transform
    }
}

/// The system secure text field. Unlike SwiftUI's SecureField, it limits typing to Roman
/// keyboards, so an input method such as Pinyin can't put full-width characters into the
/// password, as in Passwords and the login window.
private struct PasswordField: NSViewRepresentable {
    @Binding var text: String
    let isEnabled: Bool
    /// The field takes keyboard focus when it appears and whenever this changes.
    let focusRequest: Int
    let onSubmit: () -> Void
    /// Escape; the field editor keeps it from reaching the view's exit command.
    let onCancel: (() -> Void)?

    func makeCoordinator() -> Coordinator { Coordinator(self) }

    func makeNSView(context: Context) -> NSSecureTextField {
        let field = NSSecureTextField()
        field.placeholderString = String(localized: .lockPasswordPlaceholder)
        field.bezelStyle = .roundedBezel
        field.controlSize = .large
        field.font = .systemFont(ofSize: NSFont.systemFontSize(for: .large))
        field.delegate = context.coordinator
        field.target = context.coordinator
        field.action = #selector(Coordinator.submit)
        DispatchQueue.main.async { Self.focus(field) }
        return field
    }

    func updateNSView(_ field: NSSecureTextField, context: Context) {
        context.coordinator.parent = self
        if field.stringValue != text { field.stringValue = text }
        field.isEnabled = isEnabled
        if context.coordinator.focusRequest != focusRequest {
            context.coordinator.focusRequest = focusRequest
            DispatchQueue.main.async { Self.focus(field) }
        }
    }

    /// Focuses the field with typing limited to Roman keyboards from the first keystroke.
    private static func focus(_ field: NSSecureTextField) {
        guard field.window?.makeFirstResponder(field) == true else { return }
        restrictToRomanInput(field)
    }

    fileprivate static func restrictToRomanInput(_ field: NSTextField) {
        let editor = field.currentEditor() as? NSTextView
        editor?.inputContext?.allowedInputSourceLocales = [NSAllRomanInputSourcesLocaleIdentifier]
    }

    @MainActor
    final class Coordinator: NSObject, NSTextFieldDelegate {
        var parent: PasswordField
        var focusRequest: Int

        init(_ parent: PasswordField) {
            self.parent = parent
            focusRequest = parent.focusRequest
        }

        func controlTextDidBeginEditing(_ notification: Notification) {
            guard let field = notification.object as? NSTextField else { return }
            PasswordField.restrictToRomanInput(field)
        }

        func control(_ control: NSControl, textView: NSTextView, doCommandBy selector: Selector) -> Bool {
            guard selector == #selector(NSResponder.cancelOperation(_:)), let onCancel = parent.onCancel else {
                return false
            }
            onCancel()
            return true
        }

        func controlTextDidChange(_ notification: Notification) {
            guard let field = notification.object as? NSTextField else { return }
            parent.text = field.stringValue
        }

        @objc func submit() {
            parent.onSubmit()
        }
    }
}

/// Shakes sideways once each time `animatableData` goes up by one, like a rejected password.
private struct Shake: GeometryEffect {
    var animatableData: CGFloat

    func effectValue(size: CGSize) -> ProjectionTransform {
        ProjectionTransform(CGAffineTransform(translationX: 8 * sin(animatableData * .pi * 4), y: 0))
    }
}
