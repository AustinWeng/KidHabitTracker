import SwiftUI
import SwiftData

struct ProfilePickerView: View {
    let family: Family
    @Environment(AppState.self) private var appState
    @State private var showPINEntry = false
    @State private var selectedParent: UserProfile?

    private var children: [UserProfile] {
        family.profiles.filter { $0.role == .child }
    }

    private var parents: [UserProfile] {
        family.profiles.filter { $0.role == .parent }
    }

    var body: some View {
        VStack(spacing: 40) {
            Spacer()

            // App title
            VStack(spacing: 8) {
                Image(systemName: "star.fill")
                    .font(.system(size: 48))
                    .foregroundStyle(Color.starGold)
                Text("小星星養成")
                    .font(.largeTitle)
                    .fontWeight(.bold)
                Text("誰在使用？")
                    .font(.title3)
                    .foregroundStyle(.secondary)
            }

            Spacer()

            // Child avatars
            HStack(spacing: 32) {
                ForEach(children, id: \.id) { child in
                    Button {
                        appState.switchToChild(child)
                    } label: {
                        AvatarView(
                            name: child.name,
                            iconName: child.avatarName,
                            size: 100
                        )
                    }
                    .buttonStyle(.plain)
                }
            }

            Spacer()

            // Parent access
            if let parent = parents.first {
                Button {
                    appState.switchToParent(parent)
                } label: {
                    HStack(spacing: 8) {
                        Image(systemName: "lock.fill")
                            .font(.subheadline)
                        Text("家長管理")
                            .font(.headline)
                    }
                    .foregroundStyle(.white)
                    .padding(.horizontal, 24)
                    .padding(.vertical, 12)
                    .background(
                        Capsule()
                            .fill(Color.appPrimary)
                    )
                }
            }

            Spacer()
        }
        .frame(maxWidth: .infinity)
        .background(Color.appBackground)
        .sheet(isPresented: $showPINEntry) {
            if let parent = selectedParent {
                PINEntryView(
                    family: family,
                    parent: parent
                )
                .environment(appState)
            }
        }
    }
}

struct OnboardingView: View {
    @Environment(\.modelContext) private var modelContext

    var body: some View {
        VStack(spacing: 32) {
            Spacer()

            Image(systemName: "star.fill")
                .font(.system(size: 64))
                .foregroundStyle(Color.starGold)

            Text("小星星養成")
                .font(.largeTitle)
                .fontWeight(.bold)

            Text("幫助孩子養成好習慣")
                .font(.title3)
                .foregroundStyle(.secondary)

            Spacer()

            Button {
                DataSeeder.seedInitialData(in: modelContext)
            } label: {
                Text("開始使用")
                    .font(.headline)
                    .foregroundStyle(.white)
                    .frame(maxWidth: .infinity)
                    .padding(.vertical, 16)
                    .background(
                        RoundedRectangle(cornerRadius: 16)
                            .fill(Color.appPrimary)
                    )
            }
            .padding(.horizontal, 40)
        }
        .padding()
        .background(Color.appBackground)
    }
}
