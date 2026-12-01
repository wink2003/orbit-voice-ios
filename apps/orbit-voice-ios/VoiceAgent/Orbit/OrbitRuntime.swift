import LiveKit

#if os(iOS)
import AVFoundation
#endif

@MainActor
final class OrbitRuntime: NSObject {
    static let shared = OrbitRuntime()

    let authentication: OrbitAuthentication
    let appLock: OrbitAppLock
    let session: Session
    let localMedia: LocalMedia
    let audioOptions: AudioOptions
    // Diagnostics are deliberately lazy and optional. A failed or unavailable
    // observer must never participate in paired-auth or ordinary app launch.
    private var realtimeDiagnostics: OrbitRealtimeDiagnostics?
    private var voiceAudioWasActivated = false

    private override init() {
        authentication = OrbitAuthentication()
        appLock = OrbitAppLock()

        let session = Session(
            tokenSource: OrbitTokenSource(),
            options: SessionOptions(room: Room(
                roomOptions: RoomOptions(
                    defaultScreenShareCaptureOptions: ScreenShareCaptureOptions(useBroadcastExtension: true)
                )
            ))
        )
        self.session = session

        let localMedia = LocalMedia(session: session)
        self.localMedia = localMedia
        audioOptions = AudioOptions(localMedia: localMedia)
        super.init()
        session.room.add(delegate: self)

        // Main Orbit must be a quiet citizen until the person explicitly
        // starts Voice. Configuring LiveKit's engine as available here can
        // activate the shared AVAudioSession during ordinary app launch and
        // duck playback from another app.
        configureAudioForIdle()
    }

    /// Starts the Main-only voice session after an explicit user/AppIntent
    /// request. No Main screen should call `session.start()` directly.
    func startVoiceSession() async {
        configureAudioForVoiceStart()
        installRealtimeDiagnosticsIfNeeded()
        voiceAudioWasActivated = true
        await session.start()
    }

    private func installRealtimeDiagnosticsIfNeeded() {
        guard realtimeDiagnostics == nil else { return }
        let diagnostics = OrbitRealtimeDiagnostics()
        realtimeDiagnostics = diagnostics
        session.room.add(delegate: diagnostics)
    }

    /// Queues the voice start for an App Intent: perform() returns first (Task.yield), so Siri and the Shortcut keep audio ownership.
    @MainActor
    func requestStartFromAppIntent() {
        Task { @MainActor in
            await Task.yield()
            await startVoiceSession()
        }
    }

    /// Releases Main Orbit's LiveKit audio ownership after a normal stop.
    /// LiveKit ends the active session first; disabling the engine afterwards
    /// prevents idle Chat/Family/Settings use from retaining an audio session.
    func endVoiceSession() async {
        await session.end()
        session.restoreMessageHistory([])
        releaseVoiceAudioOwnership()
    }

    private func configureAudioForVoiceStart() {
        AudioManager.shared.audioSession.isAutomaticConfigurationEnabled = true
        try? AudioManager.shared.setEngineAvailability(.default)
    }

    private func configureAudioForIdle() {
        AudioManager.shared.audioSession.isAutomaticConfigurationEnabled = false
        try? AudioManager.shared.setEngineAvailability(.none)
    }

    /// LiveKit engine availability alone does not deactivate the iOS audio
    /// session.  Leaving that session active retains the system ducking
    /// applied while recording.  This Main-only gate is called after every
    /// local or transport-driven end, never during ordinary app launch.
    private func releaseVoiceAudioOwnership() {
        configureAudioForIdle()
        guard voiceAudioWasActivated else { return }
        voiceAudioWasActivated = false
        #if os(iOS)
        try? AVAudioSession.sharedInstance().setActive(false, options: [.notifyOthersOnDeactivation])
        #endif
    }
}

extension OrbitRuntime: RoomDelegate {
    nonisolated func room(
        _: Room,
        didUpdateConnectionState connectionState: ConnectionState,
        from oldConnectionState: ConnectionState
    ) {
        guard connectionState == .disconnected, oldConnectionState != .disconnected else { return }
        Task { @MainActor [weak self] in
            self?.releaseVoiceAudioOwnership()
        }
    }
}
