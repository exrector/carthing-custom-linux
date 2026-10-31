import AVFoundation
import COpus
import Darwin
import Foundation
import ProtocolCore
import TransportCore

private func readUInt64BE(_ data: Data, at offset: Int) -> UInt64? {
    guard offset >= 0, data.count >= offset + 8 else { return nil }
    return data[offset..<(offset + 8)].reduce(0) { ($0 << 8) | UInt64($1) }
}

private func readUInt32BE(_ data: Data, at offset: Int) -> UInt32? {
    guard offset >= 0, data.count >= offset + 4 else { return nil }
    return data[offset..<(offset + 4)].reduce(0) { ($0 << 8) | UInt32($1) }
}

private final class OpusDecoder {
    private var decoder: OpaquePointer?

    init?() {
        var error: Int32 = OPUS_OK
        decoder = opus_decoder_create(16_000, 1, &error)
        guard decoder != nil, error == OPUS_OK else {
            if let decoder { opus_decoder_destroy(decoder) }
            return nil
        }
    }

    deinit {
        if let decoder { opus_decoder_destroy(decoder) }
    }

    func decode(_ packet: Data) -> [Int16]? {
        guard let decoder, !packet.isEmpty else { return nil }
        var pcm = [Int16](repeating: 0, count: 960)
        let count: Int32 = packet.withUnsafeBytes { raw in
            guard let bytes = raw.bindMemory(to: UInt8.self).baseAddress else {
                return Int32(OPUS_BAD_ARG)
            }
            return opus_decode(decoder, bytes, Int32(packet.count), &pcm, Int32(pcm.count), 0)
        }
        guard count > 0 else {
            fputs("carthing-bt-audiocap: opus decode error=\(count)\n", stderr)
            return nil
        }
        pcm.removeSubrange(Int(count)..<pcm.count)
        return pcm
    }
}

private final class AudioCapture {
    private let transport = TransportCore()
    private let output = FileHandle.standardOutput
    private var engine: AVAudioEngine?
    private var mixer: AVAudioMixerNode?
    private var player: AVAudioPlayerNode?
    private var connected = false
    private var streaming = false
    private var shuttingDown = false
    private var frameCount = 0
    private var lastReport = Date()
    private var scanRetry: Timer?
    private var startupScanRetry: Timer?
    private var reconnect: DispatchWorkItem?
    private var signals: [DispatchSourceSignal] = []
    private var opus = OpusDecoder()

    init() {
        transport.onEvent = { [weak self] event in self?.handle(event) }
    }

    func start() {
        setvbuf(stderr, nil, _IONBF, 0)
        var sampleRate = Int32(16_000).littleEndian
        output.write(Data(bytes: &sampleRate, count: 4))
        startPlaybackEngine()
        installSignals()
        installCommandReader()
        Timer.scheduledTimer(withTimeInterval: 3600, repeats: true) { _ in }
        startupScanRetry = Timer.scheduledTimer(withTimeInterval: 1, repeats: true) { [weak self] timer in
            guard let self, !self.connected else {
                timer.invalidate()
                return
            }
            self.transport.startScan()
        }
        startupScanRetry?.fire()
        fputs("carthing-bt-audiocap: ready sample_rate=16000 source=bluetooth_ctsp codecs=pcm16,ima_adpcm,opus\n", stderr)
    }

    private func startPlaybackEngine() {
        let engine = AVAudioEngine()
        let mixer = engine.mainMixerNode
        engine.connect(mixer, to: engine.outputNode, format: nil)
        do {
            try engine.start()
            self.engine = engine
            self.mixer = mixer
        } catch {
            fputs("carthing-bt-audiocap: playback engine error: \(error)\n", stderr)
        }
    }

    private func installSignals() {
        for sig in [SIGTERM, SIGINT] {
            signal(sig, SIG_IGN)
            let source = DispatchSource.makeSignalSource(signal: sig, queue: .main)
            source.setEventHandler { [weak self] in self?.shutdown() }
            source.resume()
            signals.append(source)
        }
    }

    private func shutdown() {
        guard !shuttingDown else { return }
        shuttingDown = true
        scanRetry?.invalidate()
        reconnect?.cancel()
        stopMic()
        transport.stopScan()
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.25) { [weak self] in
            self?.transport.disconnect()
        }
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.8) { exit(0) }
    }

    private func handle(_ event: TransportEvent) {
        switch event {
        case .phaseChanged(let phase):
            fputs("carthing-bt-audiocap: phase=\(phase.rawValue)\n", stderr)
            if phase == .idle, !connected, !shuttingDown {
                transport.startScan()
            } else if phase == .scanning {
                startupScanRetry?.invalidate()
                startupScanRetry = nil
                scheduleScanRetry()
            } else if phase == .failed, !shuttingDown {
                connected = false
                transport.disconnect()
                scheduleReconnect()
            }
        case .discovered(let peripheral):
            guard !connected, !shuttingDown else { return }
            connected = true
            startupScanRetry?.invalidate()
            startupScanRetry = nil
        scanRetry?.invalidate()
        startupScanRetry?.invalidate()
            scanRetry = nil
            reconnect?.cancel()
            reconnect = nil
            fputs("carthing-bt-audiocap: discovered name=\"\(peripheral.name)\" rssi=\(peripheral.rssi)\n", stderr)
            transport.stopScan()
            transport.connect(peripheralID: peripheral.id)
        case .bootstrap(let version, let endpoint, let psm, _):
            fputs("carthing-bt-audiocap: bootstrap version=\(version.map(String.init) ?? "?") endpoint=\(endpoint ?? "?") psm=\(psm.map(String.init) ?? "?")\n", stderr)
            transport.setClientEnabled(true)
        case .l2capOpened(let psm):
            opus = OpusDecoder()
            fputs("carthing-bt-audiocap: l2cap_open psm=\(psm)\n", stderr)
            transport.send(CTSPFrame(type: .hello, payload: Data("\(Date().timeIntervalSince1970)".utf8)))
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.5) { [weak self] in
                guard self?.shuttingDown == false else { return }
                fputs("carthing-bt-audiocap: command=start_mic\n", stderr)
                self?.transport.send(CTSPFrame(type: .command, payload: Data("start_mic".utf8)))
            }
        case .l2capClosed:
            streaming = false
            connected = false
            fputs("carthing-bt-audiocap: l2cap_closed\n", stderr)
            if !shuttingDown {
                transport.disconnect()
                scheduleReconnect()
            }
        case .frame(let frame):
            handle(frame)
        case .status(let data):
            applyStatus(data)
        case .error(let message):
            fputs("carthing-bt-audiocap: error=\(message)\n", stderr)
        case .log(let message):
            fputs("carthing-bt-audiocap: \(message)\n", stderr)
        case .bytesIn, .bytesOut:
            break
        }
    }

    private func handle(_ frame: CTSPFrame) {
        switch frame.type {
        case .audioPCM16:
            writePCM(audioPayload(frame))
            reportFrame()
        case .audioIMAADPCM:
            writeADPCM(audioPayload(frame), rate16K: frame.flags & CTSPFrame.Flag.audioRate16K != 0)
            reportFrame()
        case .audioOpus:
            writeOpus(audioPayload(frame))
            reportFrame()
        case .status:
            applyStatus(frame.payload)
        case .error:
            let text = String(data: frame.payload, encoding: .utf8) ?? "\(frame.payload.count) bytes"
            fputs("carthing-bt-audiocap: device_error=\(text)\n", stderr)
        default:
            break
        }
    }

    private func audioPayload(_ frame: CTSPFrame) -> Data {
        guard frame.flags & CTSPFrame.Flag.audioTiming != 0,
              frame.payload.count >= 20,
              readUInt64BE(frame.payload, at: 0) != nil,
              readUInt64BE(frame.payload, at: 8) != nil,
              readUInt32BE(frame.payload, at: 16) != nil else {
            return frame.payload
        }
        return Data(frame.payload.dropFirst(20))
    }

    private func writePCM(_ data: Data) {
        guard data.count >= 2 else { return }
        var samples = [Float]()
        samples.reserveCapacity(data.count / 2)
        for offset in stride(from: 0, to: data.count - 1, by: 2) {
            let raw = UInt16(data[offset]) | (UInt16(data[offset + 1]) << 8)
            samples.append(Float(Int16(bitPattern: raw)) / 32768.0)
        }
        write(samples)
    }

    private func writeOpus(_ packet: Data) {
        guard let decoded = opus?.decode(packet) else { return }
        write(decoded.map { Float($0) / 32768.0 })
    }

    private func writeADPCM(_ data: Data, rate16K: Bool) {
        guard data.count >= 4 else { return }
        var predictor = Int(Int16(bitPattern: UInt16(data[0]) | (UInt16(data[1]) << 8)))
        var index = max(0, min(88, Int(data[2])))
        var samples = [Float]()
        let copies = rate16K ? 1 : 2
        for byte in data.dropFirst(4) {
            for code in [Int(byte & 0x0f), Int(byte >> 4)] {
                let step = Self.stepTable[index]
                var delta = step >> 3
                if code & 4 != 0 { delta += step }
                if code & 2 != 0 { delta += step >> 1 }
                if code & 1 != 0 { delta += step >> 2 }
                predictor += code & 8 != 0 ? -delta : delta
                predictor = max(-32768, min(32767, predictor))
                index = max(0, min(88, index + Self.indexTable[code]))
                for _ in 0..<copies { samples.append(Float(predictor) / 32768.0) }
            }
        }
        write(samples)
    }

    private func write(_ samples: [Float]) {
        guard !samples.isEmpty else { return }
        output.write(Data(bytes: samples, count: samples.count * MemoryLayout<Float>.size))
    }

    private func reportFrame() {
        frameCount += 1
        let now = Date()
        if now.timeIntervalSince(lastReport) >= 30 {
            lastReport = now
            fputs("carthing-bt-audiocap: audio_frames=\(frameCount)\n", stderr)
        }
    }

    private func applyStatus(_ data: Data) {
        let text = String(data: data, encoding: .utf8) ?? ""
        let active = text.contains("streaming_mic") && !text.contains("[]")
        if active != streaming {
            streaming = active
            fputs("carthing-bt-audiocap: streaming_mic=\(active ? "on" : "off")\n", stderr)
        }
    }

    private func scheduleScanRetry() {
        guard scanRetry == nil else { return }
        scanRetry = Timer.scheduledTimer(withTimeInterval: 8, repeats: true) { [weak self] _ in
            guard let self, !self.connected, !self.shuttingDown else { return }
            self.transport.stopScan()
            self.transport.startScan()
        }
    }

    private func scheduleReconnect() {
        guard reconnect == nil, !shuttingDown else { return }
        let work = DispatchWorkItem { [weak self] in
            self?.reconnect = nil
            guard let self, !self.connected, !self.shuttingDown else { return }
            self.transport.startScan()
        }
        reconnect = work
        DispatchQueue.main.asyncAfter(deadline: .now() + 1, execute: work)
    }

    private func installCommandReader() {
        let input = FileHandle.standardInput
        NotificationCenter.default.addObserver(forName: .NSFileHandleDataAvailable, object: input, queue: .main) { [weak self] _ in
            let data = input.availableData
            guard !data.isEmpty, let line = String(data: data, encoding: .utf8) else {
                self?.shutdown()
                return
            }
            self?.handleCommand(line.trimmingCharacters(in: .whitespacesAndNewlines))
            input.waitForDataInBackgroundAndNotify()
        }
        input.waitForDataInBackgroundAndNotify()
    }

    private func handleCommand(_ command: String) {
        if command == "stop" {
            player?.stop()
        } else if command.hasPrefix("play ") {
            play(String(command.dropFirst(5)))
        }
    }

    private func play(_ path: String) {
        guard let engine, let mixer else { return }
        do {
            let file = try AVAudioFile(forReading: URL(fileURLWithPath: path))
            if let player { player.stop(); engine.detach(player) }
            let node = AVAudioPlayerNode()
            engine.attach(node)
            engine.connect(node, to: mixer, format: file.processingFormat)
            node.scheduleFile(file, at: nil, completionCallbackType: .dataPlayedBack) { _ in
                fputs("carthing-bt-audiocap: done\n", stderr)
            }
            node.play()
            player = node
        } catch {
            fputs("carthing-bt-audiocap: cannot play \(path): \(error)\n", stderr)
        }
    }

    private func stopMic() {
        if streaming {
            transport.send(CTSPFrame(type: .command, payload: Data("stop_mic".utf8)))
        }
    }

    private static let indexTable = [-1, -1, -1, -1, 2, 4, 6, 8, -1, -1, -1, -1, 2, 4, 6, 8]
    private static let stepTable = [
        7, 8, 9, 10, 11, 12, 13, 14, 16, 17, 19, 21, 23, 25, 28, 31,
        34, 37, 41, 45, 50, 55, 60, 66, 73, 80, 88, 97, 107, 118, 130,
        143, 157, 173, 190, 209, 230, 253, 279, 307, 337, 371, 408, 449,
        494, 544, 598, 658, 724, 796, 876, 963, 1060, 1166, 1282, 1411,
        1552, 1707, 1878, 2066, 2272, 2499, 2749, 3024, 3327, 3660, 4026,
        4428, 4871, 5358, 5894, 6484, 7132, 7845, 8630, 9493, 10442,
        11487, 12635, 13899, 15289, 16818, 18500, 20350, 22385, 24623,
        27086, 29794, 32767,
    ]
}

private let capture = AudioCapture()
capture.start()
RunLoop.main.run()
