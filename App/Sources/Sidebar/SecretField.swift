import LocalAuthentication
import SwiftUI

/// A password field that can show what it holds. Hidden, it is dots, as a
/// password field is; the eye beside it shows the characters and hides
/// them again.
///
/// The field of a secret that is already in the vault starts empty, with
/// dots in place of the secret: always eight, so they say that something
/// is stored and nothing about its length. Typing replaces what is stored
/// and leaving the field alone keeps it, as before. The eye fetches the
/// stored secret (`stored`, which asks for Touch ID each time), and hiding
/// it takes it out of the field again, so that showing it once more asks
/// once more.
struct SecretField: View {
    let title: String
    @Binding var text: String
    /// Fetches the stored secret for this field, or `nil` when the vault
    /// has none. The parameter itself is `nil` when nothing is stored that
    /// could be shown: a new record, or one kept somewhere else.
    var stored: (() async throws -> String?)?

    @State private var shown = false
    /// The stored secret, while it is on show and has not been edited.
    @State private var fetched: String?
    @State private var problem: String?
    @State private var fetching = false

    /// Testing aid: `-demoShowSecrets YES` shows stored secrets as their
    /// editor opens, by the route the eye takes, and `-demoHideSecrets YES`
    /// with it hides them again two seconds later. Only in a run against a
    /// store named in the environment, never in the everyday app.
    private static let showsStoredSecrets: Bool = {
        let store = ProcessInfo.processInfo.environment["TOOLBOX_STORE_PATH"] ?? ""
        return !store.isEmpty && UserDefaults.standard.bool(forKey: "demoShowSecrets")
    }()
    private static let hidesThemAgain = UserDefaults.standard.bool(forKey: "demoHideSecrets")

    var body: some View {
        LabeledContent(title) {
            VStack(alignment: .trailing, spacing: 2) {
                HStack(spacing: 6) {
                    Group {
                        if shown {
                            TextField(title, text: $text, prompt: placeholder)
                        } else {
                            SecureField(title, text: $text, prompt: placeholder)
                        }
                    }
                    .labelsHidden()
                    .multilineTextAlignment(.trailing)
                    Button(action: toggle) {
                        Image(systemName: shown ? "eye.slash" : "eye")
                    }
                    .buttonStyle(.borderless)
                    .disabled(fetching || (text.isEmpty && stored == nil))
                    .help(help)
                    .accessibilityLabel(shown ? "Hide \(title)" : "Show \(title)")
                }
                if let problem {
                    Text(problem)
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }
            }
        }
        .onChange(of: text) { _, now in
            // Edited: it is what the user typed now, not what was fetched.
            if now != fetched { fetched = nil }
        }
        .task {
            guard Self.showsStoredSecrets, stored != nil, text.isEmpty else { return }
            toggle()
            guard Self.hidesThemAgain else { return }
            try? await Task.sleep(for: .seconds(2))
            if shown { toggle() }
        }
    }

    /// Dots for a stored secret, while nothing is typed over it.
    private var placeholder: Text? {
        stored == nil ? nil : Text(String(repeating: "•", count: 8))
    }

    private var help: String {
        if shown { return "Hide" }
        return text.isEmpty && stored != nil ? "Show what is stored" : "Show"
    }

    private func toggle() {
        problem = nil
        if shown {
            // What was fetched goes back to being in the vault only.
            if let fetched, text == fetched { text = "" }
            fetched = nil
            shown = false
            return
        }
        // What the user typed is theirs to look at.
        guard text.isEmpty, let stored else {
            shown = true
            return
        }
        fetching = true
        Task { @MainActor in
            defer { fetching = false }
            do {
                guard let secret = try await stored(), !secret.isEmpty else {
                    problem = "Nothing is stored for this field."
                    return
                }
                fetched = secret
                text = secret
                shown = true
            } catch is LAError {
                // Touch ID was cancelled or failed: the field stays as it is.
            } catch VaultError.cancelled {
            } catch {
                problem = describe(error)
            }
        }
    }
}
