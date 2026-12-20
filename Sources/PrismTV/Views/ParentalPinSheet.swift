import SwiftUI

struct ParentalPinSheet: View {
    let app: AppModel

    @Environment(\.dismiss) private var dismiss
    @FocusState private var pinFocused: Bool

    @State private var enteredPIN: String = ""
    @State private var errorMessage: String?

    var body: some View {
        VStack(spacing: 16) {
            Image(systemName: app.isParentalUnlockedForSession ? "lock.open.fill" : "lock.shield.fill")
                .font(.system(size: 36))
                .foregroundStyle(Color.accentColor)

            Text(app.isParentalUnlockedForSession ? "Parental Controls Unlocked" : "Unlock Restricted Categories")
                .font(.headline)

            if app.isParentalUnlockedForSession {
                Text("Adult and censored categories are currently visible for this session.")
                    .font(.callout)
                    .foregroundStyle(.secondary)
                    .multilineTextAlignment(.center)

                HStack(spacing: 10) {
                    Button("Cancel") { dismiss() }
                        .keyboardShortcut(.cancelAction)
                    Button("Lock Now") {
                        app.lockParental()
                        dismiss()
                    }
                    .prismGlassButton(prominent: true)
                    .keyboardShortcut(.defaultAction)
                }
            } else {
                Text("Enter your Parental Control PIN to unlock censored and adult categories for this session.")
                    .font(.callout)
                    .foregroundStyle(.secondary)
                    .multilineTextAlignment(.center)

                SecureField("PIN", text: $enteredPIN)
                    .textFieldStyle(.roundedBorder)
                    .font(.title3.monospaced())
                    .multilineTextAlignment(.center)
                    .frame(width: 180)
                    .focused($pinFocused)
                    .onSubmit {
                        submitPIN()
                    }

                if let errorMessage {
                    Text(errorMessage)
                        .font(.caption)
                        .foregroundStyle(.red)
                }

                HStack(spacing: 10) {
                    Button("Cancel") { dismiss() }
                        .keyboardShortcut(.cancelAction)
                    Button("Unlock") { submitPIN() }
                        .prismGlassButton(prominent: true)
                        .keyboardShortcut(.defaultAction)
                        .disabled(enteredPIN.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
                }
            }
        }
        .padding(24)
        .frame(width: 360)
        .background(Color(red: 0.055, green: 0.065, blue: 0.095))
        .environment(\.colorScheme, .dark)
        .onAppear {
            pinFocused = true
        }
    }

    private func submitPIN() {
        if app.unlockParental(pin: enteredPIN) {
            dismiss()
        } else {
            errorMessage = "Incorrect PIN. Check Settings -> General -> Parental Controls."
            enteredPIN = ""
        }
    }
}
