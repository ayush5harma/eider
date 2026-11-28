import Foundation

/// What EiderSign reads from an executable without changing it: its dylib
/// load commands, run paths and the entitlements in its code signature.
/// Thin and fat, 32- and 64-bit; the first slice speaks for a fat file,
/// since every slice of an iOS app carries the same signature contents.
struct MachOFile {
    struct LoadCommandFailure: Error {}

    /// LC_LOAD_DYLIB and LC_LOAD_WEAK_DYLIB paths, in order.
    let dylibs: [String]
    /// LC_RPATH entries.
    let runPaths: [String]
    /// The entitlements blob of the code signature; empty when unsigned.
    let entitlements: [String: PlistValue]

    private static let loadDylib: UInt32 = 0xC
    private static let loadWeakDylib: UInt32 = 0x8000_0018
    private static let runPath: UInt32 = 0x8000_001C
    private static let codeSignature: UInt32 = 0x1D
    private static let entitlementsSlot: UInt32 = 5
    private static let entitlementsMagic: UInt32 = 0xFADE_7171
    private static let superBlobMagic: UInt32 = 0xFADE_0CC0

    init(url: URL) throws {
        let data = try Data(contentsOf: url, options: .mappedIfSafe)
        try self.init(data: data)
    }

    init(data: Data) throws {
        guard data.count >= 8 else { throw LoadCommandFailure() }
        let magic = data.uint32(at: 0, bigEndian: true)
        var slice = 0..<data.count
        // FAT_MAGIC and FAT_MAGIC_64, stored big-endian.
        if magic == 0xCAFE_BABE || magic == 0xCAFE_BABF {
            let is64 = magic == 0xCAFE_BABF
            guard data.uint32(at: 4, bigEndian: true) > 0 else { throw LoadCommandFailure() }
            let offset = is64 ? Int(data.uint64(at: 16, bigEndian: true)) : Int(data.uint32(at: 16, bigEndian: true))
            let size = is64 ? Int(data.uint64(at: 24, bigEndian: true)) : Int(data.uint32(at: 20, bigEndian: true))
            guard offset >= 0, size > 0, offset + size <= data.count else { throw LoadCommandFailure() }
            slice = offset..<offset + size
        }
        try self.init(data: data, slice: slice)
    }

    private init(data: Data, slice: Range<Int>) throws {
        let base = slice.lowerBound
        let magic = data.uint32(at: base, bigEndian: false)
        let headerSize: Int
        switch magic {
        case 0xFEED_FACF: headerSize = 32
        case 0xFEED_FACE: headerSize = 28
        default: throw LoadCommandFailure()
        }
        let count = Int(data.uint32(at: base + 16, bigEndian: false))
        var offset = base + headerSize
        var dylibs: [String] = []
        var runPaths: [String] = []
        var entitlements: [String: PlistValue] = [:]
        for _ in 0..<count {
            guard offset + 8 <= slice.upperBound else { throw LoadCommandFailure() }
            let command = data.uint32(at: offset, bigEndian: false)
            let size = Int(data.uint32(at: offset + 4, bigEndian: false))
            guard size >= 8, offset + size <= slice.upperBound else { throw LoadCommandFailure() }
            switch command {
            case Self.loadDylib, Self.loadWeakDylib:
                dylibs.append(data.cString(at: offset + Int(data.uint32(at: offset + 8, bigEndian: false)), end: offset + size))
            case Self.runPath:
                runPaths.append(data.cString(at: offset + Int(data.uint32(at: offset + 8, bigEndian: false)), end: offset + size))
            case Self.codeSignature:
                let start = base + Int(data.uint32(at: offset + 8, bigEndian: false))
                let length = Int(data.uint32(at: offset + 12, bigEndian: false))
                entitlements = Self.entitlements(in: data, range: start..<min(start + length, data.count))
            default:
                break
            }
            offset += size
        }
        self.dylibs = dylibs
        self.runPaths = runPaths
        self.entitlements = entitlements
    }

    /// The code signature superblob is big-endian; slot 5 is the XML plist.
    private static func entitlements(in data: Data, range: Range<Int>) -> [String: PlistValue] {
        guard range.count >= 12, data.uint32(at: range.lowerBound, bigEndian: true) == superBlobMagic else { return [:] }
        let count = Int(data.uint32(at: range.lowerBound + 8, bigEndian: true))
        for index in 0..<count {
            let entry = range.lowerBound + 12 + 8 * index
            guard entry + 8 <= range.upperBound else { return [:] }
            guard data.uint32(at: entry, bigEndian: true) == entitlementsSlot else { continue }
            let blob = range.lowerBound + Int(data.uint32(at: entry + 4, bigEndian: true))
            guard blob + 8 <= range.upperBound, data.uint32(at: blob, bigEndian: true) == entitlementsMagic else { return [:] }
            let length = Int(data.uint32(at: blob + 4, bigEndian: true))
            guard length >= 8, blob + length <= range.upperBound else { return [:] }
            let xml = data.subdata(in: blob + 8..<blob + length)
            guard let plist = try? PropertyListSerialization.propertyList(from: xml, format: nil),
                  case .dictionary(let values)? = PlistValue(propertyList: plist) else { return [:] }
            return values
        }
        return [:]
    }
}

private extension Data {
    func uint32(at offset: Int, bigEndian: Bool) -> UInt32 {
        guard offset >= 0, offset + 4 <= count else { return 0 }
        let value = self[startIndex + offset..<startIndex + offset + 4].withUnsafeBytes { $0.loadUnaligned(as: UInt32.self) }
        return bigEndian ? UInt32(bigEndian: value) : UInt32(littleEndian: value)
    }

    func uint64(at offset: Int, bigEndian: Bool) -> UInt64 {
        guard offset >= 0, offset + 8 <= count else { return 0 }
        let value = self[startIndex + offset..<startIndex + offset + 8].withUnsafeBytes { $0.loadUnaligned(as: UInt64.self) }
        return bigEndian ? UInt64(bigEndian: value) : UInt64(littleEndian: value)
    }

    func cString(at offset: Int, end: Int) -> String {
        guard offset >= 0, offset < end, end <= count else { return "" }
        let bytes = self[startIndex + offset..<startIndex + end]
        let terminated = bytes.prefix { $0 != 0 }
        return String(decoding: terminated, as: UTF8.self)
    }
}
