// Standalone macOS helper. One Han character on each input line, one status
// on stdout; file names are assigned here, never received over the protocol.
import AVFAudio
import Foundation
import Darwin

private final class Capture: @unchecked Sendable {
    private let lock = NSLock()
    private let url: URL
    private var file: AVAudioFile?
    private var frames = 0
    private var done = false
    private var failed = false

    init(_ url: URL) { self.url = url }

    func append(_ audio: AVAudioBuffer) {
        lock.lock()
        defer { lock.unlock() }
        guard !done else { return }
        guard let pcm = audio as? AVAudioPCMBuffer, pcm.frameLength > 1 else {
            done = true
            return
        }
        let format = pcm.format
        frames += Int(pcm.frameLength)
        guard format.channelCount == 1, frames < Int(format.sampleRate * 5) else {
            failed = true
            done = true
            return
        }
        do {
            if file == nil {
                let settings: [String: Any] = [
                    AVFormatIDKey: kAudioFormatLinearPCM, AVSampleRateKey: format.sampleRate,
                    AVNumberOfChannelsKey: 1, AVLinearPCMBitDepthKey: 16,
                    AVLinearPCMIsBigEndianKey: false, AVLinearPCMIsFloatKey: false
                ]
                file = try AVAudioFile(forWriting: url, settings: settings,
                                       commonFormat: format.commonFormat, interleaved: format.isInterleaved)
            }
            try file?.write(from: pcm)
        } catch {
            failed = true
            done = true
        }
    }

    var finished: Bool {
        lock.lock()
        defer { lock.unlock() }
        return done
    }

    func close() -> Bool {
        lock.lock()
        defer { lock.unlock() }
        let ok = done && !failed && frames >= 800
        done = true
        file = nil
        return ok
    }
}

private func generate(_ character: String, to destination: URL,
                      voice: AVSpeechSynthesisVoice, synth: AVSpeechSynthesizer) -> Bool {
    let manager = FileManager.default
    let temporary = destination.deletingLastPathComponent().appendingPathComponent(UUID().uuidString+".wav")
    defer { try? manager.removeItem(at: temporary) }
    let utterance = AVSpeechUtterance(string: character)
    utterance.voice = voice
    utterance.rate = 0.45
    let capture = Capture(temporary)
    synth.write(utterance) { capture.append($0) }
    let end = ProcessInfo.processInfo.systemUptime + 4
    while !capture.finished && ProcessInfo.processInfo.systemUptime < end {
        RunLoop.current.run(until: Date(timeIntervalSinceNow: 0.005))
    }
    guard capture.close() else {
        synth.stopSpeaking(at: .immediate)
        return false
    }
    do {
        try manager.moveItem(at: temporary, to: destination)
        return true
    } catch { return false }
}

private func main() {
    umask(0o077)
    guard CommandLine.arguments.count == 2 else { exit(2) }
    let folder = URL(fileURLWithPath: CommandLine.arguments[1], isDirectory: true)
    var status = stat()
    guard lstat(folder.path, &status) == 0, status.st_mode & S_IFMT == S_IFDIR,
          status.st_uid == geteuid(), status.st_mode & 0o077 == 0 else { exit(2) }

    let voice = AVSpeechSynthesisVoice.speechVoices().first {
        $0.language == "zh-CN" && ($0.name.lowercased() == "tingting" ||
                                     $0.identifier.lowercased().hasSuffix(".tingting"))
    }
    var synth = AVSpeechSynthesizer()
    var index = 0
    while let text = readLine() {
        let success = autoreleasepool { () -> Bool in
            guard let voice, text.unicodeScalars.count == 1,
                  text.unicodeScalars.first?.properties.isIdeographic == true else { return false }
            let url = folder.appendingPathComponent("\(index).wav")
            if generate(text, to: url, voice: voice, synth: synth) { return true }
            synth = AVSpeechSynthesizer()
            return false
        }
        print(success ? "ok" : "fail", index)
        fflush(stdout)
        index += 1
    }
}

main()
