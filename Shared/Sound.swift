import Foundation

enum Sound {
    static let gainDB: ClosedRange<Float> = -24...36
    static let voiceDB: Float = 26
    static let gainRange: ClosedRange<Float> = 0...amplitude(gainDB.upperBound)

    static func amplitude(_ decibels: Float) -> Float { pow(10, decibels / 20) }

    static func previousGain(_ linear: Float?) -> Float {
        guard let linear else { return 0 }
        if linear == 0 { return voiceDB }
        return min(gainDB.upperBound, max(gainDB.lowerBound, (20 * log10(linear)).rounded()))
    }

    static func gainText(_ db: Float) -> String {
        db == 0 ? "0 dB" : String(format: "%+.0f dB", db)
    }

    static let rate = 48_000.0

    static func peak(_ pcm: Data) -> Double {
        pcm.withUnsafeBytes { raw in
            var peak: Float = 0
            for sample in raw.bindMemory(to: Int16.self) {
                peak = max(peak, abs(Float(sample)) / 32768)
            }
            return Double(sqrt(peak))
        }
    }
}

enum MicrophoneRate: Int, CaseIterable, Codable, Identifiable {
    case studio = 48000
    case standard = 44100

    var id: Self { self }
    var label: String { self == .studio ? "48,000 Hz" : "44,100 Hz" }
    var hz: Double { Double(rawValue) }
}
