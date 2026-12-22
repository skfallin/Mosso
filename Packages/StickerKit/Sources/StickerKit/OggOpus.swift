import AVFoundation

/// Encodes 48 kHz mono samples to Ogg Opus. AVAudioFile can't write Ogg, so pages are muxed by hand.
public enum OggOpus {
    public static let sampleRate = 48000.0
    static let frameSize = 960

    public static func encode(_ samples: [Float], bitRate: Int = 32000) throws -> Data {
        guard !samples.isEmpty else { throw StickerError("L'audio è vuoto.") }
        let inFormat = AVAudioFormat(standardFormatWithSampleRate: sampleRate, channels: 1)!
        var asbd = AudioStreamBasicDescription(
            mSampleRate: sampleRate, mFormatID: kAudioFormatOpus, mFormatFlags: 0, mBytesPerPacket: 0,
            mFramesPerPacket: UInt32(frameSize), mBytesPerFrame: 0, mChannelsPerFrame: 1, mBitsPerChannel: 0, mReserved: 0)
        guard let outFormat = AVAudioFormat(streamDescription: &asbd),
              let converter = AVAudioConverter(from: inFormat, to: outFormat)
        else { throw StickerError("Codifica Opus non disponibile su questo dispositivo.") }
        converter.bitRate = bitRate
        let preSkip = Int(converter.primeInfo.leadingFrames)

        // Trailing silence makes sure the encoder flushes every real sample.
        let padded = samples + [Float](repeating: 0, count: preSkip + frameSize)
        let input = AVAudioPCMBuffer(pcmFormat: inFormat, frameCapacity: AVAudioFrameCount(padded.count))!
        input.frameLength = input.frameCapacity
        padded.withUnsafeBufferPointer { input.floatChannelData![0].update(from: $0.baseAddress!, count: padded.count) }

        var packets: [Data] = []
        var fed = false
        while true {
            let out = AVAudioCompressedBuffer(format: outFormat, packetCapacity: 64, maximumPacketSize: max(converter.maximumOutputPacketSize, 1500))
            var error: NSError?
            let status = converter.convert(to: out, error: &error) { _, inputStatus in
                if fed { inputStatus.pointee = .endOfStream; return nil }
                fed = true
                inputStatus.pointee = .haveData
                return input
            }
            if status == .error { throw error ?? StickerError("Codifica Opus non riuscita.") }
            if let descriptions = out.packetDescriptions {
                for i in 0..<Int(out.packetCount) {
                    let d = descriptions[i]
                    packets.append(Data(bytes: out.data + Int(d.mStartOffset), count: Int(d.mDataByteSize)))
                }
            }
            if status == .endOfStream || out.packetCount == 0 { break }
        }
        guard packets.count * frameSize >= preSkip + samples.count else { throw StickerError("Codifica Opus incompleta.") }
        return fitted(packets: packets, preSkip: preSkip, sampleCount: samples.count, serial: .random(in: 1...UInt32.max))
    }

    /// The same sound within WhatsApp's limit, without re-encoding. Only reads files written by `mux`; anything else comes back as it is.
    public static func repaired(_ data: Data) -> Data {
        let b = [UInt8](data)
        func le(_ at: Int, _ count: Int) -> UInt64 { (0..<count).reduce(0) { $0 | UInt64(b[at + $1]) << (8 * $1) } }
        var packets: [Data] = []
        var granule: UInt64 = 0
        var i = 0
        while i < b.count {
            guard i + 27 <= b.count, b[i..<i + 4].elementsEqual("OggS".utf8), i + 27 + Int(b[i + 26]) <= b.count else { return data }
            granule = le(i + 6, 8)
            var at = i + 27 + Int(b[i + 26])
            var length = 0
            for lace in b[(i + 27)..<at] {
                length += Int(lace)
                guard lace < 255 else { continue }
                guard at + length <= b.count else { return data }
                packets.append(Data(b[at..<at + length]))
                at += length
                length = 0
            }
            guard length == 0 else { return data }
            i = at
        }
        guard packets.count > 2, packets[0].count == 19, packets[0].starts(with: "OpusHead".utf8), granule < UInt32.max else { return data }
        let preSkip = Int(packets[0][10]) | Int(packets[0][11]) << 8
        guard Int(granule) > preSkip else { return data }
        return fitted(packets: Array(packets.dropFirst(2)), preSkip: preSkip, sampleCount: Int(granule) - preSkip, serial: UInt32(le(14, 4)))
    }

    private static func fitted(packets: [Data], preSkip: Int, sampleCount: Int, serial: UInt32) -> Data {
        let total = preSkip + min(sampleCount, Int(Limits.maxSoundDuration * sampleRate))
        return mux(packets: Array(packets.prefix((total + frameSize - 1) / frameSize)), total: total, preSkip: preSkip, serial: serial)
    }

    /// `total` is the decoded length in samples, encoder delay (`preSkip`) included.
    static func mux(packets: [Data], total: Int, preSkip: Int, serial: UInt32) -> Data {
        var head = Data("OpusHead".utf8)
        head.append(1)                       // version
        head.append(1)                       // channels
        head.appendLE(UInt16(preSkip))
        head.appendLE(UInt32(sampleRate))
        head.appendLE(UInt16(0))             // output gain
        head.append(0)                       // mapping family

        let vendor = Data("Mosso".utf8)
        var tags = Data("OpusTags".utf8)
        tags.appendLE(UInt32(vendor.count))
        tags.append(vendor)
        tags.appendLE(UInt32(0))

        var out = Data()
        var sequence: UInt32 = 0
        func page(_ body: [Data], granule: UInt64, flags: UInt8) {
            out.append(oggPage(body, granule: granule, flags: flags, serial: serial, sequence: sequence))
            sequence += 1
        }
        page([head], granule: 0, flags: 0x02)
        page([tags], granule: 0, flags: 0)

        var index = 0
        while index < packets.count {
            var body: [Data] = []
            var segments = 0
            while index < packets.count, body.count < 50 {
                let needed = packets[index].count / 255 + 1
                if segments + needed > 255 { break }
                segments += needed
                body.append(packets[index])
                index += 1
            }
            let last = index == packets.count
            // Granule counts decoded samples including pre-skip; the last page trims the encoder padding.
            let granule = last ? UInt64(total) : UInt64(index * frameSize)
            page(body, granule: granule, flags: last ? 0x04 : 0)
        }
        return out
    }

    static func oggPage(_ packets: [Data], granule: UInt64, flags: UInt8, serial: UInt32, sequence: UInt32) -> Data {
        var lacing: [UInt8] = []
        for p in packets {
            lacing += [UInt8](repeating: 255, count: p.count / 255)
            lacing.append(UInt8(p.count % 255))
        }
        var d = Data("OggS".utf8)
        d.append(0)
        d.append(flags)
        d.appendLE(granule)
        d.appendLE(serial)
        d.appendLE(sequence)
        d.appendLE(UInt32(0))                // CRC placeholder
        d.append(UInt8(lacing.count))
        d.append(contentsOf: lacing)
        for p in packets { d.append(p) }
        let crc = crc32(d)
        d.replaceSubrange(22..<26, with: withUnsafeBytes(of: crc.littleEndian) { Data($0) })
        return d
    }

    static let crcTable: [UInt32] = (0..<256).map { i in
        var r = UInt32(i) << 24
        for _ in 0..<8 { r = r & 0x8000_0000 != 0 ? (r << 1) ^ 0x04C1_1DB7 : r << 1 }
        return r
    }

    static func crc32(_ data: Data) -> UInt32 {
        data.reduce(UInt32(0)) { ($0 << 8) ^ crcTable[Int(($0 >> 24) ^ UInt32($1))] }
    }
}

extension Data {
    mutating func appendLE<T: FixedWidthInteger>(_ value: T) {
        Swift.withUnsafeBytes(of: value.littleEndian) { append(contentsOf: $0) }
    }
}
