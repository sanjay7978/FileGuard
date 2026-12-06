import CryptoKit
import Darwin
import Foundation

public enum FileHashing {
    public enum HashError: Error, Equatable { case cannotOpen(Int32), readFailed(Int32), writeFailed(Int32) }

    /// SHA-256 of a file, streamed in 1 MB chunks (bounded memory). Never follows a symlink at `path`.
    public static func sha256(of path: String) throws -> String {
        let fd = open(path, O_RDONLY | O_NOFOLLOW)
        guard fd >= 0 else { throw HashError.cannotOpen(errno) }
        defer { close(fd) }
        var hasher = SHA256()
        var buffer = [UInt8](repeating: 0, count: 1 << 20)
        while true {
            let n = buffer.withUnsafeMutableBytes { read(fd, $0.baseAddress, $0.count) }
            if n < 0 { throw HashError.readFailed(errno) }
            if n == 0 { break }
            buffer.withUnsafeBytes { hasher.update(bufferPointer: UnsafeRawBufferPointer(rebasing: $0[0..<n])) }
        }
        return hex(hasher.finalize())
    }

    /// Copies `source` to a NEW file `destination` (O_CREAT|O_EXCL|O_NOFOLLOW, mode 0600) while hashing.
    /// Fails if `destination` exists. Returns (sha256, bytes).
    public static func copyHashing(from source: String, to destination: String) throws -> (String, Int64) {
        let src = open(source, O_RDONLY | O_NOFOLLOW)
        guard src >= 0 else { throw HashError.cannotOpen(errno) }
        defer { close(src) }
        let dst = open(destination, O_WRONLY | O_CREAT | O_EXCL | O_NOFOLLOW, 0o600)
        guard dst >= 0 else { throw HashError.cannotOpen(errno) }
        var ok = false
        defer {
            close(dst)
            if !ok { unlink(destination) }
        }
        var hasher = SHA256()
        var total: Int64 = 0
        var buffer = [UInt8](repeating: 0, count: 1 << 20)
        while true {
            let n = buffer.withUnsafeMutableBytes { read(src, $0.baseAddress, $0.count) }
            if n < 0 { throw HashError.readFailed(errno) }
            if n == 0 { break }
            try buffer.withUnsafeBytes { raw in
                var off = 0
                while off < n {
                    let w = write(dst, raw.baseAddress! + off, n - off)
                    if w < 0 { throw HashError.writeFailed(errno) }
                    off += w
                }
                hasher.update(bufferPointer: UnsafeRawBufferPointer(rebasing: raw[0..<n]))
            }
            total += Int64(n)
        }
        guard fsync(dst) == 0 else { throw HashError.writeFailed(errno) }
        ok = true
        return (hex(hasher.finalize()), total)
    }

    static func hex(_ d: SHA256.Digest) -> String { d.map { String(format: "%02x", $0) }.joined() }
}
