import Darwin
import Foundation

/// A failed POSIX call, with the errno it produced.
struct FileIOError: Error, Equatable, CustomStringConvertible {
    let operation: String
    let path: String
    let code: Int32

    var description: String {
        "\(operation) failed for \(path): errno \(code) (\(String(cString: strerror(code))))"
    }
}

/// Low-level file operations used on the destination volume (spec §7.1, §10).
///
/// Plain POSIX calls so that we control flushing (`F_FULLFSYNC`) and cache bypass (`F_NOCACHE`).
enum DurableIO {
    /// Creates a new file at `url` (fails if it already exists), writes `data` and flushes it to
    /// the device. Returns true if `F_FULLFSYNC` worked, false if it fell back to `fsync`.
    /// On any failure after creating the file, the partial file is removed.
    @discardableResult
    static func createFile(at url: URL, contents data: Data) throws -> Bool {
        let fd = try open(url, flags: O_WRONLY | O_CREAT | O_EXCL, mode: 0o644, operation: "open(create)")
        // close(2) releases the descriptor even when it reports an error, and the number may be
        // reused by another thread right away: never close it twice.
        var isOpen = true
        do {
            try writeAll(fd, data, url: url)
            let fullSync = try synchronize(fd, url: url)
            isOpen = false
            try close(fd, url: url)
            return fullSync
        } catch {
            if isOpen { _ = Darwin.close(fd) }
            try? remove(url)
            throw error
        }
    }

    /// Reads the whole file, asking the kernel to bypass its cache (`F_NOCACHE`) so the bytes
    /// come from the device. Throws ENOENT-coded `FileIOError` if the file does not exist.
    static func readAll(at url: URL, bypassCache: Bool) throws -> Data {
        let fd = try open(url, flags: O_RDONLY, mode: 0, operation: "open(read)")
        defer { _ = Darwin.close(fd) }
        if bypassCache {
            _ = fcntl(fd, F_NOCACHE, 1)  // best effort
        }
        var result = Data()
        var buffer = [UInt8](repeating: 0, count: 64 * 1024)
        while true {
            let count = buffer.withUnsafeMutableBytes { raw in
                Darwin.read(fd, raw.baseAddress, raw.count)
            }
            if count < 0 {
                let code = errno
                if code == EINTR { continue }
                throw FileIOError(operation: "read", path: url.path, code: code)
            }
            if count == 0 { break }
            result.append(contentsOf: buffer[0..<count])
        }
        return result
    }

    /// Removes a file. Throws if it does not exist.
    static func remove(_ url: URL) throws {
        let status = url.withUnsafeFileSystemRepresentation { path -> Int32 in
            guard let path else { errno = EINVAL; return -1 }
            return Darwin.unlink(path)
        }
        if status != 0 {
            throw FileIOError(operation: "unlink", path: url.path, code: errno)
        }
    }

    /// `rename(2)`: atomic within one volume. Replaces `destination` if it exists, so callers
    /// must check first when that matters.
    static func rename(_ source: URL, to destination: URL) throws {
        let status = source.withUnsafeFileSystemRepresentation { from -> Int32 in
            destination.withUnsafeFileSystemRepresentation { to -> Int32 in
                guard let from, let to else { errno = EINVAL; return -1 }
                return Darwin.rename(from, to)
            }
        }
        if status != 0 {
            throw FileIOError(operation: "rename", path: destination.path, code: errno)
        }
    }

    /// Best effort `F_FULLFSYNC` on a directory, so a rename inside it reaches the device.
    /// Errors are ignored (exFAT may not support it).
    static func syncDirectory(_ url: URL) {
        guard let fd = try? open(url, flags: O_RDONLY, mode: 0, operation: "open(dir)") else { return }
        if fcntl(fd, F_FULLFSYNC) != 0 {
            _ = fsync(fd)
        }
        _ = Darwin.close(fd)
    }

    // MARK: - Helpers

    /// `F_FULLFSYNC`, falling back to `fsync`. Returns true if `F_FULLFSYNC` succeeded.
    static func synchronize(_ fd: Int32, url: URL) throws -> Bool {
        if fcntl(fd, F_FULLFSYNC) == 0 {
            return true
        }
        if fsync(fd) == 0 {
            return false
        }
        throw FileIOError(operation: "fsync", path: url.path, code: errno)
    }

    private static func open(_ url: URL, flags: Int32, mode: mode_t, operation: String) throws -> Int32 {
        let fd = url.withUnsafeFileSystemRepresentation { path -> Int32 in
            guard let path else { errno = EINVAL; return -1 }
            return Darwin.open(path, flags, mode)
        }
        if fd < 0 {
            throw FileIOError(operation: operation, path: url.path, code: errno)
        }
        return fd
    }

    private static func close(_ fd: Int32, url: URL) throws {
        if Darwin.close(fd) != 0 {
            throw FileIOError(operation: "close", path: url.path, code: errno)
        }
    }

    private static func writeAll(_ fd: Int32, _ data: Data, url: URL) throws {
        try data.withUnsafeBytes { (raw: UnsafeRawBufferPointer) in
            guard var pointer = raw.baseAddress else { return }
            var remaining = raw.count
            while remaining > 0 {
                let written = Darwin.write(fd, pointer, remaining)
                if written < 0 {
                    let code = errno
                    if code == EINTR { continue }
                    throw FileIOError(operation: "write", path: url.path, code: code)
                }
                remaining -= written
                pointer = pointer.advanced(by: written)
            }
        }
    }
}
