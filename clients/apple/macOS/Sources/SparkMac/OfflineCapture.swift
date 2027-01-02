import SparkMobile
import SparkCore
import AVFoundation
import CryptoKit
import Darwin
import Dispatch
import Foundation
import ImageIO
import os
import PDFKit

enum OfflineCapture {
  struct Asset: Sendable {
    let data: Data
    let ext: String
    private let episodeTranscript: Bool

    init(data: Data, ext: String, episodeTranscript: Bool = false) {
      self.data = data
      self.ext = ext
      self.episodeTranscript = episodeTranscript
    }

    var name: String { name(for: SHA256.hash(data: data)) }

    fileprivate func name(for digest: SHA256.Digest, stem: String? = nil) -> String {
      let hex = digest.map { String(format: "%02x", $0) }.joined()
      if let stem, !episodeTranscript {
        return stem + "-" + hex.prefix(12) + "." + ext
      }
      return hex + (episodeTranscript ? ".spark." : ".") + ext
    }
  }

  static func writeBytes(_ file: FileHandle, _ data: Data) throws {
    try file.write(contentsOf: data)
  }

  static func store(_ asset: Asset, at path: String, library: LocalLibrary,
                    write: (FileHandle, Data) throws -> Void = writeBytes) throws {
    try store(asset, at: path, library: library, create: .exclusive, write: write)
  }

  static func store(_ asset: Asset, at path: String, library: LocalLibrary,
                    create: LibraryWriter.Exchange,
                    write: (FileHandle, Data) throws -> Void = writeBytes) throws {
    _ = try store(asset, at: path, library: library, create: create, createParents: true, write: write) { _ in }
  }

  static func storeAttachment(_ asset: Asset, title: String, at note: String, library: LocalLibrary,
                              useParentAttachments: Bool = false,
                              write: (FileHandle, Data) throws -> Void = writeBytes) throws -> String {
    guard asset.ext == "pdf" || LibraryAsset.types[asset.ext]?.hasPrefix("video/") == true else {
      throw LibraryIssue.protected
    }
    let folder = useParentAttachments ? "../attachments/" : "attachments/"
    guard let path = LibraryAsset.resolve(folder + "attachment.md", from: note) else { throw LibraryIssue.protected }
    let name = try store(asset, at: path, library: library, stem: attachmentStem(title),
                         create: .exclusive, createParents: true, write: write) { _ in }
    return folder + name
  }

  private static func attachmentStem(_ title: String, inPlace: Bool = false) -> String {
    let illegal = CharacterSet.controlCharacters.union(.init(charactersIn: "\\/:*?\"<>|#^[]()%&\u{200B}"))
    // In-place audio names also appear as unquoted front matter values.
    let edges = CharacterSet(charactersIn: inPlace ? ". '!`@{}-" : ". ")
    let clean = title.components(separatedBy: illegal).joined(separator: " ")
      .split(whereSeparator: \.isWhitespace).joined(separator: " ").trimmingCharacters(in: edges)
    var stem = ""
    for character in clean {
      guard stem.utf8.count + String(character).utf8.count <= 180 else { break }
      stem.append(character)
    }
    stem = stem.trimmingCharacters(in: edges)
    return stem.isEmpty ? "附件" : stem
  }

  private static func audioStem(_ original: String, path: String) -> String {
    // The saved title can differ from the feed title when retrying an older episode.
    let fields = original.dropFirst(4)
    let end = fields.range(of: "\n---\n")?.lowerBound ?? fields.startIndex
    for line in fields[..<end].split(separator: "\n") {
      guard line.hasPrefix("title:") else { continue }
      let raw = line.dropFirst(6).trimmingCharacters(in: .whitespaces)
      let title = (try? JSONDecoder().decode(String.self, from: Data(raw.utf8))) ?? raw
      if !title.isEmpty { return attachmentStem(title, inPlace: true) }
      break
    }
    let filename = (path as NSString).lastPathComponent
    return attachmentStem((filename as NSString).deletingPathExtension, inPlace: true)
  }

  nonisolated static func attachAudio(_ asset: Asset, at path: String, library: LocalLibrary, original: String,
                                      authorized: @escaping @MainActor @Sendable () -> Bool,
                                      write: @escaping @Sendable (FileHandle, Data) throws -> Void) async throws {
    let cancelled = OSAllocatedUnfairLock(initialState: false)
    do {
      try await withTaskCancellationHandler {
        try Task.checkCancellation()
        try await withCheckedThrowingContinuation { (continuation: CheckedContinuation<Void, any Error>) in
          DispatchQueue.global(qos: .utility).async {
            continuation.resume(with: Result {
              guard !cancelled.withLock({ $0 }) else { throw CancellationError() }
              guard LibraryAsset.types[asset.ext]?.hasPrefix("audio/") == true else { throw LibraryIssue.protected }
              let stem = audioStem(original, path: path)
              _ = try store(asset, at: path, library: library, stem: stem, create: authorizedRename(UInt32(RENAME_EXCL),
                        authorized: authorized, cancelled: cancelled), createParents: false, write: write) { name in
                let updated = "---\naudio_file: \(name)\n" + original.dropFirst(4)
                try LibraryWriter.write(library.location, path: path, text: updated, expected: original,
                  rename: authorizedRename(UInt32(RENAME_SWAP), authorized: authorized, cancelled: cancelled))
              }
            })
          }
        }
      } onCancel: {
        cancelled.withLock { $0 = true }
      }
    } catch {
      guard await authorized(), !Task.isCancelled else { throw CancellationError() }
      throw error
    }
  }

  private static func authorizedRename(_ flags: UInt32, authorized: @escaping @MainActor @Sendable () -> Bool,
                                       cancelled: OSAllocatedUnfairLock<Bool>) -> LibraryWriter.Exchange {
    LibraryWriter.Exchange { dir, staged, destination in
      // Called from the disk worker. Only the final check and rename run together on the main actor.
      precondition(!Thread.isMainThread)
      let (result, code) = try DispatchQueue.main.sync {
        try MainActor.assumeIsolated {
          guard authorized(), !cancelled.withLock({ $0 }) else { throw CancellationError() }
          let result = renameatx_np(dir, staged, dir, destination, flags)
          return (result, errno)
        }
      }
      // Publication inspects errno for an exclusive rename that lost to another writer.
      if result != 0 { errno = code }
      return result
    }
  }

  private static func store(_ asset: Asset, at path: String, library: LocalLibrary,
                            stem: String? = nil,
                            create: LibraryWriter.Exchange, createParents: Bool,
                            write: (FileHandle, Data) throws -> Void,
                            complete: (String) throws -> Void) throws -> String {
    guard LibraryAsset.types[asset.ext] != nil, !asset.data.isEmpty else {
      throw LibraryIssue.protected
    }
    let (dir, note) = try LibraryWriter.directory(library.location, path, create: createParents)
    defer { try? dir.close() }
    let fd = dir.fileDescriptor
    let name = asset.name(for: SHA256.hash(data: asset.data), stem: stem)
    func verifyContents(_ input: FileHandle) throws {
      var info = stat()
      guard fstat(input.fileDescriptor, &info) == 0, info.st_size == asset.data.count else {
        throw LibraryIssue.changed
      }
      try input.seek(toOffset: 0)
      // The filename digest is for naming only. Reuse and publication require exact bytes.
      var offset = asset.data.startIndex
      while offset < asset.data.endIndex {
        guard let chunk = try input.read(upToCount: min(asset.data.endIndex - offset, 1_048_576)),
              !chunk.isEmpty else {
          throw LibraryIssue.changed
        }
        let end = offset + chunk.count
        guard chunk == asset.data[offset..<end] else { throw LibraryIssue.changed }
        offset = end
      }
      guard fstat(input.fileDescriptor, &info) == 0, info.st_size == asset.data.count else {
        throw LibraryIssue.changed
      }
    }
    func verifyExisting() throws {
      let old = openat(fd, name, O_RDONLY | O_NOFOLLOW_ANY | O_NONBLOCK | O_CLOEXEC)
      guard old >= 0 else { throw LibraryIssue.changed }
      let input = FileHandle(fileDescriptor: old, closeOnDealloc: true)
      defer { try? input.close() }
      guard LibraryWriter.ownsStage(fd, name, file: old) else { throw LibraryIssue.changed }
      try verifyContents(input)
      try LibraryWriter.requireCurrentParent(library.location, path: path, matching: fd)
      guard LibraryWriter.ownsStage(fd, name, file: old) else { throw LibraryIssue.changed }
    }
    var info = stat()
    if fstatat(fd,name,&info,AT_SYMLINK_NOFOLLOW) == 0 {
      try verifyExisting()
      try complete(name)
      return name
    }
    guard errno == ENOENT else { throw LibraryIssue.unavailable }
    // Verify the staged bytes before publishing under the final name.
    let temp = ".spark2-" + UUID().uuidString + ".part"
    try LibraryWriter.requireCurrentParent(library.location, path: path, matching: fd)
    let f = openat(fd,temp,O_RDWR | O_CREAT | O_EXCL | O_NOFOLLOW_ANY | O_CLOEXEC,0o600)
    guard f >= 0 else { throw LibraryIssue.unavailable }
    let handle = FileHandle(fileDescriptor:f,closeOnDealloc:true)
    defer { try? handle.close() }
    let publication = LibraryWriter.Publication(
      root: library.location, path: path, parent: fd, temp: temp, name: name, file: handle
    ) { try verifyContents(handle) }
    let published = try publication.publish(using: create) {
      try write(handle, asset.data)
      try handle.synchronize()
    }
    if !published { try verifyExisting() }
    do {
      try complete(name)
    } catch {
      // Rollback can run after revocation, and only acts on a file created by this transaction.
      if published {
        let current = try? LibraryWriter.read(fd, note)
        var entry = stat()
        let noteGone = fstatat(fd, note, &entry, AT_SYMLINK_NOFOLLOW) == -1 && errno == ENOENT
        if noteGone || current.map({ !String(decoding: $0, as: UTF8.self).contains("\naudio_file: \(name)\n") }) == true {
          rollbackAsset(fd, name: name, file: handle) { try verifyContents(handle) }
        }
      }
      throw error
    }
    return name
  }

  private static func rollbackAsset(_ dir: Int32, name: String, file: FileHandle,
                                    verify: () throws -> Void) {
    let recovery = ".spark2-" + UUID().uuidString + ".part"
    guard LibraryWriter.ownsStage(dir, name, file: file.fileDescriptor),
          (try? verify()) != nil,
          LibraryWriter.ownsStage(dir, name, file: file.fileDescriptor),
          renameatx_np(dir, name, dir, recovery, UInt32(RENAME_EXCL)) == 0 else { return }
    if LibraryWriter.ownsStage(dir, recovery, file: file.fileDescriptor),
       (try? verify()) != nil,
       LibraryWriter.ownsStage(dir, recovery, file: file.fileDescriptor) {
      _ = unlinkat(dir, recovery, 0)
    } else {
      _ = renameatx_np(dir, recovery, dir, name, UInt32(RENAME_EXCL))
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
    if let reply = response as? HTTPURLResponse, [301, 302, 303, 307, 308].contains(reply.statusCode),
       let place = reply.value(forHTTPHeaderField: "Location").flatMap({ URL(string: $0, relativeTo: url)?.absoluteURL }) {
      throw MediaMoved(url: place)
    }
    if let status = (response as? HTTPURLResponse)?.statusCode, status == 429 || status >= 500 {
      throw LibraryWriter.Failure("下载地址暂时不可用（HTTP \(status)）。", isTransient: true)
    }
    guard (response as? HTTPURLResponse)?.statusCode == 200,
      response.expectedContentLength <= limit,
      let mime = response.mimeType.map(LibraryAsset.commonType), mime.hasPrefix(type),
      let ext = LibraryAsset.types.keys.sorted().first(where: { LibraryAsset.types[$0] == mime })
    else { throw LibraryWriter.Failure("附件类型、大小或下载地址不符合要求。") }
    var data = Data()
    for try await b in bytes {
      guard data.count < limit else { throw URLError(.dataLengthExceedsMaximum) }
      data.append(b)
    }
    return Asset(data: data, ext: ext)
  }

  typealias PictureFetch = @Sendable (URL, String, Int) async throws -> Asset

  struct SavedPictures {
    let text: String
    let missing: Int
    var notice: String? {
      missing > 0 ? "有 \(missing) 张正文图片没有保存到本地，已保留原地址。" : nil
    }
  }

  static func images(in text: String, origin: URL, path: String, library: LocalLibrary,
                     refresh: MissingPicture.Load = MissingPicture.loadBrandAsset,
                     fetch: PictureFetch = OfflineCapture.download) async throws -> SavedPictures {
    // One whose address was taken out before is not even fetched.
    let text = RemovedPictures.unwelcome(text, in: library.location.folder)
    let lines = text.split(separator:"\n", omittingEmptySubsequences:false)
    let weChat = SitePages.articleURL(origin) != nil
    let pictureLimit = weChat ? 64 : 12
    let initialRequestLimit = weChat ? 96 : 12
    var keys = [String](), variants = [String:[String]]()
    var references = [Int:[(Range<String.Index>, String, String)]]()
    var omitted = Set<String>()
    for block in pictureTextBlocks(lines) {
      let prose = text[lines[block.lowerBound].startIndex..<lines[block.upperBound - 1].endIndex]
      var code = inlineCodeSpans(prose)[...]
      for i in block {
        let raw = lines[i]
        for match in raw.matches(of: /!\[([^\]\n]*)\]\((?:<(https:\/\/[^>\n]+)>|(https:\/\/[^)\s]+))\)/) {
          code = code.drop(while: { $0.upperBound <= match.range.lowerBound })
          if let span = code.first, span.overlaps(match.range) { continue }
          let address = String(match.2 ?? match.3 ?? "")
          guard let url = URL(string:address), PagePictureSource.acceptsPicture(url, from:origin) else {continue}
          let key = PagePictureSource.key(address)
          if variants[key] == nil {
            guard keys.count < pictureLimit else { omitted.insert(key); continue }
            keys.append(key)
          }
          if variants[key, default:[]].count < 8, !variants[key, default:[]].contains(address) { variants[key, default:[]].append(address) }
          references[i, default:[]].append((match.range,key,String(match.1)))
        }
      }
    }
    var remaining = 24 * 1024 * 1024, requests = 0
    var assets = [String:Asset]()
    func fetchPicture(_ address: String, maximumRequests: Int) async throws -> Asset? {
      try Task.checkCancellation()
      guard remaining > 0, requests < maximumRequests, let url = URL(string: address),
            PagePictureSource.acceptsPicture(url, from: origin) else { return nil }
      requests += 1
      let limit = min(remaining, 6_000_000)
      guard let asset = try? await fetch(url, "image/", limit), asset.data.count <= limit else { return nil }
      remaining -= asset.data.count
      guard let mime = LibraryAsset.pictureKind(asset.data), LibraryAsset.types[asset.ext] == mime,
            let source = CGImageSourceCreateWithData(asset.data as CFData, nil),
            CGImageSourceGetStatus(source) == .statusComplete,
            CGImageSourceCreateThumbnailAtIndex(source, 0, [
              kCGImageSourceCreateThumbnailFromImageAlways: true, kCGImageSourceThumbnailMaxPixelSize: 64
            ] as CFDictionary) != nil else { return nil }
      return asset
    }

    let candidates = keys.map { ($0, PagePictureSource.candidates(variants[$0] ?? [])) }
    // Try every picture once before any fallback consumes the remaining request budget.
    for round in 0..<(candidates.map { $0.1.count }.max() ?? 0) {
      for (key, urls) in candidates where assets[key] == nil && round < urls.count {
        assets[key] = try await fetchPicture(urls[round], maximumRequests: initialRequestLimit)
      }
    }

    let expired = keys.filter { assets[$0] == nil && $0.hasPrefix("xhs/") }
    try Task.checkCancellation()
    if !expired.isEmpty, PagePictureSource.isRedNote(origin), remaining > 0,
       let html = try? await refresh(origin), html.count < remaining {
      remaining -= html.count
      let refreshed = PagePictureSource.redNotePictures(html, at: origin)
      // The first pass can use the entire initial request budget. Reserve one new
      // request per missing ID, while sharing the original byte budget.
      let maximumRequests = requests + expired.count
      for key in expired {
        guard let fresh = refreshed[key], variants[key]?.contains(fresh.absoluteString) == false else { continue }
        assets[key] = try await fetchPicture(fresh.absoluteString, maximumRequests: maximumRequests)
      }
    }

    try Task.checkCancellation()
    let aliases = PagePictureSource.duplicates(keys: keys, data: assets.mapValues(\.data))
    var names = [String:String]()
    let advertisements = Set(AdPictures.places(in: text, of: origin) { assets[PagePictureSource.key($0)]?.data }.map { PagePictureSource.key($0) })
    // What the person took out before does not come again.
    let unwanted = RemovedPictures.known(in: library.location.folder)
    let dropped = advertisements.union(assets.filter { unwanted.contains(SparkTransport.fingerprint($0.value.data)) }.keys)
    for key in keys where aliases[key] == nil && !dropped.contains(key) {
      try Task.checkCancellation()
      guard let asset = assets[key] else {continue}
      do {
        if weChat, path.split(separator: "/").dropLast().last?.wholeMatch(of: /[0-9]{4}/) != nil {
          guard let target = LibraryAsset.resolve("attachments/image.md", from: path) else { throw LibraryIssue.protected }
          let filename = try store(asset, at: target, library: library, stem: "image",
                                   create: .exclusive, createParents: true, write: writeBytes) { _ in }
          names[key] = "attachments/" + filename
        } else {
          try store(asset, at: path, library: library)
          names[key] = asset.name
        }
      }
      catch { try Task.checkCancellation() }
    }
    var result = [String](), previous: String?
    for (i, raw) in lines.enumerated() {
      var line = "", standalone: String?, cursor = raw.startIndex
      for (range,key,alt) in references[i] ?? [] {
        // A link around the picture goes with it.
        if dropped.contains(key) {
          var gone = range
          if raw[..<range.lowerBound].last == "[", let link = raw[range.upperBound...].prefixMatch(of: /\]\((?:<[^<>]*>|[^)\s]*)\)/) {
            gone = raw.index(before: range.lowerBound)..<link.range.upperBound
          }
          line += raw[cursor..<max(cursor, gone.lowerBound)]
          cursor = gone.upperBound
          continue
        }
        guard let name = names[aliases[key] ?? key] else { continue }
        if raw.trimmingCharacters(in:.whitespaces) == raw[range] { standalone = name }
        let replacement = "![\(alt)](<\(name)>)"
        line += raw[cursor..<range.lowerBound]
        line += replacement
        cursor = range.upperBound
      }
      line += raw[cursor...]
      if let standalone, previous == standalone { continue }
      if !line.trimmingCharacters(in:.whitespaces).isEmpty { previous = standalone }
      result.append(line)
    }
    let missing = keys.filter { names[aliases[$0] ?? $0] == nil && !dropped.contains($0) }.count + omitted.count
    return .init(text: result.joined(separator: "\n"), missing: missing)
  }

  /// Contiguous prose can contain a multiline code span. Blank lines and code blocks end it.
  private static func pictureTextBlocks(_ lines: [Substring]) -> [Range<Int>] {
    var blocks = [Range<Int>](), start: Int?
    var fence: Substring?
    for (i, raw) in lines.enumerated() {
      let trimmed = raw.drop(while: { $0 == " " })
      let inFence = fence != nil
      let indented = raw.hasPrefix("    ") || raw.hasPrefix("\t")
      if let marker = fence {
        if trimmed.hasPrefix(marker), trimmed.dropFirst(marker.count).allSatisfy({ $0 == marker.first || $0.isWhitespace }) {
          fence = nil
        }
      } else if !indented {
        let marker = trimmed.prefix(while: { $0 == trimmed.first })
        if marker.count >= 3,
           marker.first == "~" || marker.first == "`" && !trimmed.dropFirst(marker.count).contains("`") {
          fence = marker
        }
      }
      if inFence || fence != nil || trimmed.isEmpty || indented {
        if let first = start { blocks.append(first..<i); start = nil }
      } else if start == nil {
        start = i
      }
    }
    if let start { blocks.append(start..<lines.count) }
    return blocks
  }

  /// An inline code delimiter closes only on a run with exactly the same number of backticks.
  private static func inlineCodeSpans(_ prose: Substring) -> [Range<String.Index>] {
    let runs = prose.ranges(of: /`+/)
    var following = [Int: Int](), nearest = [Int: Int]()
    for i in runs.indices.reversed() {
      let run = runs[i]
      let length = prose[run].utf8.count
      let backslashes = prose[..<run.lowerBound].reversed().prefix(while: { $0 == "\\" }).count
      let opener = length - backslashes % 2
      following[i] = nearest[opener]
      nearest[length] = i
    }
    var spans = [Range<String.Index>](), i = 0
    while i < runs.count {
      if let end = following[i] {
        spans.append(runs[i].lowerBound..<runs[end].upperBound)
        i = end + 1
      } else {
        i += 1
      }
    }
    return spans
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
    let embedded = (pdf.documentAttributes?[PDFDocumentAttribute.titleAttribute] as? String)?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
    let title = embedded.isEmpty ? PaperTitle.cover(pdf.page(at: 0)) ?? "" : embedded
    return (title, abstract + (text.isEmpty ? "未识别到文本层，请阅读 PDF 原件。" : text))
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
        "-o", file.path, "--",
        url.absoluteString,
      ], timeout: 300, youtube:.video)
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
    try await timedSubtitles(url).text
  }
  static func timedSubtitles(_ url: URL) async throws -> CaptionTimeline {
    let (binary,folder) = try videoTask(url)
    defer {try? FileManager.default.removeItem(at:folder)}
    return try await YouTubeCaptions.fetch(url,binary:binary,folder:folder)
  }
  static func readCaptions(in folder: URL, languages:[String] = ["zh-Hans","zh","en-orig","en"]) throws -> String {
    try readTimeline(in:folder,languages:languages).text
  }
  static func readTimeline(in folder: URL, languages:[String], format:String = "vtt") throws -> CaptionTimeline {
    guard ["vtt","srt"].contains(format) else {throw LibraryIssue.protected}
    let files = try FileManager.default.contentsOfDirectory(
      at: folder, includingPropertiesForKeys: nil)
    for lang in languages {
      guard let file = files.first(where: { $0.lastPathComponent == "video." + lang + "." + format }) else {continue}
      let info = try file.resourceValues(forKeys: [.fileSizeKey,.isRegularFileKey,.isSymbolicLinkKey])
      guard info.isRegularFile == true, info.isSymbolicLink != true, (info.fileSize ?? 0) < 8_000_000
      else { continue }
      let data = try Data(contentsOf:file)
      if let timeline=parseCaptionData(data,format:format) {return timeline}
    }
    throw LibraryWriter.Failure("字幕轨道存在，但未读到有效文本，请重试。")
  }

  static func parseCaptionData(_ data:Data,format:String) -> CaptionTimeline? {
      guard data.count < 8_000_000, let decoded = String(data:data,encoding:.utf8) else {return nil}
      let raw = decoded
        .replacingOccurrences(of:"\r\n",with:"\n")
        .trimmingCharacters(in:CharacterSet(charactersIn:"\u{FEFF}"))
      guard format == "srt" || raw.hasPrefix("WEBVTT") else {return nil}
      var output=[String]()
      var seconds=[Int]()
      var start = -1
      var cueEnd: Int?
      var lastCueEnd: Int?
      var comment = false
      for rawLine in raw.components(separatedBy:.newlines) {
        if rawLine.isEmpty {
          cueEnd = nil
          comment = false
          continue
        }
        if format == "vtt", cueEnd == nil,
           rawLine == "NOTE" || rawLine.hasPrefix("NOTE ") || rawLine.hasPrefix("NOTE\t") {
          comment = true
        }
        if comment {continue}
        let line=rawLine.trimmingCharacters(in:.whitespaces)
        if line.isEmpty {continue}
        if line.contains("-->") {
          cueEnd = nil
          if let timing = line.firstMatch(of:/^((?:\d+:)?[0-5]\d:[0-5]\d[.,]\d{3})\s+-->\s+((?:\d+:)?[0-5]\d:[0-5]\d[.,]\d{3})(?=\s|$)/),
             let parsedStart = CaptionTimeline.time(timing.1),
             let parsedEnd = CaptionTimeline.time(timing.2), parsedEnd >= parsedStart {
            start = parsedStart
            cueEnd = parsedEnd
          }
          continue
        }
        guard let cueEnd else {continue}
        // Preserve WebVTT voice annotations. A change of voice starts a turn.
        let value=line.replacingOccurrences(of:#"<v(?:\.[^ >]+)*\s+([^<>]{1,100})>"#,with:"&gt;&gt; $1: ",options:.regularExpression)
          .replacingOccurrences(of:"<[^>]+>",with:"",options:.regularExpression)
          .trimmingCharacters(in:.whitespaces)
        guard !value.isEmpty else {continue}
        lastCueEnd = max(lastCueEnd ?? cueEnd, cueEnd)
        if value != output.last {output.append(value);seconds.append(start)}
      }
      if !output.isEmpty {
        let original = Asset(data:data,ext:format,episodeTranscript:true)
        return CaptionTimeline(lines:output,seconds:seconds,original:original,lastCueEnd:lastCueEnd)
      }
      return nil
  }
}
