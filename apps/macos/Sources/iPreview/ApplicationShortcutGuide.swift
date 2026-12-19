import SwiftUI

struct ApplicationShortcutGuide: View {
    var body: some View {
        VStack(alignment: .leading, spacing: 5) {
            Text("全部快捷键")
                .fontWeight(.semibold)
                .foregroundStyle(.primary)
                .accessibilityAddTraits(.isHeader)
            ScrollView(.vertical) {
                VStack(alignment: .leading, spacing: 6) {
                    ForEach(ShortcutGroup.allCases, id: \.self) { group in
                        VStack(alignment: .leading, spacing: 2) {
                            Text(group.rawValue)
                                .fontWeight(.medium)
                                .foregroundStyle(.primary)
                                .accessibilityAddTraits(.isHeader)
                            let entries = group.actions.map { "\($0.label) \($0.definition.title)" }
                            Text((entries + [group.fixedKeys].compactMap { $0 }).joined(separator: " · "))
                                .fixedSize(horizontal: false, vertical: true)
                        }
                    }
                }
                .frame(maxWidth: .infinity, alignment: .leading)
                .padding(.trailing, 8)
            }
            .frame(height: 111)
            .accessibilityLabel("iPreview 全部快捷键")
            .accessibilityIdentifier("application-shortcut-guide")
        }
        .padding(.leading, 4)
    }
}
