import AIEnvCore
import SwiftUI

struct EnvironmentView: View {
    @Bindable var store: AppStore

    var body: some View {
        VStack(spacing: 0) {
            headerBar
            Divider()
            Group {
                switch store.selectedEnvironmentTab {
                case .tools:
                    ToolsView(store: store)
                case .compare:
                    CompareView(store: store)
                case .cleanup:
                    cleanupAndInstructionsView
                }
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
        }
        .navigationTitle("Environment")
    }

    private var headerBar: some View {
        HStack(spacing: 14) {
            Picker("Environment Workspace", selection: $store.selectedEnvironmentTab) {
                ForEach(EnvironmentTab.allCases) { tab in
                    Text(tab.rawValue).tag(tab)
                }
            }
            .pickerStyle(.segmented)
            .frame(maxWidth: 480)

            Spacer()

            let userIssues = store.userDiagnostics.count
            let dupCount = store.centralizationReport.identicalDuplicateCount + store.centralizationReport.divergedDuplicateCount
            if userIssues > 0 || dupCount > 0 {
                HStack(spacing: 8) {
                    if userIssues > 0 {
                        Button {
                            store.openCleanup(subTab: .diagnostics)
                        } label: {
                            StatusBadge(text: "\(userIssues) Diagnostic(s)", color: .orange)
                        }
                        .buttonStyle(.plain)
                    }
                    if dupCount > 0 {
                        Button {
                            store.openCleanup(subTab: .centralize)
                        } label: {
                            StatusBadge(text: "\(dupCount) Skill Dupe(s)", color: .teal)
                        }
                        .buttonStyle(.plain)
                    }
                }
            }
        }
        .padding(.horizontal, 20)
        .padding(.vertical, 10)
        .background(.bar)
    }

    private var cleanupAndInstructionsView: some View {
        VStack(spacing: 0) {
            HStack(spacing: 12) {
                Picker("Cleanup Mode", selection: $store.selectedCleanupSubTab) {
                    ForEach(CleanupSubTab.allCases) { sub in
                        Text(sub.rawValue).tag(sub)
                    }
                }
                .pickerStyle(.segmented)
                .frame(maxWidth: 560)

                Spacer()
            }
            .padding(.horizontal, 20)
            .padding(.vertical, 10)

            Divider()

            Group {
                switch store.selectedCleanupSubTab {
                case .diagnostics:
                    ScopesCleanupView(store: store, mode: .diagnostics)
                case .centralize:
                    ScopesCleanupView(store: store, mode: .centralize)
                case .instructions:
                    AssessView(store: store)
                }
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
        }
    }
}
