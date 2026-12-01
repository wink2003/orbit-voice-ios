import AppIntents

/// Starts Main Orbit voice from Siri or a personal Shortcut. Opens the app in the foreground (iOS must foreground an app before microphone capture).
struct StartOrbitIntent: AppIntent {
    nonisolated static let title: LocalizedStringResource = "Start Orbit"
    nonisolated static let description = IntentDescription("Opens Orbit and starts its voice session.")
    nonisolated static let openAppWhenRun = true

    @MainActor
    func perform() async throws -> some IntentResult {
        OrbitRuntime.shared.requestStartFromAppIntent()
        return .result()
    }
}

/// Hands-free start for a personal Shortcut: the Shortcut opens Orbit, starts the voice session and brings the previous app back with «Open App [Previous App]».
/// Like Orbit Mini, the start is queued after perform() returns so the intent does not compete with Siri for the microphone.
/// Returning to the previous app belongs to the Shortcut; Orbit only owns the voice session.
struct StartOrbitHandsFreeIntent: AppIntent {
    nonisolated static let title: LocalizedStringResource = "Start Orbit Hands-Free"
    nonisolated static let description = IntentDescription("Opens Orbit and starts a hands-free voice session.")
    nonisolated static let openAppWhenRun = true

    @available(iOS 26.0, *)
    nonisolated static var supportedModes: IntentModes { .foreground(.immediate) }

    @MainActor
    func perform() async throws -> some IntentResult {
        OrbitRuntime.shared.requestStartFromAppIntent()
        return .result()
    }
}

struct EndOrbitIntent: AppIntent {
    nonisolated static let title: LocalizedStringResource = "Stop Orbit"
    nonisolated static let description = IntentDescription("Ends the active Orbit voice session.")
    nonisolated static let openAppWhenRun = false

    @MainActor
    func perform() async throws -> some IntentResult {
        await OrbitRuntime.shared.endVoiceSession()
        return .result()
    }
}
