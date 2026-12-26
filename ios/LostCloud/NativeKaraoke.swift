import AVFoundation
import Combine
import SwiftUI
import UIKit

/// A self-contained screen. Pass `onClose` when a UIKit presenter owns dismissal.
@MainActor
struct KaraokeScreen: View {
    @Environment(\.dismiss) private var dismiss
    @StateObject private var monitor = KaraokeMonitor()
    @State private var hasAppeared = false

    private let onClose: (() -> Void)?

    init(onClose: (() -> Void)? = nil) {
        self.onClose = onClose
    }

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 20) {
                Label("Караоке", systemImage: "mic")
                    .font(.title2.bold())
                    .accessibilityAddTraits(.isHeader)

                statusView

                VStack(alignment: .leading, spacing: 8) {
                    Text("Мой голос · \(Int((monitor.volume * 100).rounded()))%")
                    Slider(
                        value: Binding(
                            get: { monitor.volume },
                            set: { monitor.setVolume($0) }
                        ),
                        in: 0...1,
                        step: 0.01
                    )
                    .disabled(!monitor.isRunning)
                    .accessibilityLabel("Громкость моего голоса")
                    .accessibilityValue("\(Int((monitor.volume * 100).rounded())) процентов")
                }

                Text("Лучше использовать наушники: звук из динамика может вызвать обратную связь. В Bluetooth-наушниках возможна задержка.")
                    .font(.footnote)
                    .foregroundColor(.secondary)

                Button("Выключить караоке") {
                    monitor.stop()
                    if let onClose = onClose {
                        onClose()
                    } else {
                        dismiss()
                    }
                }
                .buttonStyle(.bordered)
            }
            .frame(maxWidth: 480, alignment: .leading)
            .padding(24)
            .frame(maxWidth: .infinity, alignment: .center)
        }
        .screenCanvas()
        .onAppear {
            guard !hasAppeared else { return }
            hasAppeared = true
            monitor.start()
        }
        .onDisappear { monitor.stop() }
        .onReceive(NotificationCenter.default.publisher(for: UIApplication.didEnterBackgroundNotification)
            .receive(on: DispatchQueue.main)) { _ in
            monitor.stopForEvent("Караоке выключено при уходе из приложения.")
        }
        .onReceive(NotificationCenter.default.publisher(for: AVAudioSession.interruptionNotification)
            .receive(on: DispatchQueue.main)) { notification in
            guard let rawValue = notification.userInfo?[AVAudioSessionInterruptionTypeKey] as? UInt,
                  AVAudioSession.InterruptionType(rawValue: rawValue) == .began else { return }
            monitor.stopForEvent("Микрофон отключён из-за прерывания аудио.")
        }
        .onReceive(NotificationCenter.default.publisher(for: AVAudioSession.routeChangeNotification)
            .receive(on: DispatchQueue.main)) { notification in
            guard let rawValue = notification.userInfo?[AVAudioSessionRouteChangeReasonKey] as? UInt,
                  let reason = AVAudioSession.RouteChangeReason(rawValue: rawValue),
                  reason == .oldDeviceUnavailable || reason == .newDeviceAvailable || reason == .noSuitableRouteForCategory else { return }
            monitor.stopForEvent("Аудиоустройство изменилось. Включите караоке снова.")
        }
        .onReceive(NotificationCenter.default.publisher(for: AVAudioSession.mediaServicesWereResetNotification)
            .receive(on: DispatchQueue.main)) { _ in
            monitor.stopForEvent("Аудиосистема перезапущена. Включите караоке снова.")
        }
    }

    @ViewBuilder
    private var statusView: some View {
        switch monitor.state {
        case .idle:
            Button("Включить караоке") { monitor.start() }
        case .running:
            EmptyView()
        case .requesting:
            ProgressView("Запрашиваем доступ к микрофону…")
        case .denied:
            VStack(alignment: .leading, spacing: 12) {
                Text("Нет доступа к микрофону. Разрешите его в настройках приложения и повторите попытку.")
                Button("Открыть настройки") {
                    guard let url = URL(string: UIApplication.openSettingsURLString) else { return }
                    UIApplication.shared.open(url)
                }
                Button("Повторить") { monitor.start() }
            }
        case .stopped(let message), .failed(let message):
            VStack(alignment: .leading, spacing: 12) {
                Text(message)
                Button("Включить снова") { monitor.start() }
            }
        }
    }
}

@MainActor
private final class KaraokeMonitor: ObservableObject {
    enum State {
        case idle
        case requesting
        case running
        case denied
        case stopped(String)
        case failed(String)
    }

    private struct AudioSessionConfiguration {
        let category: AVAudioSession.Category
        let mode: AVAudioSession.Mode
        let options: AVAudioSession.CategoryOptions
    }

    @Published private(set) var state: State = .idle
    @Published private(set) var volume: Double = 0

    private let session = AVAudioSession.sharedInstance()
    private var previousSession: AudioSessionConfiguration?
    private var engine: AVAudioEngine?
    private var voiceMixer: AVAudioMixerNode?
    private var configurationObserver: NSObjectProtocol?
    private var attempt: UUID?

    var isRunning: Bool {
        if case .running = state { return true }
        return false
    }

    func start() {
        guard attempt == nil else { return }
        guard UIApplication.shared.applicationState != .background else { return }

        volume = 0
        state = .requesting
        let currentAttempt = UUID()
        attempt = currentAttempt

        switch session.recordPermission {
        case .granted:
            startAudio(for: currentAttempt)
        case .denied:
            showPermissionDenied(for: currentAttempt)
        case .undetermined:
            session.requestRecordPermission { [weak self] granted in
                DispatchQueue.main.async {
                    guard let self = self, self.attempt == currentAttempt else { return }
                    if granted {
                        self.startAudio(for: currentAttempt)
                    } else {
                        self.showPermissionDenied(for: currentAttempt)
                    }
                }
            }
        @unknown default:
            showPermissionDenied(for: currentAttempt)
        }
    }

    func setVolume(_ value: Double) {
        guard isRunning, let voiceMixer = voiceMixer else { return }
        let clamped = min(max(value, 0), 1)
        voiceMixer.outputVolume = Float(clamped)
        volume = clamped
    }

    func stop() {
        tearDown()
        state = .idle
    }

    func stopForEvent(_ message: String) {
        guard attempt != nil else { return }
        tearDown()
        state = .stopped(message)
        UIAccessibility.post(notification: .announcement, argument: message)
    }

    private func showPermissionDenied(for currentAttempt: UUID) {
        guard attempt == currentAttempt else { return }
        tearDown()
        state = .denied
        UIAccessibility.post(notification: .announcement, argument: "Нет доступа к микрофону. Разрешите его в настройках приложения.")
    }

    private func startAudio(for currentAttempt: UUID) {
        guard attempt == currentAttempt else { return }
        guard UIApplication.shared.applicationState != .background else {
            stopForEvent("Караоке выключено при уходе из приложения.")
            return
        }

        do {
            // The newer SDK renamed this option; older Xcode releases use the same HFP flag.
            #if compiler(>=6.4)
            let bluetoothInput: AVAudioSession.CategoryOptions = .allowBluetoothHFP
            #else
            let bluetoothInput: AVAudioSession.CategoryOptions = .allowBluetooth
            #endif
            previousSession = AudioSessionConfiguration(
                category: session.category,
                mode: session.mode,
                options: session.categoryOptions
            )
            try session.setCategory(
                .playAndRecord,
                mode: .default,
                options: [.mixWithOthers, .defaultToSpeaker, bluetoothInput, .allowBluetoothA2DP]
            )
            try session.setActive(true)

            let engine = AVAudioEngine()
            self.engine = engine
            let input = engine.inputNode
            let format = input.outputFormat(forBus: 0)
            guard session.isInputAvailable, format.sampleRate > 0, format.channelCount > 0 else {
                throw MonitorError.noInput
            }

            let mixer = AVAudioMixerNode()
            mixer.outputVolume = 0
            voiceMixer = mixer
            engine.attach(mixer)
            engine.connect(input, to: mixer, format: format)
            engine.connect(mixer, to: engine.mainMixerNode, format: nil)
            engine.prepare()
            try engine.start()

            configurationObserver = NotificationCenter.default.addObserver(
                forName: .AVAudioEngineConfigurationChange, object: engine, queue: nil
            ) { [weak self] _ in
                // Return from the audio notification before stopping and releasing the engine.
                DispatchQueue.main.async { [weak self] in
                    guard let self = self, self.attempt == currentAttempt else { return }
                    self.stopForEvent("Аудиоустройство изменилось. Включите караоке снова.")
                }
            }
            state = .running
        } catch {
            tearDown()
            let message = "Не удалось включить микрофон: \(error.localizedDescription)"
            state = .failed(message)
            UIAccessibility.post(notification: .announcement, argument: message)
        }
    }

    private func tearDown() {
        // Invalidate a pending permission request before releasing any audio resources.
        attempt = nil
        if let configurationObserver = configurationObserver {
            NotificationCenter.default.removeObserver(configurationObserver)
            self.configurationObserver = nil
        }
        voiceMixer?.outputVolume = 0
        engine?.stop()
        engine?.reset()
        voiceMixer = nil
        engine = nil
        volume = 0

        guard let previousSession = previousSession else { return }
        self.previousSession = nil
        do {
            try session.setCategory(previousSession.category, mode: previousSession.mode, options: previousSession.options)
        } catch {
            NSLog("LostCloud: unable to restore audio session: %@", error.localizedDescription)
            do {
                try session.setCategory(.playback, mode: .default)
            } catch {
                NSLog("LostCloud: unable to restore playback audio session: %@", error.localizedDescription)
            }
        }
        // Keep the shared session active while the player may be playing music.
    }

    private enum MonitorError: LocalizedError {
        case noInput

        var errorDescription: String? {
            "Микрофон недоступен. Проверьте подключение аудиоустройства."
        }
    }
}
