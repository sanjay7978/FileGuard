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

    /// Copies `source` to a NEW file `destination` (O_CREAT|O_EXCL, mode 0600) while hashing.
    /// Fails if `destination` exists. Returns (sha256, bytes).
    /// - `sourceNoFollowAny`: refuse a symlink in ANY component of `source` (O_NOFOLLOW_ANY), not just the last one.
    ///   Used for files inside monitored folders, whose roots are canonical (realpath) paths.
    /// - The destination is always opened with O_NOFOLLOW_ANY (callers pass canonical folders).
    /// - `finalMode`: applied with fchmod on the open descriptor (never by path, which could follow a swapped symlink).
    public static func copyHashing(from source: String, to destination: String, sourceNoFollowAny: Bool = false,
                                   finalMode: mode_t = 0o600) throws -> (String, Int64) {
        // Note: O_NOFOLLOW and O_NOFOLLOW_ANY must not be combined (open returns EINVAL); _ANY covers the last component too.
        let src = open(source, O_RDONLY | (sourceNoFollowAny ? O_NOFOLLOW_ANY : O_NOFOLLOW))
        guard src >= 0 else { throw HashError.cannotOpen(errno) }
        defer { close(src) }
        let dst = open(destination, O_WRONLY | O_CREAT | O_EXCL | O_NOFOLLOW_ANY, 0o600)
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
        if finalMode != 0o600 { guard fchmod(dst, finalMode) == 0 else { throw HashError.writeFailed(errno) } }
        ok = true
        return (hex(hasher.finalize()), total)
    }

    static func hex(_ d: SHA256.Digest) -> String { d.map { String(format: "%02x", $0) }.joined() }
}
