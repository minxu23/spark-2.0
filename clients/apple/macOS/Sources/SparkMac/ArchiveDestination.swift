import Foundation
import Darwin
import UniformTypeIdentifiers

extension LibraryWriter {
    // macOS treats domains such as sample.app as packages. The library scanner
    // must never traverse packages, so change only the on-disk separator.
    static func sourceDirectory(_ name: String) -> String {
        guard let dot = name.lastIndex(of: ".") else { return name }
        let suffix = String(name[name.index(after: dot)...]).lowercased()
        guard !suffix.isEmpty,
              suffix == "app" || UTType.types(tag: suffix, tagClass: .filenameExtension,
                                              conformingTo: .package).contains(where: { $0.isDeclared })
        else { return name }
        return String(name[..<dot]) + "_" + name[name.index(after: dot)...]
    }

    struct ArchiveDestination {
        let library: LocalLibrary
        fileprivate let stem: String
        /// Where it comes from and when, which tell it from another of the same name.
        fileprivate let source: String
        fileprivate let date: Date

        var path: String { free(identity: stem) ?? names(identity: stem)[0] }

        func create(_ text: String, rename: Exchange = .exclusive) throws -> String {
            var lost = Set<String>()
            while true {
                try Task.checkCancellation()
                guard let candidate = free(identity: text, besides: lost) else { throw DistinctName.taken() }
                var lostExclusiveCreate = false
                let exclusive = Exchange { dir, staged, destination in
                    let result = try rename.perform(dir, staged, destination)
                    if result != 0 { lostExclusiveCreate = errno == EEXIST }
                    return result
                }
                do {
                    try LibraryWriter.write(library.location, path: candidate, text: text, rename: exclusive)
                    return candidate
                } catch is Failure where lostExclusiveCreate || LibraryWriter.occupied(library.location, candidate) {
                    // The entry may have appeared before the writer's preflight or at the rename.
                    lost.insert(candidate)
                }
            }
        }

        private func names(identity: String) -> [String] {
            DistinctName.candidates(stem, source: source, time: date, identity: identity)
        }

        private func free(identity: String, besides lost: Set<String> = []) -> String? {
            names(identity: identity).first {
                !lost.contains($0) && library.records[$0] == nil && !LibraryWriter.occupied(library.location, $0)
            }
        }

    }

    static func occupied(_ location: LibraryLocation, _ path: String) -> Bool {
        // `directory` only takes a Markdown name, and a folder or an archive can hold the name too.
        var parts = path.components(separatedBy: "/")
        guard let name = parts.popLast(), !name.isEmpty,
              let (dir, _) = try? LibraryWriter.directory(location, (parts + ["x.md"]).joined(separator: "/"), create: false) else {
            return false
        }
        defer { try? dir.close() }
        var entry = stat()
        return fstatat(dir.fileDescriptor, name, &entry, AT_SYMLINK_NOFOLLOW) == 0
    }

    static func path(_ library: LocalLibrary, kind: String, title: String,
                     source: String = "", reportType: String = "", date: Date = Date()) -> String {
        archiveDestination(library, kind: kind, title: title, source: source, reportType: reportType, date: date).path
    }

    /// Manual captures are dated locally. New reports live inside the selected
    /// library, even when an older sibling output directory is still readable.
    static func archiveDestination(_ library: LocalLibrary, kind: String, title: String,
                                   source: String = "", reportType: String = "", date: Date = Date()) -> ArchiveDestination {
        let stamp = dayStamp(date), year = String(stamp.prefix(4))
        let folder: String
        switch kind {
        case "剪藏", "随手记", "论文": folder = kind + "/" + year
        case "报告": folder = reportType == "专题研究" ? "报告/专题研究" : "报告/复盘"
        case "简报": folder = "报告/简报"
        case "会议": folder = kind + "/" + (conferenceDirectory(source) ?? "手动收录")
        case "信息", "播客":
            let name = component(source, fallback: "手动收录")
            let reserved = LocalLibrary.excluded(name) || name == "简报"
            folder = kind + "/" + (reserved ? "手动收录" : sourceDirectory(name))
        default: folder = "笔记"
        }
        let stem = library.prefix + folder + "/" + datedArchiveStem(title, day: stamp, category: kind)
        return ArchiveDestination(library: library, stem: stem, source: source, date: date)
    }

    /// The day in a file name: 20261226.
    static func dayStamp(_ date: Date) -> String {
        let day = Calendar(identifier: .gregorian).dateComponents([.year, .month, .day], from: date)
        return String(format: "%04d%02d%02d", day.year!, day.month!, day.day!)
    }

    /// Collected content is named by the day it was published. A page that says nothing usable gives the day it was collected.
    static func contentDay(_ published: String, now: Date = Date()) -> Date {
        guard let date = Article.contentDate(["published": published], ""), date <= now.addingTimeInterval(172_800),
              date > Date(timeIntervalSince1970: 0) else { return now }
        return date
    }

    static func conferenceDirectory(_ source: String) -> String? {
        let parts = source.components(separatedBy: "/").map { $0.trimmingCharacters(in: .whitespaces) }
        guard parts.allSatisfy(Subscription.validArchiveComponent) else { return nil }
        let names = parts.map { component($0, fallback: "") }
        guard names.allSatisfy({ Subscription.validArchiveComponent($0) && $0 != "简报" }) else { return nil }
        return names.map(sourceDirectory).joined(separator: "/")
    }

    static func datedArchiveStem(_ title: String, day: String, category: String = "") -> String {
        var name = title.trimmingCharacters(in: .whitespacesAndNewlines)
        if name.lowercased().hasSuffix(".md") { name = String(name.dropLast(3)) }
        if let prefix = name.prefixMatch(of: /([0-9]{4})[-.]?([0-9]{2})[-.]?([0-9]{2})(?:[_\s]+|$)/),
           "\(prefix.1)\(prefix.2)\(prefix.3)" == day {
            name.removeSubrange(prefix.range)
        }
        return day + "_" + component(name, fallback: "未命名", podcast: category == "播客")
    }

    private static func component(_ raw: String, fallback: String, podcast: Bool = false) -> String {
        let illegal = CharacterSet.controlCharacters.union(.init(charactersIn: "\\/:*?\"<>|#^[]\u{200B}"))
        let clean = raw.components(separatedBy: illegal).joined(separator: " ")
            .split(whereSeparator: \.isWhitespace).joined(separator: " ")
            .trimmingCharacters(in: CharacterSet(charactersIn: ". "))
        var result = ""
        for scalar in clean.unicodeScalars.prefix(podcast ? 80 : 60) {
            guard result.utf8.count + scalar.utf8.count <= (podcast ? 240 : 210) else { break }
            result.unicodeScalars.append(scalar)
        }
        return result.isEmpty ? fallback : result.trimmingCharacters(in: .whitespaces)
    }

    static func periodPath(_ library: LocalLibrary, weekly: Bool, stamp: String) -> String {
        let day = stamp.replacingOccurrences(of: "-", with: "")
        return library.prefix + (weekly ? "报告/复盘/\(day)_周复盘.md" : "报告/简报/\(day)_今日简报.md")
    }

    /// Where an edition was written before the names changed. Only used to find it.
    static func earlierPeriodPath(_ library: LocalLibrary, weekly: Bool, stamp: String) -> String {
        let day = stamp.replacingOccurrences(of: "-", with: "")
        return library.prefix + (weekly ? "报告/复盘/本周复盘_\(day).md" : "报告/简报/\(day) 信息简报.md")
    }

    // Reconstruct the old name only to locate existing editions. Never rename a user's notes.
    static func priorPeriodPath(_ library: LocalLibrary, weekly: Bool, title: String) -> String {
        let folder = weekly && library.prefix == "Spark/" ? "output/复盘/" :
            library.prefix + (weekly ? "报告/" : "简报/")
        return folder + hash("period." + title).prefix(16) + " " + title + ".md"
    }
}
