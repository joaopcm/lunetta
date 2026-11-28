import Foundation

enum ProjectLink {
    static let attribute = "com.joaopcm.lunetta.project"

    static func write(_ id: UUID, to file: URL) throws(POSIXError) {
        let value = Data(id.uuidString.utf8)
        let result = value.withUnsafeBytes { bytes in
            setxattr(file.path, attribute, bytes.baseAddress, bytes.count, 0, 0)
        }
        guard result == 0 else { throw POSIXError(POSIXErrorCode(rawValue: errno) ?? .EIO) }
    }

    static func read(_ file: URL) -> UUID? {
        let length = getxattr(file.path, attribute, nil, 0, 0, 0)
        guard length > 0 else { return nil }
        var value = Data(count: length)
        let read = value.withUnsafeMutableBytes { bytes in
            getxattr(file.path, attribute, bytes.baseAddress, length, 0, 0)
        }
        guard read == length else { return nil }
        return UUID(uuidString: String(decoding: value, as: UTF8.self))
    }
}
