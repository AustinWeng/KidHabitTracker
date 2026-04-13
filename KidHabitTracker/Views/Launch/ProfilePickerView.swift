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
                Text("乖寶寶任務集點")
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
    @State private var childNames: [String] = ["", ""]
    @FocusState private var focusedField: Int?

    private var validNames: [String] {
        childNames.map { $0.trimmingCharacters(in: .whitespaces) }.filter { !$0.isEmpty }
    }

    var body: some View {
        VStack(spacing: 28) {
            Spacer()

            Image(systemName: "star.fill")
                .font(.system(size: 64))
                .foregroundStyle(Color.starGold)

            Text("乖寶寶任務集點")
                .font(.largeTitle)
                .fontWeight(.bold)

            Text("幫助孩子養成好習慣")
                .font(.title3)
                .foregroundStyle(.secondary)

            Spacer()

            // Child name inputs
            VStack(spacing: 16) {
                Text("請輸入小孩的名字")
                    .font(.headline)

                ForEach(childNames.indices, id: \.self) { index in
                    HStack(spacing: 12) {
                        Image(systemName: "face.smiling")
                            .foregroundStyle(Color.appPrimary)
                        TextField("小孩 \(index + 1) 的名字", text: $childNames[index])
                            .textFieldStyle(.roundedBorder)
                            .focused($focusedField, equals: index)
                        if childNames.count > 1 {
                            Button {
                                childNames.remove(at: index)
                            } label: {
                                Image(systemName: "minus.circle.fill")
                                    .foregroundStyle(Color.appDanger)
                            }
                        }
                    }
                }

                if childNames.count < 4 {
                    Button {
                        childNames.append("")
                        focusedField = childNames.count - 1
                    } label: {
                        HStack(spacing: 4) {
                            Image(systemName: "plus.circle.fill")
                            Text("新增小孩")
                        }
                        .font(.subheadline)
                        .foregroundStyle(Color.appPrimary)
                    }
                }
            }
            .padding(.horizontal, 40)

            Spacer()

            Button {
                DataSeeder.seedInitialData(in: modelContext, childNames: validNames)
            } label: {
                Text("開始使用")
                    .font(.headline)
                    .foregroundStyle(.white)
                    .frame(maxWidth: .infinity)
                    .padding(.vertical, 16)
                    .background(
                        RoundedRectangle(cornerRadius: 16)
                            .fill(validNames.isEmpty ? Color.gray : Color.appPrimary)
                    )
            }
            .disabled(validNames.isEmpty)
            .padding(.horizontal, 40)
        }
        .padding()
        .background(Color.appBackground)
    }
}
