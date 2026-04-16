import SwiftUI
import SwiftData
import CloudKit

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

private enum OnboardingMode { case create, join }

struct OnboardingView: View {
    @Environment(\.modelContext) private var modelContext

    // MARK: Mode
    @State private var mode: OnboardingMode = .create

    // MARK: Create-mode state
    @State private var parentName = ""
    @State private var childNames: [String] = ["", ""]
    @FocusState private var focusedField: Int?

    // MARK: Join-mode state
    @State private var joinCode        = ""
    @State private var joinParentName  = ""
    @State private var isSearching     = false
    @State private var foundSnapshot: FamilySnapshotData?
    @State private var joinError: String?
    @State private var isJoining       = false

    // MARK: Helpers (create mode)
    private var validNames: [String] {
        childNames.map { $0.trimmingCharacters(in: .whitespaces) }.filter { !$0.isEmpty }
    }
    private var resolvedParentName: String {
        let t = parentName.trimmingCharacters(in: .whitespaces)
        return t.isEmpty ? "家長" : t
    }

    // MARK: Body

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

                // Mode picker
                Picker("", selection: $mode) {
                    Text("建立新家庭").tag(OnboardingMode.create)
                    Text("加入現有家庭").tag(OnboardingMode.join)
                }
                .pickerStyle(.segmented)
                .padding(.horizontal, 40)
                .onChange(of: mode) { _, _ in
                    // reset join state when switching
                    joinCode        = ""
                    joinParentName  = ""
                    foundSnapshot   = nil
                    joinError       = nil
                }

                Spacer(minLength: 4)

                if mode == .create {
                    createContent
                } else {
                    joinContent
                }
            }
            .padding()
        }
        .background(Color.appBackground)
    }

    // MARK: - Create content (unchanged)

    private var createContent: some View {
        VStack(spacing: 20) {
            // Parent name
            VStack(alignment: .leading, spacing: 12) {
                Text("家長名稱")
                    .font(.headline)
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
    }

    // MARK: - Join content

    private var joinContent: some View {
        VStack(spacing: 20) {
            // Code input row
            VStack(alignment: .leading, spacing: 8) {
                Text("家庭代碼")
                    .font(.headline)
                    .padding(.horizontal, 40)

                HStack(spacing: 10) {
                    TextField("輸入 6 位代碼", text: $joinCode)
                        .textFieldStyle(.roundedBorder)
                        .autocorrectionDisabled()
                        .textInputAutocapitalization(.characters)
                        .onChange(of: joinCode) { _, v in
                            joinCode      = String(v.uppercased().prefix(6))
                            foundSnapshot = nil
                            joinError     = nil
                        }

                    Button("查詢") { searchFamily() }
                        .buttonStyle(.borderedProminent)
                        .disabled(joinCode.count < 6 || isSearching)
                }
                .padding(.horizontal, 40)
            }

            // Search indicator / error
            if isSearching {
                ProgressView("查詢中…")
                    .padding(.top, 4)
            }
            if let err = joinError {
                Text(err)
                    .font(.caption)
                    .foregroundStyle(Color.appDanger)
                    .multilineTextAlignment(.center)
                    .padding(.horizontal, 40)
            }

            // Found-family preview + join form
            if let snap = foundSnapshot {
                VStack(alignment: .leading, spacing: 12) {
                    // Preview card
                    VStack(alignment: .leading, spacing: 6) {
                        Label("找到家庭：\(snap.familyName)", systemImage: "house.fill")
                            .font(.headline)
                        let names = snap.children.map { $0.name }.joined(separator: "、")
                        Text("共 \(snap.children.count) 位小孩：\(names)")
                            .font(.subheadline)
                            .foregroundStyle(.secondary)
                    }
                    .padding()
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .background(
                        RoundedRectangle(cornerRadius: 12)
                            .fill(Color.appPrimary.opacity(0.08))
                            .overlay(
                                RoundedRectangle(cornerRadius: 12)
                                    .stroke(Color.appPrimary.opacity(0.25), lineWidth: 1)
                            )
                    )

                    // Parent name for this device
                    VStack(alignment: .leading, spacing: 8) {
                        Text("你的名字（選填）")
                            .font(.headline)
                        HStack(spacing: 12) {
                            Image(systemName: "person.fill")
                                .foregroundStyle(Color.appPrimary)
                            TextField("家長名稱", text: $joinParentName)
                                .textFieldStyle(.roundedBorder)
                        }
                    }

                    // Join button
                    Button {
                        joinFamily()
                    } label: {
                        HStack(spacing: 8) {
                            if isJoining {
                                ProgressView().tint(.white).controlSize(.small)
                            }
                            Text("加入家庭")
                        }
                        .font(.headline)
                        .foregroundStyle(.white)
                        .frame(maxWidth: .infinity)
                        .padding(.vertical, 16)
                        .background(
                            RoundedRectangle(cornerRadius: 16)
                                .fill(isJoining ? Color.gray : Color.appPrimary)
                        )
                    }
                    .disabled(isJoining)
                }
                .padding(.horizontal, 40)
                .padding(.bottom, 20)
            }
        }
    }

    // MARK: - Actions

    private func searchFamily() {
        let code = joinCode.uppercased().trimmingCharacters(in: .whitespaces)
        guard code.count == 6 else { return }
        isSearching   = true
        joinError     = nil
        foundSnapshot = nil
        Task {
            do {
                let snap = try await CloudKitSyncService.shared.fetchSnapshot(code: code)
                isSearching   = false
                foundSnapshot = snap
            } catch let ckError as CKError where ckError.code == .serverRejectedRequest {
                isSearching = false
                joinError   = "雲端服務設定中，請稍後再試"
            } catch {
                isSearching = false
                joinError   = "找不到此家庭代碼，請確認代碼是否正確"
            }
        }
    }

    private func joinFamily() {
        guard let snapshot = foundSnapshot else { return }
        isJoining = true
        let code  = joinCode.uppercased()
        let name  = joinParentName.trimmingCharacters(in: .whitespaces)

        // 1. Create a bare Family. Inherit the existing PIN hash (+ salt)
        //    from the snapshot so Join does NOT silently reset the parent PIN
        //    to "0000" — otherwise anyone who discovers the 6-char family code
        //    could gain parent-mode access. Fall back to "0000" only when the
        //    snapshot came from a pre-1.5(4) client that didn't carry the PIN.
        let family = Family(name: snapshot.familyName, parentPIN: "0000")
        if let hash = snapshot.parentPINHash, !hash.isEmpty {
            family.parentPIN = hash
            family.parentPINSalt = snapshot.parentPINSalt ?? ""
        }
        modelContext.insert(family)

        // 2. Create the joining parent (they can change the PIN in Settings)
        let parent = UserProfile(
            family: family,
            name: name.isEmpty ? "家長" : name,
            role: .parent,
            avatarName: "person.fill"
        )
        modelContext.insert(parent)

        // 3. Populate with snapshot data (children, templates, rewards, levels)
        do {
            try applyFamilySnapshot(snapshot, family: family, profiles: [], into: modelContext)
        } catch {
            isJoining = false
            joinError = "套用家庭資料時發生錯誤，請重試"
            modelContext.delete(family)
            return
        }

        // 4. Persist family code so future syncs use the same shared record
        UserDefaults.standard.set(code, forKey: "familyCode")

        // 5. Upload so this device's data is immediately reflected in the shared record
        CloudKitSyncService.shared.syncNow(family: family, profiles: [parent])

        isJoining = false
        // ContentView will automatically navigate to ProfilePickerView
        // because the @Query families array is now non-empty.
    }
}
