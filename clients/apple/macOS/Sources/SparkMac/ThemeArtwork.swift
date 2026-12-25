import AppKit
import SwiftUI

struct ThemeArtwork: View {
    let palette: AppPalette
    @MainActor static let images: [AppPalette:NSImage] = {
        var result: [AppPalette:NSImage] = [:]
        for p in AppPalette.allCases {
            if let file = Bundle.module.url(forResource: p.title, withExtension: "png", subdirectory: "ThemeArt") {
                result[p] = NSImage(contentsOf: file)
            }
        }
        return result
    }()

    var body: some View {
        GeometryReader { size in
            ZStack {
                Color(red: 0.05, green: 0.18, blue: 0.26)
                if let image = Self.images[palette] {
                    Image(nsImage: image).resizable().scaledToFill()
                        .frame(width: size.size.width, height: size.size.height, alignment: .trailing)
                        .clipped()
                }
                if let tint = palette.screenTint {
                    tint.blendMode(.screen)
                } else {
                    LinearGradient(colors: [.black.opacity(0.2), .clear], startPoint: .leading, endPoint: .trailing)
                }
            }.compositingGroup()
        }.accessibilityHidden(true)
    }
}
