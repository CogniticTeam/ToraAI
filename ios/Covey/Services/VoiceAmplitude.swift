import Foundation

enum VoiceAmplitude {
    static func normalized(decibels: Double) -> Double {
        guard decibels.isFinite else { return 0 }
        // Show soft speech down to -78dB while keeping digital silence flat.
        return pow(min(1, max(0, (decibels + 78) / 68)), 1.15)
    }
}
