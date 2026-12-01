import AppIntents

/// Hands-free start for a personal Shortcut: the Shortcut opens Main Orbit, starts the voice session and brings the previous app back with «Open App [Previous App]».
/// Like Orbit Mini, the start is queued after perform() returns so the intent does not compete with Siri for the microphone.
/// Returning to the previous app belongs to the Shortcut; Orbit only owns the voice session.
/// Names are deliberately distinct from the plain "Start Orbit" / "Stop Orbit" that the owner already uses for Shortcuts.
struct MainOrbitHandsFreeIntent: AppIntent {
    nonisolated static let title: LocalizedStringResource = "Main Orbit Hands-Free"
    nonisolated static let description = IntentDescription("Opens Main Orbit and starts a hands-free voice session.")
    nonisolated static let openAppWhenRun = true

    @available(iOS 26.0, *)
    nonisolated static var supportedModes: IntentModes { .foreground(.immediate) }

    @MainActor
    func perform() async throws -> some IntentResult {
        OrbitRuntime.shared.requestStartFromAppIntent()
        return .result()
    }
}
