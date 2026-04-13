import SwiftUI
import SwiftData

@main
struct KidHabitTrackerApp: App {
    @State private var appState = AppState()

    var body: some Scene {
        WindowGroup {
            ContentView()
                .environment(appState)
        }
        .modelContainer(for: [
            Family.self,
            UserProfile.self,
            TaskTemplate.self,
            TaskAssignment.self,
            TaskInstance.self,
            Reward.self,
            RewardRedemption.self,
            StreakRecord.self,
            Achievement.self,
        ])
    }
}

struct ContentView: View {
    @Environment(AppState.self) private var appState
    @Environment(\.modelContext) private var modelContext
    @Query private var families: [Family]

    var body: some View {
        Group {
            if families.isEmpty {
                OnboardingView()
            } else if appState.currentProfile == nil {
                ProfilePickerView(family: families[0])
            } else if appState.isParentMode {
                ParentTabView()
            } else {
                ChildTabView()
            }
        }
        .animation(.easeInOut, value: appState.currentProfile?.id)
        .onAppear {
            if families.isEmpty {
                DataSeeder.seedInitialData(in: modelContext)
            } else {
                TaskSchedulerService.generateTodaysTasks(
                    in: modelContext,
                    for: families[0]
                )
            }
        }
    }
}
