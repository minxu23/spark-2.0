import AVFoundation
import CryptoKit
import Darwin
import Foundation
import PDFKit

enum OfflineCapture {
  struct Asset: Sendable {
    let data: Data
    let ext: String
    var name: String {
      SHA256.hash(data: data).map { String(format: "%02x", $0) }.joined() + "." + ext
    }
  }

  static func store(_ asset: Asset, at path: String, library: LocalLibrary,
                    write: (FileHandle, Data) throws -> Void = { try $0.write(contentsOf:$1) }) throws {
    guard LibraryAsset.types[asset.ext] != nil, !asset.data.isEmpty else {
      throw LibraryIssue.protected
    }
    let (dir, _) = try LibraryWriter.directory(library.location, path, create: true)
    defer { try? dir.close() }
    let fd = dir.fileDescriptor
    let name = asset.name
    func verifyExisting() throws {
      let old = openat(fd, name, O_RDONLY | O_NOFOLLOW_ANY | O_NONBLOCK | O_CLOEXEC)
      guard old >= 0 else { throw LibraryIssue.changed }
      let input = FileHandle(fileDescriptor: old, closeOnDealloc: true)
      defer { try? input.close() }
      var info = stat()
      guard fstat(old, &info) == 0, info.st_mode & S_IFMT == S_IFREG,
        info.st_size == asset.data.count,
        try input.read(upToCount: asset.data.count + 1) == asset.data
      else { throw LibraryIssue.changed }
    }
    var info = stat()
    if fstatat(fd,name,&info,AT_SYMLINK_NOFOLLOW) == 0 { return try verifyExisting() }
    guard errno == ENOENT else { throw LibraryIssue.unavailable }
    // A short write must never reserve the final content hash.
    let temp = ".spark2-" + UUID().uuidString + ".part"
    let f = openat(fd,temp,O_WRONLY | O_CREAT | O_EXCL | O_NOFOLLOW_ANY | O_CLOEXEC,0o600)
    guard f >= 0 else { throw LibraryIssue.unavailable }
    let handle = FileHandle(fileDescriptor:f,closeOnDealloc:true)
    var published = false
    defer {
      if !published { _ = unlinkat(fd,temp,0) }
      try? handle.close()
    }
    try write(handle,asset.data)
    try handle.synchronize()
    var staged = stat()
    guard try LibraryLocation(library.location.folder) == library.location,
          fstat(f,&info) == 0, info.st_size == asset.data.count,
          fstatat(fd,temp,&staged,AT_SYMLINK_NOFOLLOW) == 0,
          staged.st_ino == info.st_ino else { throw LibraryIssue.changed }
    if renameatx_np(fd,temp,fd,name,UInt32(RENAME_EXCL)) == 0 {
      published = true
    } else if errno == EEXIST {
      try verifyExisting()
    } else {
      throw LibraryIssue.unavailable
    }
  }

  static func download(_ url: URL, type: String, limit: Int) async throws -> Asset {
    guard LocalTasks.valid(url) else { throw URLError(.badURL) }
    let cfg = URLSessionConfiguration.ephemeral
    cfg.httpShouldSetCookies = false
    cfg.urlCredentialStorage = nil
    cfg.timeoutIntervalForResource = 120
    let session = URLSession(configuration: cfg, delegate: NoRedirect(), delegateQueue: nil)
    defer { session.invalidateAndCancel() }
    var request = URLRequest(url: url)
    request.setValue("Spark/1.0", forHTTPHeaderField: "User-Agent")
    let (bytes, response) = try await session.bytes(for: request)
    guard (response as? HTTPURLResponse)?.statusCode == 200,
      response.expectedContentLength <= limit,
      let mime = response.mimeType, mime.hasPrefix(type),
      let ext = LibraryAsset.types.keys.sorted().first(where: { LibraryAsset.types[$0] == mime })
    else { throw LibraryWriter.Failure("附件类型、大小或下载地址不符合要求。") }
    var data = Data()
    for try await b in bytes {
      guard data.count < limit else { throw URLError(.dataLengthExceedsMaximum) }
      data.append(b)
    }
    return Asset(data: data, ext: ext)
  }

  static func images(in text: String, origin: URL, path: String, library: LocalLibrary,
                     fetch: @Sendable (URL,String,Int) async throws -> Asset = OfflineCapture.download) async throws
    -> String
  {
    var result = ""
    var remaining = 24 * 1024 * 1024
    var requests = 0
    var fence: Substring?
    for (i,raw) in text.split(separator:"\n",omittingEmptySubsequences:false).enumerated() {
      if i > 0 {result += "\n"}
      let trimmed = raw.drop(while:{$0==" "})
      if let marker=fence {
        if trimmed.hasPrefix(marker), trimmed.dropFirst(marker.count).allSatisfy({$0 == marker.first || $0.isWhitespace}) {fence=nil}
        result += raw
        continue
      }
      if trimmed.hasPrefix("~~~") || trimmed.hasPrefix("```") {fence=trimmed.prefix(while:{$0==trimmed.first})}
      guard fence == nil, !raw.hasPrefix("    "), !raw.hasPrefix("\t"), !raw.contains("`") else {
        result += raw
        continue
      }
      var cursor=raw.startIndex
      for match in raw.matches(of: /!\[[^\]\n]*\]\(<(https:\/\/[^>\n]+)>\)/) where requests<12 {
        try Task.checkCancellation()
        guard let url=URL(string:String(match.1)), LocalTasks.valid(url), url.host==origin.host,
              url.port==origin.port, remaining>0 else {continue}
        requests+=1
        guard let asset=try? await fetch(url,"image/",min(remaining,6_000_000)) else {continue}
        remaining -= asset.data.count
        do {try store(asset,at:path,library:library)} catch {try Task.checkCancellation();continue}
        result += raw[cursor..<match.range.lowerBound]
        result += String(match.0).replacingOccurrences(of:String(match.1),with:asset.name)
        cursor=match.range.upperBound
      }
      result += raw[cursor...]
    }
    return result
  }
  static func paper(_ asset: Asset) throws -> (String, String) {
    guard let pdf = PDFDocument(data: asset.data), !pdf.isLocked else {
      throw LibraryWriter.Failure("无法打开 PDF 或文件已加密。")
    }
    var text = ""
    var abstract = ""
    for page in 0..<min(500, pdf.pageCount) {
      try Task.checkCancellation()
      guard let body = pdf.page(at: page)?.string, !body.isEmpty else { continue }
      if abstract.isEmpty,
        let match = body.firstMatch(
          of:
            /(?is)(?:\babstract\b|摘要)\s*[:：—-]?\s*(.{40,1800}?)(?:\n\s*\n|\n\s*(?:1[. ]|introduction|关键词|keywords))/
        )
      {
        abstract = "## 原文摘要\n\n" + String(match.1) + "\n\n"
      }
      if text.utf8.count + body.utf8.count > 4_000_000 { break }
      text += "## 第 \(page+1) 页\n\n" + body + "\n\n"
    }
    let title = pdf.documentAttributes?[PDFDocumentAttribute.titleAttribute] as? String
    return (title ?? "", abstract + (text.isEmpty ? "未识别到文本层，请阅读 PDF 原件。" : text))
  }
  static func videoTask(_ url: URL) throws -> (String,URL) {
    guard LocalTasks.valid(url), ["www.youtube.com", "youtube.com", "youtu.be", "m.youtube.com"].contains(url.host ?? ""),
      let binary = ["/opt/homebrew/bin/yt-dlp", "/usr/local/bin/yt-dlp"].first(
        where: FileManager.default.isExecutableFile)
    else { throw LibraryWriter.Failure("请提供 YouTube 单条视频地址，并安装 yt-dlp。") }
    let dir = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
    try FileManager.default.createDirectory(
      at: dir, withIntermediateDirectories: false, attributes: [.posixPermissions: 0o700])
    return (binary,dir)
  }

  static func video(_ url: URL) async throws -> Asset {
    let (binary,dir) = try videoTask(url)
    defer {try? FileManager.default.removeItem(at:dir)}
    let file = dir.appendingPathComponent("video.mp4")
    try await Transcription.command(
      binary,
      [
        "--ignore-config", "--no-playlist", "--user-agent", "Spark/1.0", "--max-filesize", "120M",
        "--no-cache-dir", "--abort-on-unavailable-fragments", "--merge-output-format", "mp4",
        "-f", "best[ext=mp4][height<=720][filesize<=?120M]/"
          + "bestvideo[protocol^=m3u8][ext=mp4][vcodec^=avc1][height<=720][filesize_approx<=?100M]"
          + "+bestaudio[protocol^=m3u8][ext=mp4][filesize_approx<=?20M]/"
          + "bestvideo[ext=mp4][vcodec^=avc1][height<=720][filesize<=?100M][filesize_approx<=?100M]"
          + "+bestaudio[ext=m4a][filesize<=?20M]",
        "--concurrent-fragments", "3",
        "-o", file.path, "--",
        url.absoluteString,
      ], timeout: 300, youtube:"下载视频")
    let info = try file.resourceValues(forKeys: [
      .fileSizeKey, .isRegularFileKey, .isSymbolicLinkKey,
    ])
    guard info.isRegularFile == true, info.isSymbolicLink != true, let size = info.fileSize,
      size > 0, size <= 125_829_120
    else { throw LibraryWriter.Failure("没有符合大小和格式要求的视频。") }
    let media = AVURLAsset(url:file)
    guard try await !media.loadTracks(withMediaType:.video).isEmpty,
          try await !media.loadTracks(withMediaType:.audio).isEmpty else {
      throw LibraryWriter.Failure("下载的视频缺少画面或声音，请检查 ffmpeg 后重试。")
    }
    return Asset(data: try Data(contentsOf: file, options: .mappedIfSafe), ext: "mp4")
  }
  static func subtitles(_ url: URL) async throws -> String {
    let (binary,folder) = try videoTask(url)
    defer {try? FileManager.default.removeItem(at:folder)}
    return try await YouTubeCaptions.fetch(url,binary:binary,folder:folder)
  }
  static func readCaptions(in folder: URL, languages:[String] = ["zh-Hans","zh","en-orig","en"]) throws -> String {
    let files = try FileManager.default.contentsOfDirectory(
      at: folder, includingPropertiesForKeys: nil)
    for lang in languages {
      guard let file = files.first(where: { $0.lastPathComponent == "video." + lang + ".vtt" }),
        (try file.resourceValues(forKeys: [.fileSizeKey]).fileSize ?? 0) < 8_000_000
      else { continue }
      let raw = try String(contentsOf:file,encoding:.utf8)
        .replacingOccurrences(of:"\r\n",with:"\n")
        .trimmingCharacters(in:CharacterSet(charactersIn:"\u{FEFF}"))
      guard raw.hasPrefix("WEBVTT") else {continue}
      var output=[String]()
      var inCue=false
      for rawLine in raw.components(separatedBy:.newlines) {
        let line=rawLine.trimmingCharacters(in:.whitespaces)
        if line.isEmpty {inCue=false;continue}
        if line.contains("-->") {
          inCue = line.firstMatch(of:/^(?:\d+:)?\d\d:\d\d\.\d{3}\s+-->\s+(?:\d+:)?\d\d:\d\d\.\d{3}/) != nil
          continue
        }
        guard inCue else {continue}
        // Preserve WebVTT voice annotations. A change of voice starts a turn.
        let value=line.replacingOccurrences(of:#"<v(?:\.[^ >]+)*\s+([^<>]{1,100})>"#,with:"&gt;&gt; $1: ",options:.regularExpression)
          .replacingOccurrences(of:"<[^>]+>",with:"",options:.regularExpression)
          .trimmingCharacters(in:.whitespaces)
        if !value.isEmpty && value != output.last {output.append(value)}
      }
      if !output.isEmpty { return output.joined(separator: "\n\n") }
    }
    throw LibraryWriter.Failure("字幕轨道存在，但未读到有效文本，请重试。")
  }
}
