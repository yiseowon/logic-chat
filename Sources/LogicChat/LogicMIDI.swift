import Foundation

struct MIDINote: Codable, Equatable, Sendable {
    let pitch: Int
    let start: Double
    let duration: Double
    let velocity: Int
}

struct MIDIMelody: Codable, Equatable, Sendable {
    let title: String
    let bpm: Int
    let bars: Int
    let notes: [MIDINote]
}

enum LogicMIDI {
    enum EncodingError: LocalizedError {
        case invalidMelody
        case invalidNote(Int)

        var errorDescription: String? {
            switch self {
            case .invalidMelody: "MIDI로 만들 수 있는 마디 수, 템포 또는 음표 수를 확인해 주세요."
            case .invalidNote(let index): "\(index)번째 음표의 높이, 강도 또는 길이가 범위를 벗어났어요."
            }
        }
    }

    private struct Event {
        let tick: Int
        let status: UInt8
        let pitch: UInt8
        let velocity: UInt8
    }

    private static let ticksPerBeat = 480
    private static let beatsPerBar = 4
    private static let maximumDelta = 0x0FFF_FFFF

    static func data(for melody: MIDIMelody, includeTempo: Bool = true) throws -> Data {
        let title = Data(melody.title.utf8)
        guard (1...(maximumDelta / (ticksPerBeat * beatsPerBar))).contains(melody.bars),
              (4...60_000_000).contains(melody.bpm),
              !melody.notes.isEmpty, title.count <= maximumDelta else {
            throw EncodingError.invalidMelody
        }

        let beats = Double(melody.bars * beatsPerBar)
        let endTick = Int(beats) * ticksPerBeat
        var events: [Event] = []
        for (index, note) in melody.notes.enumerated() {
            let end = note.start + note.duration
            guard (0...127).contains(note.pitch), (1...127).contains(note.velocity),
                  (0..<beats).contains(note.start), note.duration > 0, end <= beats + 1e-9 else {
                throw EncodingError.invalidNote(index + 1)
            }

            let startTick = min(tick(for: note.start), endTick - 1)
            let releaseTick = min(max(tick(for: end), startTick + 1), endTick)
            let pitch = UInt8(note.pitch)
            events.append(Event(tick: startTick, status: 0x90, pitch: pitch, velocity: UInt8(note.velocity)))
            events.append(Event(tick: releaseTick, status: 0x80, pitch: pitch, velocity: 0))
        }
        events.sort { left, right in
            // Release a held note before retriggering that pitch at the same tick.
            (left.tick, left.status, left.pitch) < (right.tick, right.status, right.pitch)
        }

        var track = Data([0, 0xFF, 0x03])
        appendVariableLength(title.count, to: &track)
        track.append(title)
        if includeTempo {
            let tempo = Int((60_000_000.0 / Double(melody.bpm)).rounded())
            track.append(contentsOf: [0, 0xFF, 0x51, 3,
                                      UInt8(truncatingIfNeeded: tempo >> 16),
                                      UInt8(truncatingIfNeeded: tempo >> 8),
                                      UInt8(truncatingIfNeeded: tempo)])
        }

        var previousTick = 0
        for event in events {
            appendVariableLength(event.tick - previousTick, to: &track)
            track.append(contentsOf: [event.status, event.pitch, event.velocity])
            previousTick = event.tick
        }
        appendVariableLength(endTick - previousTick, to: &track)
        track.append(contentsOf: [0xFF, 0x2F, 0])

        guard var trackLength = UInt32(exactly: track.count)?.bigEndian else {
            throw EncodingError.invalidMelody
        }
        var file = Data("MThd".utf8)
        file.append(contentsOf: [0, 0, 0, 6, 0, 0, 0, 1,
                                 UInt8(ticksPerBeat >> 8), UInt8(truncatingIfNeeded: ticksPerBeat)])
        file.append(contentsOf: "MTrk".utf8)
        withUnsafeBytes(of: &trackLength) { file.append(contentsOf: $0) }
        file.append(track)
        return file
    }

    static func temporaryFile(for melody: MIDIMelody, includeTempo: Bool = false) throws -> URL {
        // The version sent to an existing project carries note timing without a tempo event.
        let contents = try data(for: melody, includeTempo: includeTempo)
        let folder = FileManager.default.temporaryDirectory
            .appendingPathComponent("Harmony Logic Chat", isDirectory: true)
            .appendingPathComponent(UUID().uuidString, isDirectory: true)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)

        let disallowed = CharacterSet(charactersIn: "/\\:\"<>|?*").union(.controlCharacters)
        let name = melody.title.components(separatedBy: disallowed).joined(separator: "-")
            .trimmingCharacters(in: .whitespacesAndNewlines.union(CharacterSet(charactersIn: ".")))
        let shortened = String(decoding: name.utf8.prefix(180), as: UTF8.self)
        let url = folder.appendingPathComponent(shortened.isEmpty ? "Harmony Melody" : shortened)
            .appendingPathExtension("mid")
        try contents.write(to: url, options: .atomic)
        return url
    }

    static func dragProvider(for url: URL) -> NSItemProvider {
        NSItemProvider(object: url as NSURL)
    }

    private static func tick(for beat: Double) -> Int {
        Int((beat * Double(ticksPerBeat)).rounded())
    }

    private static func appendVariableLength(_ value: Int, to data: inout Data) {
        var remaining = value
        var bytes = [UInt8(remaining & 0x7F)]
        remaining >>= 7
        while remaining > 0 {
            bytes.append(UInt8(remaining & 0x7F) | 0x80)
            remaining >>= 7
        }
        data.append(contentsOf: bytes.reversed())
    }
}
