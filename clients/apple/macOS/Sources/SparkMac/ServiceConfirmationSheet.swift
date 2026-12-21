import SwiftUI

struct ServiceConfirmationSheet: View {
    struct Field {
        let name: String
        let value: String
    }

    let title: String
    let fields: [Field]
    let note: String
    let confirmTitle: String
    let cancel: () -> Void
    let confirm: () -> Void

    var body: some View {
        VStack(alignment:.leading, spacing:16) {
            Text(title).font(.title2.bold()).accessibilityAddTraits(.isHeader)
            VStack(alignment:.leading, spacing:10) {
                ForEach(fields.indices, id:\.self) { index in
                    let field = fields[index]
                    VStack(alignment:.leading, spacing:3) {
                        Text(field.name).font(.caption).foregroundStyle(Theme.muted)
                        Text(verbatim:field.value).fixedSize(horizontal:false, vertical:true)
                    }
                    .accessibilityElement(children:.combine)
                }
            }
            .frame(maxWidth:.infinity, alignment:.leading)
            .padding(12)
            .background(Theme.sidebar, in:RoundedRectangle(cornerRadius:8))
            Text(note).font(.callout).foregroundStyle(Theme.muted)
                .fixedSize(horizontal:false, vertical:true)
            HStack {
                Spacer()
                Button("取消", role:.cancel, action:cancel)
                    .buttonStyle(.bordered)
                    .keyboardShortcut(.defaultAction)
                Button(confirmTitle, action:confirm)
                    .buttonStyle(.borderedProminent)
                    .tint(PaletteSelection.app.value.controlColor)
            }
        }
        .padding(20)
        .frame(minWidth:340, idealWidth:480, maxWidth:540, alignment:.leading)
        .background(Theme.paper)
        .onExitCommand(perform:cancel)
    }
}
