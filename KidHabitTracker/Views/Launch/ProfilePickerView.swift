import SwiftUI
import SwiftData
import AuthenticationServices

struct ProfilePickerView: View {
    let family: Family
    @Environment(AppState.self) private var appState
    /// Set when the parent button is tapped; drives the PIN sheet presentation
    /// and avoids the blank-cover race seen when pairing `Bool` with `if let`
    /// inside the cover closure.
    @State private var pendingParent: ParentHandle?

    private var children: [UserProfile] {
        (family.profiles ?? []).filter { $0.role == .child }
    }

    private var parentProfile: UserProfile? {
        (family.profiles ?? []).first { $0.role == .parent }
    }

    var body: some View {
        VStack(spacing: 40) {
            Spacer()

            // App title
            VStack(spacing: 8) {
                Image(systemName: "star.fill")
                    .font(.system(size: 48))
                    .foregroundStyle(Color.starGold)
                Text("點點任務")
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
                            size: 100,
                            imageData: child.avatarImageData
                        )
                    }
                    .buttonStyle(.plain)
                }
            }

            Spacer()

            // Parent access
            if parentProfile != nil {
                Button {
                    guard let parent = parentProfile else { return }
                    pendingParent = ParentHandle(profile: parent)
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
        .fullScreenCover(item: $pendingParent) { handle in
            PINEntryView(family: family, parent: handle.profile)
                .environment(appState)
        }
    }
}

/// Identifiable wrapper so `fullScreenCover(item:)` can drive PIN entry
/// without nil-race between `showPINEntry = true` and `pinnedParent` not yet
/// being observed — which showed up as a blank cover in Build 8.
struct ParentHandle: Identifiable {
    let id = UUID()
    let profile: UserProfile
}

struct OnboardingView: View {
    @Environment(\.modelContext) private var modelContext
    @State private var parentName = ""
    @State private var appleSignInDone = false
    @State private var appleSignInError: String?
    @State private var childNames: [String] = ["", ""]
    @FocusState private var focusedField: Int?

    private var validNames: [String] {
        childNames.map { $0.trimmingCharacters(in: .whitespaces) }.filter { !$0.isEmpty }
    }

    private var resolvedParentName: String {
        let trimmed = parentName.trimmingCharacters(in: .whitespaces)
        return trimmed.isEmpty ? "家長" : trimmed
    }

    var body: some View {
        ScrollView {
            VStack(spacing: 28) {
                Spacer(minLength: 20)

                Image(systemName: "star.fill")
                    .font(.system(size: 64))
                    .foregroundStyle(Color.starGold)

                Text("點點任務")
                    .font(.largeTitle)
                    .fontWeight(.bold)

                Text("幫助孩子養成好習慣")
                    .font(.title3)
                    .foregroundStyle(.secondary)

                Spacer(minLength: 8)

                // Parent name
                VStack(alignment: .leading, spacing: 12) {
                    Text("家長名稱")
                        .font(.headline)

                    if !appleSignInDone {
                        SignInWithAppleButton(.signIn) { request in
                            request.requestedScopes = [.fullName]
                        } onCompletion: { result in
                            switch result {
                            case .success(let auth):
                                if let credential = auth.credential as? ASAuthorizationAppleIDCredential,
                                   let fullName = credential.fullName {
                                    let given = fullName.givenName ?? ""
                                    let family = fullName.familyName ?? ""
                                    let combined = "\(family)\(given)".trimmingCharacters(in: .whitespaces)
                                    if !combined.isEmpty { parentName = combined }
                                }
                                appleSignInError = nil
                                appleSignInDone = true
                            case .failure(let error):
                                let nsError = error as NSError
                                if nsError.code == ASAuthorizationError.canceled.rawValue {
                                    // User cancelled; don't hide the button or show an error
                                    appleSignInError = nil
                                } else {
                                    appleSignInError = "Apple 登入無法使用，請在下方手動輸入名字。"
                                    appleSignInDone = true
                                }
                            }
                        }
                        .frame(height: 50)
                        .cornerRadius(8)

                        Text("或手動輸入")
                            .font(.caption)
                            .foregroundStyle(.secondary)
                            .frame(maxWidth: .infinity, alignment: .center)
                    }

                    if let appleSignInError {
                        Text(appleSignInError)
                            .font(.caption)
                            .foregroundStyle(Color.appDanger)
                            .frame(maxWidth: .infinity, alignment: .center)
                    }

                    HStack(spacing: 12) {
                        Image(systemName: "person.fill")
                            .foregroundStyle(Color.appPrimary)
                        TextField("你的名字（選填）", text: $parentName)
                            .textFieldStyle(.roundedBorder)
                    }
                }
                .padding(.horizontal, 40)

                // Child name inputs
                VStack(alignment: .leading, spacing: 12) {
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

                Spacer(minLength: 8)

                Button {
                    DataSeeder.seedInitialData(
                        in: modelContext,
                        childNames: validNames,
                        parentName: resolvedParentName
                    )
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
                .padding(.bottom, 20)
            }
            .padding()
        }
        .background(Color.appBackground)
    }
}
