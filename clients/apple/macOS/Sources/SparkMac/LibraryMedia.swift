import SwiftUI
import AVKit
import UniformTypeIdentifiers
import Darwin

/// 播放器只能请求已核对的文件句柄。一次交付 256 KiB，不将整个视频复制到网页进程。
final class MediaSource: NSObject, AVAssetResourceLoaderDelegate, Sendable {
    let file: FileHandle
    let length: Int64
    let identifier: String
    let url: URL

    init(_ asset: LibraryAsset) throws {
        guard asset.mime.hasPrefix("audio/") || asset.mime.hasPrefix("video/"),
              let type = UTType(mimeType:asset.mime) else { throw LibraryIssue.unavailable }
        let ext = (asset.path as NSString).pathExtension.lowercased()
        guard LibraryAsset.types[ext] == asset.mime, let link = URL(string:"spark-media://local/content." + ext)
        else { throw LibraryIssue.unavailable }
        url = link
        identifier = type.identifier
        (file,length) = try asset.openVerified(limit: 1024 * 1024 * 1024)
        super.init()
    }

    func resourceLoader(_ resourceLoader: AVAssetResourceLoader,
                        shouldWaitForLoadingOfRequestedResource request: AVAssetResourceLoadingRequest) -> Bool {
        guard request.request.url == url else { return false }
        if let info = request.contentInformationRequest {
            info.contentType = identifier
            info.contentLength = length
            info.isByteRangeAccessSupported = true
        }
        if let data = request.dataRequest {
            var start = data.currentOffset
            guard start >= 0, start <= length, data.requestedOffset >= 0, data.requestedOffset <= length,
                  data.requestedLength >= 0 else { return false }
            let end = data.requestsAllDataToEndOfResource ? length :
                data.requestedOffset + min(length - data.requestedOffset, Int64(data.requestedLength))
            while start < end && !request.isCancelled {
                var buffer = Data(count:Int(min(262144,end - start)))
                let read = buffer.withUnsafeMutableBytes { raw in
                    pread(file.fileDescriptor, raw.baseAddress, raw.count, start)
                }
                guard read > 0 else {
                    request.finishLoading(with:LibraryIssue.unavailable)
                    return true
                }
                data.respond(with:buffer.prefix(read))
                start += Int64(read)
            }
        }
        if !request.isCancelled { request.finishLoading() }
        return true
    }
}

@MainActor final class LibraryMedia: Identifiable {
    let source: MediaSource
    let player: AVPlayer
    init(_ asset: LibraryAsset) throws {
        let source = try MediaSource(asset)
        self.source = source
        let stream = AVURLAsset(url:source.url,options:[AVURLAssetReferenceRestrictionsKey:AVAssetReferenceRestrictions.forbidAll.rawValue])
        stream.resourceLoader.setDelegate(source,queue:DispatchQueue(label:"Spark.LocalMedia"))
        player = AVPlayer(playerItem:AVPlayerItem(asset:stream))
        player.allowsExternalPlayback = false
    }
}

struct LibraryMediaPlayer: View {
    let media: LibraryMedia
    let title: String
    @Environment(\.dismiss) private var dismiss
    @State private var failed = false
    var body: some View {
        VStack(spacing:0) {
            HStack {
                Text(title).lineLimit(1).font(.headline)
                Spacer()
                Button("完成") { dismiss() }.keyboardShortcut(.cancelAction)
            }.padding()
            if failed {
                ContentUnavailableView("无法播放此附件", systemImage:"play.slash",
                                       description:Text("请检查文件和媒体编码。"))
            } else {
                VideoPlayer(player:media.player)
                    .onReceive(media.player.publisher(for:\.status)) { state in failed = state == .failed }
            }
        }.frame(minWidth:560,idealWidth:820,minHeight:360,idealHeight:520)
            .onAppear { media.player.play() }
            .onDisappear { media.player.pause() }
    }
}
