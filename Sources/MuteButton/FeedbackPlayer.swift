import AVFoundation
import CoreAudio
import Foundation

/// Plays bundled confirmation sounds on the system default output (the earphones). Never routed to a mic.
final class FeedbackPlayer {
    enum Sound: String, CaseIterable {
        case muteOn = "mute_on"
        case muteOff = "mute_off"
        case error = "error"
    }

    private static let volumeKey = "feedbackVolume"
    private var players: [Sound: AVAudioPlayer] = [:]

    var volume: Float {
        get { UserDefaults.standard.object(forKey: Self.volumeKey) as? Float ?? 0.8 }
        set { UserDefaults.standard.set(newValue, forKey: Self.volumeKey) }
    }

    init() {
        for sound in Sound.allCases {
            guard let url = Bundle.main.url(forResource: sound.rawValue, withExtension: "aiff") else {
                EventLog.shared.write("sound missing \(sound.rawValue)")
                continue
            }
            let player = try? AVAudioPlayer(contentsOf: url)
            player?.prepareToPlay()
            players[sound] = player
        }
    }

    func play(_ sound: Sound) {
        // Drop any sound still playing so the latest result is the only one heard.
        for player in players.values where player.isPlaying {
            player.stop()
        }
        guard let player = players[sound] else { return }
        player.currentTime = 0
        player.volume = volume
        player.play()
    }
}

/// Watches the system default output device so the menu can show when earphones are no longer the output.
final class AudioOutputMonitor {
    var onChange: (() -> Void)?
    private var address = AudioObjectPropertyAddress(
        mSelector: kAudioHardwarePropertyDefaultOutputDevice,
        mScope: kAudioObjectPropertyScopeGlobal,
        mElement: kAudioObjectPropertyElementMain
    )
    private var listener: AudioObjectPropertyListenerBlock?

    func start() {
        let block: AudioObjectPropertyListenerBlock = { [weak self] _, _ in
            self?.onChange?()
        }
        listener = block
        AudioObjectAddPropertyListenerBlock(AudioObjectID(kAudioObjectSystemObject), &address, .main, block)
    }

    var currentDeviceName: String {
        var deviceID = AudioDeviceID(0)
        var size = UInt32(MemoryLayout<AudioDeviceID>.size)
        guard AudioObjectGetPropertyData(AudioObjectID(kAudioObjectSystemObject), &address, 0, nil, &size, &deviceID) == noErr else {
            return "不明"
        }
        var nameAddress = AudioObjectPropertyAddress(
            mSelector: kAudioObjectPropertyName,
            mScope: kAudioObjectPropertyScopeGlobal,
            mElement: kAudioObjectPropertyElementMain
        )
        var name: Unmanaged<CFString>?
        size = UInt32(MemoryLayout<Unmanaged<CFString>?>.size)
        guard AudioObjectGetPropertyData(deviceID, &nameAddress, 0, nil, &size, &name) == noErr, let name else {
            return "不明"
        }
        return name.takeRetainedValue() as String
    }
}
