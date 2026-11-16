import Foundation

enum VoiceAudioPreparation {
    private struct PCM {
        let rate: Int
        let header: Int
        let payload: Int
        let bytes: Int
        var frames: Int { bytes / 2 }
    }
    private static func pcm(_ wav: Data) -> PCM? {
        guard wav.count >= 44, wav.starts(with: Data("RIFF".utf8)), wav.dropFirst(8).starts(with: Data("WAVE".utf8)) else { return nil }
        func u16(_ n: Int) -> Int { Int(wav[n]) | Int(wav[n + 1]) << 8 }
        func u32(_ n: Int) -> Int { Int(wav[n]) | Int(wav[n + 1]) << 8 | Int(wav[n + 2]) << 16 | Int(wav[n + 3]) << 24 }
        var offset = 12, rate = 0, valid = false
        while offset + 8 <= wav.count {
            let size = u32(offset + 4)
            guard size <= wav.count - offset - 8 else { return nil }
            let name = wav.subdata(in: offset..<offset + 4)
            if name == Data("fmt ".utf8), size >= 16 {
                valid = u16(offset + 8) == 1 && u16(offset + 10) == 1 && u16(offset + 22) == 16
                rate = u32(offset + 12)
            }
            if name == Data("data".utf8) {
                guard valid, (8000...48000).contains(rate), size >= 2, size % 2 == 0 else { return nil }
                return PCM(rate: rate, header: offset, payload: offset + 8, bytes: size)
            }
            offset += 8 + size + size % 2
        }
        return nil
    }
    private static func sample(_ wav: Data, _ offset: Int) -> Int {
        Int(Int16(bitPattern: UInt16(wav[offset]) | UInt16(wav[offset + 1]) << 8))
    }

    static func forTranscription(_ wav: Data) -> Data { boostQuietSpeech(trimDigitalSilence(wav)) }

    /// Apply bounded gain to actual PCM samples, not just the displayed waveform.
    /// Twenty-millisecond windows preserve quiet syllables beside louder speech.
    /// Leave silence/dither and normal-volume frames intact; never add clipping.
    static func boostQuietSpeech(_ wav: Data) -> Data {
        guard let pcm = pcm(wav) else { return wav }
        var result = wav
        let window = max(1, pcm.rate / 50)
        var previousGain: Double?
        for first in stride(from: 0, to: pcm.frames, by: window) {
            let end = min(pcm.frames, first + window)
            var energy = 0.0, peak = 0
            for index in first..<end {
                let value = sample(wav, pcm.payload + index * 2)
                energy += Double(value) * Double(value); peak = max(peak, abs(value))
            }
            let rms = sqrt(energy / Double(end - first))
            guard peak > 8, rms > 4 else { continue }
            let ceiling = max(1, 30000 / Double(peak))
            let desired = max(1, min(32, 3276 / rms, ceiling))
            if desired <= 1 { previousGain = 1; continue }
            let start = previousGain ?? desired
            let gain = desired < start ? desired : start + (desired - start) * 0.35
            previousGain = gain
            for index in first..<end {
                let mix = Double(index - first + 1) / Double(end - first)
                let applied = min(ceiling, start + (gain - start) * mix)
                let value = Int16(clamping: Int((Double(sample(wav, pcm.payload + index * 2)) * applied).rounded()))
                let bits = UInt16(bitPattern: value), offset = pcm.payload + index * 2
                result[offset] = UInt8(bits & 255); result[offset + 1] = UInt8(bits >> 8)
            }
        }
        return result
    }

    /// Trim near-digital silence only; retain 300ms around original speech.
    static func trimDigitalSilence(_ wav: Data) -> Data {
        guard let pcm = pcm(wav) else { return wav }
        func audible(_ frame: Int) -> Bool { abs(sample(wav, pcm.payload + frame * 2)) > 2 }
        var first = 0, last = pcm.frames - 1
        while first < pcm.frames && !audible(first) { first += 1 }
        guard first < pcm.frames else { return wav }
        while last > first && !audible(last) { last -= 1 }
        let padding = pcm.rate * 3 / 10
        let start = max(0, first - padding), end = min(pcm.frames, last + 1 + padding)
        guard pcm.frames - (end - start) >= pcm.rate / 2 else { return wav }
        var result = wav
        result.replaceSubrange(pcm.payload..<pcm.payload + pcm.bytes, with: wav[pcm.payload + start * 2..<pcm.payload + end * 2])
        func write(_ value: Int, at index: Int) {
            let number = UInt32(value)
            for shift in 0..<4 { result[index + shift] = UInt8((number >> (shift * 8)) & 255) }
        }
        write((end - start) * 2, at: pcm.header + 4); write(result.count - 8, at: 4)
        return result
    }
}
