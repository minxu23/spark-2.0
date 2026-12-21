import Foundation
import Darwin

/// Private to one Mac library. Service jobs instead use their owner's verified job record.
struct EpisodeASRCache: Sendable {
    let directory: YouTubeGate
    let name: String

    init?(location:LibraryLocation, url:URL, directory:YouTubeGate = .shared) {
        guard let video = EpisodeIndex.video(url.absoluteString) else { return nil }
        self.directory = directory
        let key = location.readingStorageID + "\n" + video + "\nqwen3-asr-1.7b-timed-v1"
        name = "asr-" + LibraryWriter.hash(key) + ".txt"
    }

    func read() -> String? {
        try? directory.withCacheDirectory { dir -> String? in
            let fd = openat(dir,name,O_RDONLY|O_NONBLOCK|O_CLOEXEC|O_NOFOLLOW)
            guard fd >= 0 else { return nil }
            let file = FileHandle(fileDescriptor:fd,closeOnDealloc:true)
            defer { try? file.close() }
            guard let size = YouTubeGate.privateFileSize(fd), size > 65, size <= LocalLibrary.perFile+65,
                  let bytes = try file.read(upToCount:Int(size)), bytes.count == size,
                  bytes[64] == 10, let text = String(validating:bytes.dropFirst(65),as:UTF8.self),
                  bytes.prefix(64).elementsEqual(LibraryWriter.hash(name + text).utf8),
                  (try? EpisodeTranscript(text:text)) != nil else { return nil }
            return text
        }
    }

    // An interrupted write or a full cache must never discard a usable transcription.
    func store(_ text:String) {
        guard !Task.isCancelled, (try? EpisodeTranscript(text:text)) != nil else { return }
        try? directory.withCacheDirectory { dir in
            let tmp = ".asr-" + UUID().uuidString
            let fd = openat(dir,tmp,O_WRONLY|O_CREAT|O_EXCL|O_CLOEXEC|O_NOFOLLOW,0o600)
            guard fd >= 0 else { return }
            let file = FileHandle(fileDescriptor:fd,closeOnDealloc:true)
            defer { try? file.close(); unlinkat(dir,tmp,0) }
            try file.write(contentsOf:Data((LibraryWriter.hash(name+text)+"\n"+text).utf8))
            try file.close()
            try Task.checkCancellation()
            _ = renameat(dir,tmp,dir,name)
        }
    }
}
