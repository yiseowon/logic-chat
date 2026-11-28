import Foundation

struct CompositionResponse {
    let text: String
    let melody: MIDIMelody?
    let hasInvalidMelody: Bool

    init(_ raw: String, complete: Bool = false) {
        let marker = "```midi"
        guard let opening = raw.range(of: marker, options: .caseInsensitive) else {
            var visible = raw
            if !complete, let index = visible.lastIndex(of: "\n") {
                let tail = visible[visible.index(after: index)...].trimmingCharacters(in: .whitespaces)
                if !tail.isEmpty && marker.hasPrefix(tail.lowercased()) {
                    visible = String(visible[..<index])
                }
            } else if !complete && marker.hasPrefix(visible.lowercased()) {
                visible = ""
            }
            text = visible.trimmingCharacters(in: .whitespacesAndNewlines)
            melody = nil
            hasInvalidMelody = false
            return
        }

        text = raw[..<opening.lowerBound].trimmingCharacters(in: .whitespacesAndNewlines)
        let payload = raw[opening.upperBound...]
        if complete, let closing = payload.range(of: "```") {
            let json = payload[..<closing.lowerBound].trimmingCharacters(in: .whitespacesAndNewlines)
            melody = try? JSONDecoder().decode(MIDIMelody.self, from: Data(json.utf8))
        } else {
            melody = nil
        }
        hasInvalidMelody = complete && melody == nil
    }

    static let instructions = """
    You are a short-form songwriting assistant inside a narrow macOS chat next to Logic Pro.
    Reply conversationally in the user's language. No coding, web search, tools, filesystem access, or project edits.
    When the user asks to create or vary a melody or loop, compose original MIDI notes yourself.
    Give at most a short sentence about the clip, followed by exactly one fenced ```midi block.
    Put JSON only in the block, then close it with ```. The app hides the block and gives the user the generated MIDI.
    The JSON object is {"title":"A short clip name","bpm":78,"bars":8,"notes":[{"pitch":64,"start":0.5,"duration":0.5,"velocity":82}]}.
    Write the full phrase. Each note uses MIDI pitch 0–127 and velocity 1–127. Start and duration are in quarter-note beats.
    Use 4/4. Notes start at or after beat 0 and end at or before bars × 4. Bars must be an integer from 1 to 32, BPM 35 to 240.
    For a default lo-fi eight-bar lead, use A minor at 78 BPM, a recurring motif with some variations, gentle velocities,
    a clear cadence, and rests. Follow the user's musical constraints and use prior turns for edits and variations.
    Keep the melody playable. For general chat or music questions, respond in normal text without a MIDI block.
    """
}
