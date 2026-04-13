import SwiftUI

struct PINEntryView: View {
    let family: Family
    let parent: UserProfile
    @Environment(AppState.self) private var appState
    @Environment(\.dismiss) private var dismiss

    @State private var pin = ""
    @State private var showError = false
    @State private var attempts = 0

    var body: some View {
        NavigationStack {
            VStack(spacing: 32) {
                Spacer()

                Image(systemName: "lock.circle.fill")
                    .font(.system(size: 60))
                    .foregroundStyle(Color.appPrimary)

                Text("輸入家長 PIN")
                    .font(.title2)
                    .fontWeight(.semibold)

                // PIN dots
                HStack(spacing: 16) {
                    ForEach(0..<4, id: \.self) { index in
                        Circle()
                            .fill(index < pin.count ? Color.appPrimary : Color.gray.opacity(0.3))
                            .frame(width: 16, height: 16)
                    }
                }
                .padding(.vertical, 8)

                if showError {
                    Text("PIN 碼錯誤，請重試")
                        .font(.subheadline)
                        .foregroundStyle(Color.appDanger)
                }

                // Number pad
                LazyVGrid(columns: Array(repeating: GridItem(.flexible()), count: 3), spacing: 16) {
                    ForEach(1...9, id: \.self) { number in
                        PINButton(label: "\(number)") {
                            appendDigit("\(number)")
                        }
                    }
                    PINButton(label: "") { }
                        .hidden()
                    PINButton(label: "0") {
                        appendDigit("0")
                    }
                    PINButton(label: "⌫") {
                        deleteDigit()
                    }
                }
                .padding(.horizontal, 40)

                Spacer()

                Text("預設 PIN：0000")
                    .font(.caption)
                    .foregroundStyle(.tertiary)
            }
            .padding()
            .background(Color.appBackground)
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("取消") { dismiss() }
                }
            }
        }
    }

    private func appendDigit(_ digit: String) {
        guard pin.count < 4 else { return }
        pin += digit
        showError = false

        if pin.count == 4 {
            verifyPIN()
        }
    }

    private func deleteDigit() {
        guard !pin.isEmpty else { return }
        pin.removeLast()
        showError = false
    }

    private func verifyPIN() {
        if pin == family.parentPIN {
            appState.switchToParent(parent)
            dismiss()
        } else {
            showError = true
            pin = ""
            attempts += 1
        }
    }
}

struct PINButton: View {
    let label: String
    let action: () -> Void

    var body: some View {
        Button(action: action) {
            Text(label)
                .font(.title)
                .fontWeight(.medium)
                .frame(width: 72, height: 72)
                .background(
                    Circle()
                        .fill(Color(.systemBackground))
                        .shadow(color: .black.opacity(0.05), radius: 4, y: 2)
                )
        }
        .buttonStyle(.plain)
    }
}
