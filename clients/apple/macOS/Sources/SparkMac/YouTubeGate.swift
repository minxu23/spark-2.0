import Foundation
import Darwin

/// Shared with packages/foundation/youtube_gate.py. Never replace the locked inode.
/// Only the next permitted wall-clock time (ms) and throttle streak cross processes.
struct YouTubeGate: Sendable {
    let directory: URL
    static var shared: Self {
        let home = ProcessInfo.processInfo.environment["HOME"] ?? NSHomeDirectory()
        return Self(directory:URL(fileURLWithPath:home).appendingPathComponent(".cache/spark2"))
    }
    static func handles(_ url:URL) -> Bool {
        let host = (url.host ?? "").lowercased().trimmingCharacters(in:CharacterSet(charactersIn:"."))
        return host == "youtu.be" || host.hasSuffix(".youtu.be") || host == "youtube.com" || host.hasSuffix(".youtube.com")
    }
    struct State {
        var next: Int64 = 0
        var streak = 0
        mutating func finish(at now:Int64, blocked:Bool = false, reset:Bool = false) {
            if blocked { streak = min(4,streak + 1) }
            else if reset { streak = 0 }
            next = now + (blocked ? [0,60000,120000,240000,300000][streak] : 5000)
        }
    }
    private var failure:LibraryWriter.Failure { .init("无法安全排队，请检查本机缓存目录权限。",sourceIssue:.unavailable) }
    func withCacheDirectory<T>(_ body:(Int32) throws -> T) throws -> T {
        let parent = directory.deletingLastPathComponent()
        var dir = open(parent.deletingLastPathComponent().path,O_RDONLY|O_DIRECTORY|O_NOFOLLOW|O_CLOEXEC)
        guard dir >= 0 else {throw failure}
        defer {close(dir)}
        var info=stat()
        for name in [parent.lastPathComponent,directory.lastPathComponent] {
            guard !name.isEmpty, name != ".", name != ".." else {throw failure}
            guard mkdirat(dir,name,0o700)==0 || errno==EEXIST else {throw failure}
            let child = openat(dir,name,O_RDONLY|O_DIRECTORY|O_NOFOLLOW|O_CLOEXEC)
            guard child >= 0 else {throw failure}
            close(dir)
            dir = child
            guard fstat(dir,&info)==0, info.st_uid==geteuid(), info.st_mode & 0o022 == 0 else {throw failure}
        }
        return try body(dir)
    }
    static func privateFileSize(_ fd:Int32) -> Int64? {
        var info=stat()
        guard fstat(fd,&info)==0, info.st_uid==geteuid(), info.st_nlink==1,
              info.st_mode & S_IFMT == S_IFREG, info.st_mode & 0o7777 == 0o600 else { return nil }
        return info.st_size
    }
    private func openLock() throws -> Int32 {
        try withCacheDirectory { dir in
            // Two first opens can race on Darwin. Retry only on the same verified directory.
            var fd: Int32 = -1
            for _ in 0..<3 {
                fd = openat(dir,"youtube-v1.lock",O_RDWR|O_CREAT|O_CLOEXEC|O_NOFOLLOW|O_NONBLOCK,0o600)
                if fd >= 0 { break }
                let error = errno
                guard error == ENOENT || error == EEXIST || error == EINTR else { throw failure }
            }
            guard fd>=0 else {throw failure}
            guard Self.privateFileSize(fd) != nil else {
                close(fd);throw failure
            }
            return fd
        }
    }
    private func readState(_ fd:Int32) throws -> State {
        var bytes=[UInt8](repeating:0,count:64)
        let count=pread(fd,&bytes,64,0)
        if count==0 {return State()}
        guard count>0,count<64 else {throw failure}
        let raw = String(decoding:bytes.prefix(count),as:UTF8.self)
        guard raw.wholeMatch(of: /[0-9]{1,19} [0-4]\n/) != nil else {throw failure}
        let parts = raw.dropLast().split(separator:" ")
        guard parts.count==2,let next=Int64(parts[0]),next>=0,let streak=Int(parts[1]),(0...4).contains(streak) else {throw failure}
        return State(next:next,streak:streak)
    }
    private func store(_ state:State,_ fd:Int32) throws {
        let bytes=Array("\(state.next) \(state.streak)\n".utf8)
        guard pwrite(fd,bytes,bytes.count,0)==bytes.count,ftruncate(fd,off_t(bytes.count))==0 else {throw failure}
    }
    func perform<T:Sendable>(resetOnSuccess:Bool=false,
                             operation:@Sendable () async throws -> T) async throws -> T {
        func now() -> Int64 {Int64(Date().timeIntervalSince1970*1000)}
        let fd=try openLock()
        defer {close(fd)}
        while flock(fd,LOCK_EX|LOCK_NB) != 0 {
            guard errno==EWOULDBLOCK || errno==EINTR else {throw failure}
            try await Task.sleep(for:.milliseconds(150))
        }
        // A concurrent fork may retain the open file description until exec.
        // Release our lock before returning, even when cooldown sleep is cancelled.
        defer {
            while flock(fd, LOCK_UN) != 0 && errno == EINTR {}
        }
        var state=try readState(fd)
        let delay=min(300000,state.next-now())
        if delay>0 {try await Task.sleep(for:.milliseconds(delay))}
        try Task.checkCancellation()
        state.finish(at:now())
        try store(state,fd)
        let output:T
        do {
            output=try await operation()
        } catch {
            state.finish(at:now()+1,blocked:(error as? LibraryWriter.Failure)?.pauseYouTube == true)
            try store(state,fd)
            throw error
        }
        state.finish(at:now()+1,reset:resetOnSuccess)
        try store(state,fd)
        return output
    }
}
