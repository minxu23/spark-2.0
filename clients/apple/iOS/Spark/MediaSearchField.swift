import SwiftUI

struct MediaSearchField: View {
    let title: String
    @Binding var words: String

    var body: some View {
        HStack(spacing: 8) {
            Image(.search).accessibilityHidden(true).foregroundStyle(Color.tone(.muted))
            TextField(title, text: $words).autocorrectionDisabled().textInputAutocapitalization(.never).submitLabel(.search)
            if !words.isEmpty { Button("清除", systemImage: "xmark.circle.fill") { words = "" }.labelStyle(.iconOnly).buttonStyle(.plain).foregroundStyle(Color.tone(.muted)) }
        }
        .padding(.horizontal, 16).frame(minHeight: 44)
        .background(Color.tone(.side), in: Capsule())
        .plainRow().listRowInsets(EdgeInsets(top: 14, leading: 21, bottom: 0, trailing: 21))
    }
}
