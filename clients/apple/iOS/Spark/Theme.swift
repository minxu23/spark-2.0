import SwiftUI

extension Font {
    /// The text styles nearest to the visual guide: 29, 16 and 13 points at the default text size.
    static let pageTitle = Font.title.weight(.semibold)
    static let rowTitle = Font.callout.weight(.medium)
    static let meta = Font.footnote
}

struct PrimaryButton: ButtonStyle {
    @Environment(\.isEnabled) private var enabled

    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .font(.body.weight(.semibold))
            .frame(maxWidth: .infinity, minHeight: 50)
            .foregroundStyle(Color(.onControl))
            .background(Color(.control).opacity(enabled ? (configuration.isPressed ? 0.8 : 1) : 0.4),
                        in: RoundedRectangle(cornerRadius: 12))
    }
}

/// A short message with what to do next.
struct Note: View {
    let text: String
    var action: (title: String, run: () -> Void)?

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            Text(text).fixedSize(horizontal: false, vertical: true)
            if let action {
                Button(action.title, action: action.run).foregroundStyle(Color(.accent)).fontWeight(.medium).frame(minHeight: 44)
            }
        }
        .font(.callout)
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(12)
        .background(Color(.soft), in: RoundedRectangle(cornerRadius: 8))
    }
}

extension View {
    /// Simplified forms of the characters, whatever language the system uses. A sheet needs it again.
    func simplifiedChinese() -> some View {
        typesettingLanguage(.init(languageCode: .chinese, script: .hanSimplified))
    }
}
