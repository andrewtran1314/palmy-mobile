import Foundation

struct RealtimeSpeechTake {
    private var parts: [TimeInterval: String] = [:]
    private(set) var partial = ""
    private(set) var final = ""

    mutating func apply(_ result: DeepgramMeetingStream.Parsed) {
        guard result.start.isFinite else { return }
        if result.isFinal {
            parts[result.start] = result.transcript
            final = parts.keys.sorted().compactMap { parts[$0] }.joined(separator: " ")
            partial = ""
        } else {
            partial = result.transcript
        }
    }

    func preferredOverLocal(drainIsComplete: Bool, localHasText: Bool) -> Bool {
        (drainIsComplete && !final.isEmpty) || (!localHasText && (!final.isEmpty || !partial.isEmpty))
    }

    static func pcm16(_ samples: [Float]) -> Data {
        samples.map { sample -> Int16 in
            guard sample.isFinite else { return 0 }
            return Int16((max(-1, min(1, sample)) * 32_767).rounded()).littleEndian
        }.withUnsafeBytes { Data($0) }
    }
}
