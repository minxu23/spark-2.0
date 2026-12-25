/// What a page about a meeting is. A talk has none of these.
public enum MeetingRole: String, Sendable, CaseIterable {
    /// 「大会总结」.
    case overview
    /// The list of all talks.
    case index
    /// What several talks say about one theme.
    case theme
}
