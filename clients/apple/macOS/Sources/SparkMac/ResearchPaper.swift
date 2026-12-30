import Foundation

/// Read-only recovery of a Markdown paper with stray C0 bytes from PDF formula
/// extraction. Never repair bytes, infer a missing symbol or save a reconstructed note.
enum ResearchPaper {
  static func isPaperPath(_ path: String) -> Bool {
    let parent = (path as NSString).deletingLastPathComponent
    return (parent == "Spark/论文" || parent == "论文" || path.hasPrefix("高价值论文/"))
      && path.lowercased().hasSuffix(".md")
  }

  private static func controls(_ text: String) -> Int {
    text.utf8.reduce(0) { count, b in
      count + (b < 32 && b != 9 && b != 10 && b != 13 ? 1 : 0)
    }
  }

  static func recover(_ entry: LibraryPreview.Entry, text: String) -> Article? {
    guard isPaperPath(entry.relative),
      text.utf8.count >= 4096, text.contains("\0"), !text.contains("\u{fffd}"),
      controls(text) <= min(64, text.utf8.count / 1000) else { return nil }
    let normalized = text.replacingOccurrences(of: "\r\n", with: "\n")
    var paper = Article.local(entry, text: text)
    guard controls(paper.summary) == 0 else { return nil }
    let body: Int
    if entry.relative.hasPrefix("高价值论文/") {
      // Older paper exports lack a PDF field. Require an intact heading, author
      // block, abstract and bibliography before allowing any paragraphs through.
      let lead = String(normalized.prefix(4096))
      guard lead.hasPrefix("## "), controls(lead) == 0,
        let author = lead.range(of: "\n### "),
        lead[author.upperBound...].range(of: "abstract", options: .caseInsensitive) != nil,
        normalized.dropFirst(4096).range(of: "references", options: .caseInsensitive) != nil
      else { return nil }
      body = -1
    } else {
      guard normalized.hasPrefix("---\n"), let start = normalized.range(of: "\n## 正文\n"),
        controls(String(normalized[..<start.upperBound])) == 0,
        paper.kind == "论文", let pdf = paper.documents.first?.pdf, pdf.hasPrefix("attachments/"),
        pdf.lowercased().hasSuffix(".pdf"), !pdf.contains(".."),
        let heading = paper.sections.firstIndex(of: "## 正文") else { return nil }
      body = heading
    }
    var retained = 0, omitted = 0
    for n in paper.sections.indices where n > body {
      let section = paper.sections[n]
      if controls(section) > 0 {
        // Keep original paragraph IDs and force a passage break at each omission.
        omitted += section.utf8.count
        paper.sections[n] = ""
      } else {
        retained += section.utf8.count
      }
    }
    guard omitted > 0, retained >= 3 * omitted, retained >= 2048 else { return nil }
    paper.originals = [:]
    paper.documents[0].markdown = ""
    paper.excerpts = []
    return paper
  }
}
