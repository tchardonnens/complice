import Foundation

/// One JSON file in the app group that the app, the widget and the share extension (separate
/// processes) all use. A change holds an exclusive file lock and a read a shared one. The decoded
/// value is kept per process and reused while the file is the same one, unchanged (same inode,
/// modification time and size). A change that leaves the value as it was writes nothing.
final class StateFile<Value: Codable & Equatable>: @unchecked Sendable {
    private let url: () -> URL
    private let initial: () throws -> Value
    private let cacheLock = NSLock()
    private var cached: (path: String, stamp: Stamp, value: Value)?

    private struct Stamp: Equatable {
        let inode: UInt64, seconds: Int, nanoseconds: Int, size: Int64
    }

    init(url: @escaping () -> URL, initial: @escaping () throws -> Value) {
        self.url = url
        self.initial = initial
    }

    func read<T>(_ body: (Value) throws -> T) throws -> T {
        let found: Value? = try locked(LOCK_SH) { try load() }
        if let found { return try body(found) }
        return try change { try body($0) } // first use: make it and save it, like a change would
    }

    @discardableResult
    func change<T>(_ body: (inout Value) throws -> T) throws -> T {
        try locked(LOCK_EX) {
            let before = try load()
            var value = try before ?? initial()
            let result = try body(&value)
            if value != before { try save(value) }
            return result
        }
    }

    /// Deletes the file, then does `also`, both under the lock: a change another process has started
    /// is saved before, never after, so it can't bring the deleted value back.
    func delete(also: () throws -> Void = {}) throws {
        try locked(LOCK_EX) {
            if FileManager.default.fileExists(atPath: url().path) { try FileManager.default.removeItem(at: url()) }
            cacheLock.withLock { cached = nil }
            try also()
        }
    }

    private func locked<T>(_ mode: Int32, _ body: () throws -> T) throws -> T {
        let fd = open(url().path + ".lock", O_CREAT | O_RDWR, 0o600)
        guard fd >= 0 else { throw CocoaError(.fileWriteUnknown) }
        flock(fd, mode)
        defer { flock(fd, LOCK_UN); close(fd) }
        return try body()
    }

    /// The stored value, or nil when there's no file yet.
    private func load() throws -> Value? {
        let path = url().path
        guard let stamp = stamp(path) else { return nil }
        if let hit = cacheLock.withLock({ cached?.path == path && cached?.stamp == stamp ? cached?.value : nil }) { return hit }
        let value = try JSONDecoder().decode(Value.self, from: Data(contentsOf: url()))
        cacheLock.withLock { cached = (path, stamp, value) }
        return value
    }

    private func save(_ value: Value) throws {
        // Readable after the first unlock since boot, so the widget can refresh on a locked phone.
        try JSONEncoder().encode(value).write(to: url(), options: [.atomic, .completeFileProtectionUntilFirstUserAuthentication])
        let path = url().path
        if let stamp = stamp(path) { cacheLock.withLock { cached = (path, stamp, value) } }
    }

    private func stamp(_ path: String) -> Stamp? {
        var info = stat()
        guard stat(path, &info) == 0 else { return nil }
        return Stamp(inode: UInt64(info.st_ino), seconds: info.st_mtimespec.tv_sec, nanoseconds: info.st_mtimespec.tv_nsec, size: info.st_size)
    }
}
