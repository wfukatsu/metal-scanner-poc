import Foundation

// MARK: - A-2: Direct Uncompressed TIFF/DNG Bayer CFA Parser (Issue #6)

public enum DNGParseError: LocalizedError, Equatable, Sendable {
    case invalidHeader
    case missingCFAImageIFD
    case unsupportedCompression(Int)
    case unsupportedBitsPerSample(Int)
    case unsupportedCFAPattern([UInt8])
    case truncatedData

    public var errorDescription: String? {
        switch self {
        case .invalidHeader:
            return "TIFF/DNG ヘッダが不正です。"
        case .missingCFAImageIFD:
            return "Bayer CFA 画像 IFD が見つかりませんでした。"
        case .unsupportedCompression(let code):
            return "未対応の DNG 圧縮形式です (Compression=\(code))。CIRAWFilter フォールバックを使用してください。"
        case .unsupportedBitsPerSample(let bps):
            return "未対応のビット深度です (BitsPerSample=\(bps))。"
        case .unsupportedCFAPattern(let bytes):
            return "未対応の CFA パターンです: \(bytes)。"
        case .truncatedData:
            return "DNG データが途中で途切れています。"
        }
    }
}

/// Zero-dependency TIFF/DNG IFD parser for extracting raw 16-bit uncompressed Bayer CFA sensor counts
/// (`BlackLevel`, `WhiteLevel`, `CFAPattern`, `StripOffsets`) directly into a `BayerRawBuffer`.
/// For compressed DNGs (e.g., Lossless JPEG Compression=7), throws `.unsupportedCompression` so callers
/// cleanly fall back to `CIRAWFilter` linear decoding.
public struct DNGDirectBayerParser: Sendable {
    public init() {}

    // Standard TIFF & Adobe DNG tag IDs
    private enum Tag {
        static let newSubfileType: UInt16 = 254
        static let imageWidth: UInt16 = 256
        static let imageLength: UInt16 = 257
        static let bitsPerSample: UInt16 = 258
        static let compression: UInt16 = 259
        static let photometricInterpretation: UInt16 = 262
        static let stripOffsets: UInt16 = 273
        static let samplesPerPixel: UInt16 = 277
        static let rowsPerStrip: UInt16 = 278
        static let stripByteCounts: UInt16 = 279
        static let subIFDs: UInt16 = 330
        static let cfaRepeatPatternDim: UInt16 = 33421
        static let cfaPattern: UInt16 = 33422
        static let dngVersion: UInt16 = 50706
        static let blackLevel: UInt16 = 50714
        static let whiteLevel: UInt16 = 50717
    }

    public func parseBayerBuffer(from data: Data) throws -> BayerRawBuffer {
        guard data.count >= 8 else { throw DNGParseError.invalidHeader }

        let littleEndian: Bool
        if data[0] == 0x49 && data[1] == 0x49 { // "II"
            littleEndian = true
        } else if data[0] == 0x4D && data[1] == 0x4D { // "MM"
            littleEndian = false
        } else {
            throw DNGParseError.invalidHeader
        }

        let reader = ByteReader(data: data, littleEndian: littleEndian)
        guard try reader.readUInt16(at: 2) == 42 else {
            throw DNGParseError.invalidHeader
        }
        let ifd0Offset = Int(try reader.readUInt32(at: 4))
        let ifd0 = try parseIFD(reader: reader, offset: ifd0Offset)

        // Collect candidate IFDs (IFD0 + any SubIFDs) and pick the CFA raw IFD (Photometric == 32803)
        var candidates: [[UInt16: IFDEntry]] = [ifd0]
        if let subEntry = ifd0[Tag.subIFDs] {
            let subOffsets = try readUInt32Values(reader: reader, entry: subEntry)
            for off in subOffsets where off > 0 && Int(off) < data.count {
                if let sub = try? parseIFD(reader: reader, offset: Int(off)) {
                    candidates.append(sub)
                }
            }
        }

        guard let cfaIFD = candidates.first(where: { ifd in
            if let photo = ifd[Tag.photometricInterpretation],
               let vals = try? readUInt32Values(reader: reader, entry: photo),
               vals.first == 32803 {
                return true
            }
            return ifd[Tag.cfaPattern] != nil && ifd[Tag.stripOffsets] != nil
        }) else {
            throw DNGParseError.missingCFAImageIFD
        }

        let width = Int(try singleUInt32(reader: reader, ifd: cfaIFD, tag: Tag.imageWidth))
        let height = Int(try singleUInt32(reader: reader, ifd: cfaIFD, tag: Tag.imageLength))
        let bps = Int((try? singleUInt32(reader: reader, ifd: cfaIFD, tag: Tag.bitsPerSample)) ?? 16)
        let compression = Int((try? singleUInt32(reader: reader, ifd: cfaIFD, tag: Tag.compression)) ?? 1)

        guard compression == 1 else {
            throw DNGParseError.unsupportedCompression(compression)
        }
        guard bps == 12 || bps == 14 || bps == 16 else {
            throw DNGParseError.unsupportedBitsPerSample(bps)
        }

        // CFA pattern (default RGGB if omitted)
        let pattern: BayerPattern
        if let cfaEntry = cfaIFD[Tag.cfaPattern] {
            let bytes = try readByteValues(reader: reader, entry: cfaEntry)
            guard bytes.count >= 4 else { throw DNGParseError.unsupportedCFAPattern(bytes) }
            switch (bytes[0], bytes[1], bytes[2], bytes[3]) {
            case (0, 1, 1, 2): pattern = .rggb
            case (2, 1, 1, 0): pattern = .bggr
            case (1, 0, 2, 1): pattern = .grbg
            case (1, 2, 0, 1): pattern = .gbrg
            default: throw DNGParseError.unsupportedCFAPattern(Array(bytes.prefix(4)))
            }
        } else {
            pattern = .rggb
        }

        // BlackLevel & WhiteLevel (may live on CFA SubIFD or IFD0)
        let blackEntry = cfaIFD[Tag.blackLevel] ?? ifd0[Tag.blackLevel]
        let blackLevels: [Double]
        if let blackEntry {
            let vals = try readDoubleValues(reader: reader, entry: blackEntry)
            if vals.count >= 4 {
                blackLevels = Array(vals.prefix(4))
            } else if let first = vals.first {
                blackLevels = [first, first, first, first]
            } else {
                blackLevels = [0, 0, 0, 0]
            }
        } else {
            blackLevels = [0, 0, 0, 0]
        }

        let whiteEntry = cfaIFD[Tag.whiteLevel] ?? ifd0[Tag.whiteLevel]
        let whiteLevel: Double
        if let whiteEntry, let first = try readDoubleValues(reader: reader, entry: whiteEntry).first, first > 0 {
            whiteLevel = first
        } else {
            whiteLevel = Double((1 << bps) - 1)
        }

        guard let offsetsEntry = cfaIFD[Tag.stripOffsets],
              let countsEntry = cfaIFD[Tag.stripByteCounts] else {
            throw DNGParseError.missingCFAImageIFD
        }
        let stripOffsets = try readUInt32Values(reader: reader, entry: offsetsEntry)
        let stripCounts = try readUInt32Values(reader: reader, entry: countsEntry)
        guard stripOffsets.count == stripCounts.count, !stripOffsets.isEmpty else {
            throw DNGParseError.truncatedData
        }

        let expectedPixels = width * height
        var samples: [UInt16] = []
        samples.reserveCapacity(expectedPixels)

        for i in 0..<stripOffsets.count {
            let off = Int(stripOffsets[i])
            let byteCount = Int(stripCounts[i])
            guard off >= 0, byteCount >= 0, off + byteCount <= data.count else {
                throw DNGParseError.truncatedData
            }
            let sampleCount = byteCount / 2
            var cursor = off
            for _ in 0..<sampleCount {
                if samples.count >= expectedPixels { break }
                samples.append(try reader.readUInt16(at: cursor))
                cursor += 2
            }
        }

        guard samples.count == expectedPixels else {
            throw DNGParseError.truncatedData
        }

        return try BayerRawBuffer(
            width: width,
            height: height,
            pattern: pattern,
            samples: samples,
            blackLevel: blackLevels,
            whiteLevel: whiteLevel
        )
    }

    /// Encodes a `BayerRawBuffer` into a valid little-endian uncompressed 16-bit Bayer DNG binary
    /// for deterministic Swift <-> Python round-trip testing and offline inspection.
    public func encodeUncompressedBayerDNG(buffer: BayerRawBuffer) -> Data {
        let cfaBytes: [UInt8]
        switch buffer.pattern {
        case .rggb: cfaBytes = [0, 1, 1, 2]
        case .bggr: cfaBytes = [2, 1, 1, 0]
        case .grbg: cfaBytes = [1, 0, 2, 1]
        case .gbrg: cfaBytes = [1, 2, 0, 1]
        }
        return encodeWithWhiteLevel(buffer: buffer, cfaBytes: cfaBytes)
    }

    private func encodeWithWhiteLevel(buffer: BayerRawBuffer, cfaBytes: [UInt8]) -> Data {
        var out = Data()
        func appendU16(_ v: UInt16) {
            var le = v.littleEndian
            withUnsafeBytes(of: &le) { out.append(contentsOf: $0) }
        }
        func appendU32(_ v: UInt32) {
            var le = v.littleEndian
            withUnsafeBytes(of: &le) { out.append(contentsOf: $0) }
        }
        func pack4Bytes(_ b: [UInt8]) -> UInt32 {
            UInt32(b[0]) | (UInt32(b[1]) << 8) | (UInt32(b[2]) << 16) | (UInt32(b[3]) << 24)
        }

        let entryCount: UInt16 = 15
        let headerSize = 8
        let ifdSize = 2 + Int(entryCount) * 12 + 4
        let blackLevelOffset = UInt32(headerSize + ifdSize)
        let pixelDataOffset = UInt32(headerSize + ifdSize + 16)
        let pixelByteCount = UInt32(buffer.samples.count * 2)

        out.append(contentsOf: [0x49, 0x49])
        appendU16(42)
        appendU32(UInt32(headerSize))

        appendU16(entryCount)
        func writeEntry(tag: UInt16, type: UInt16, count: UInt32, valueOrOffset: UInt32) {
            appendU16(tag)
            appendU16(type)
            appendU32(count)
            appendU32(valueOrOffset)
        }

        writeEntry(tag: Tag.newSubfileType, type: 4, count: 1, valueOrOffset: 0)
        writeEntry(tag: Tag.imageWidth, type: 4, count: 1, valueOrOffset: UInt32(buffer.width))
        writeEntry(tag: Tag.imageLength, type: 4, count: 1, valueOrOffset: UInt32(buffer.height))
        writeEntry(tag: Tag.bitsPerSample, type: 3, count: 1, valueOrOffset: 16)
        writeEntry(tag: Tag.compression, type: 3, count: 1, valueOrOffset: 1)
        writeEntry(tag: Tag.photometricInterpretation, type: 3, count: 1, valueOrOffset: 32803)
        writeEntry(tag: Tag.stripOffsets, type: 4, count: 1, valueOrOffset: pixelDataOffset)
        writeEntry(tag: Tag.samplesPerPixel, type: 3, count: 1, valueOrOffset: 1)
        writeEntry(tag: Tag.rowsPerStrip, type: 4, count: 1, valueOrOffset: UInt32(buffer.height))
        writeEntry(tag: Tag.stripByteCounts, type: 4, count: 1, valueOrOffset: pixelByteCount)
        writeEntry(tag: Tag.cfaRepeatPatternDim, type: 3, count: 2, valueOrOffset: UInt32(2) | (UInt32(2) << 16))
        writeEntry(tag: Tag.cfaPattern, type: 1, count: 4, valueOrOffset: pack4Bytes(cfaBytes))
        writeEntry(tag: Tag.dngVersion, type: 1, count: 4, valueOrOffset: pack4Bytes([1, 4, 0, 0]))
        writeEntry(tag: Tag.blackLevel, type: 4, count: 4, valueOrOffset: blackLevelOffset)
        writeEntry(tag: Tag.whiteLevel, type: 4, count: 1, valueOrOffset: UInt32(max(1.0, buffer.whiteLevel.rounded())))
        appendU32(0) // next IFD offset = 0

        for bl in buffer.blackLevel.prefix(4) {
            appendU32(UInt32(max(0.0, bl.rounded())))
        }
        for s in buffer.samples {
            appendU16(s)
        }
        return out
    }

    // MARK: - Internal TIFF Binary Readers

    private struct IFDEntry {
        let tag: UInt16
        let type: UInt16
        let count: UInt32
        let valueFieldOffset: Int
    }

    private struct ByteReader {
        let data: Data
        let littleEndian: Bool

        func readUInt8(at offset: Int) throws -> UInt8 {
            guard offset >= 0, offset < data.count else { throw DNGParseError.truncatedData }
            return data[offset]
        }

        func readUInt16(at offset: Int) throws -> UInt16 {
            guard offset >= 0, offset + 2 <= data.count else { throw DNGParseError.truncatedData }
            let b0 = UInt16(data[offset])
            let b1 = UInt16(data[offset + 1])
            return littleEndian ? (b0 | (b1 << 8)) : ((b0 << 8) | b1)
        }

        func readUInt32(at offset: Int) throws -> UInt32 {
            guard offset >= 0, offset + 4 <= data.count else { throw DNGParseError.truncatedData }
            let b0 = UInt32(data[offset])
            let b1 = UInt32(data[offset + 1])
            let b2 = UInt32(data[offset + 2])
            let b3 = UInt32(data[offset + 3])
            return littleEndian
                ? (b0 | (b1 << 8) | (b2 << 16) | (b3 << 24))
                : ((b0 << 24) | (b1 << 16) | (b2 << 8) | b3)
        }
    }

    private func parseIFD(reader: ByteReader, offset: Int) throws -> [UInt16: IFDEntry] {
        let count = Int(try reader.readUInt16(at: offset))
        var entries: [UInt16: IFDEntry] = [:]
        var cursor = offset + 2
        for _ in 0..<count {
            let tag = try reader.readUInt16(at: cursor)
            let type = try reader.readUInt16(at: cursor + 2)
            let cnt = try reader.readUInt32(at: cursor + 4)
            entries[tag] = IFDEntry(tag: tag, type: type, count: cnt, valueFieldOffset: cursor + 8)
            cursor += 12
        }
        return entries
    }

    private func typeByteSize(_ type: UInt16) -> Int {
        switch type {
        case 1, 2, 6, 7: return 1 // BYTE, ASCII, SBYTE, UNDEFINED
        case 3, 8: return 2       // SHORT, SSHORT
        case 4, 9, 11: return 4   // LONG, SLONG, FLOAT
        case 5, 10, 12: return 8  // RATIONAL, SRATIONAL, DOUBLE
        default: return 1
        }
    }

    private func dataOffset(reader: ByteReader, entry: IFDEntry) throws -> Int {
        let totalBytes = Int(entry.count) * typeByteSize(entry.type)
        if totalBytes <= 4 {
            return entry.valueFieldOffset
        }
        return Int(try reader.readUInt32(at: entry.valueFieldOffset))
    }

    private func readByteValues(reader: ByteReader, entry: IFDEntry) throws -> [UInt8] {
        let start = try dataOffset(reader: reader, entry: entry)
        var out: [UInt8] = []
        out.reserveCapacity(Int(entry.count))
        for i in 0..<Int(entry.count) {
            out.append(try reader.readUInt8(at: start + i))
        }
        return out
    }

    private func readUInt32Values(reader: ByteReader, entry: IFDEntry) throws -> [UInt32] {
        let start = try dataOffset(reader: reader, entry: entry)
        var out: [UInt32] = []
        out.reserveCapacity(Int(entry.count))
        for i in 0..<Int(entry.count) {
            switch entry.type {
            case 1, 7:
                out.append(UInt32(try reader.readUInt8(at: start + i)))
            case 3:
                out.append(UInt32(try reader.readUInt16(at: start + i * 2)))
            case 4:
                out.append(try reader.readUInt32(at: start + i * 4))
            default:
                out.append(try reader.readUInt32(at: start + i * 4))
            }
        }
        return out
    }

    private func readDoubleValues(reader: ByteReader, entry: IFDEntry) throws -> [Double] {
        let start = try dataOffset(reader: reader, entry: entry)
        var out: [Double] = []
        out.reserveCapacity(Int(entry.count))
        for i in 0..<Int(entry.count) {
            switch entry.type {
            case 1, 7:
                out.append(Double(try reader.readUInt8(at: start + i)))
            case 3:
                out.append(Double(try reader.readUInt16(at: start + i * 2)))
            case 4:
                out.append(Double(try reader.readUInt32(at: start + i * 4)))
            case 5: // RATIONAL (num / den)
                let num = Double(try reader.readUInt32(at: start + i * 8))
                let den = Double(try reader.readUInt32(at: start + i * 8 + 4))
                out.append(den > 0 ? num / den : 0.0)
            default:
                out.append(Double(try reader.readUInt32(at: start + i * 4)))
            }
        }
        return out
    }

    private func singleUInt32(reader: ByteReader, ifd: [UInt16: IFDEntry], tag: UInt16) throws -> UInt32 {
        guard let entry = ifd[tag], let first = try readUInt32Values(reader: reader, entry: entry).first else {
            throw DNGParseError.missingCFAImageIFD
        }
        return first
    }
}
