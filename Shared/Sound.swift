import Foundation

enum Sound {
    static let gainRange: ClosedRange<Float> = 0...4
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
