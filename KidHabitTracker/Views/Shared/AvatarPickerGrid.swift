import SwiftUI

/// Canonical list of kid-safe avatar SF Symbols used across the app.
/// Kept in one place so parent-side and child-side pickers stay in sync.
enum ChildAvatarCatalog {
    static let options: [String] = [
        "figure.child", "face.smiling.inverse", "star.circle.fill",
        "heart.circle.fill", "moon.circle.fill", "sun.max.circle.fill",
        "sparkles", "pawprint.circle.fill"
    ]
}

struct AvatarPickerGrid: View {
    let options: [String]
    @Binding var selection: String
    var columns: Int = 4

    var body: some View {
        LazyVGrid(
            columns: Array(repeating: GridItem(.flexible()), count: columns),
            spacing: 16
        ) {
            ForEach(options, id: \.self) { avatar in
                Button {
                    selection = avatar
                } label: {
                    Image(systemName: avatar)
                        .font(.title)
                        .frame(width: 56, height: 56)
                        .background(
                            Circle()
                                .fill(selection == avatar ? Color.appPrimary.opacity(0.2) : Color.gray.opacity(0.1))
                        )
                        .overlay(
                            Circle()
                                .stroke(selection == avatar ? Color.appPrimary : Color.clear, lineWidth: 2)
                        )
                }
                .buttonStyle(.plain)
            }
        }
        .padding(.vertical, 8)
    }
}
