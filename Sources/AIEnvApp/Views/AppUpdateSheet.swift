import AIEnvCore
import SwiftUI

struct AppUpdateSheet: View {
    @Bindable var store: AppStore
    @Environment(\.dismiss) private var dismiss

    @State private var errorMsg: String?

    var body: some View {
        let info = store.updateService.currentInstalledInfo()
        let result = store.updateCheckResult

        VStack(alignment: .leading, spacing: 16) {
            HStack(alignment: .center) {
                Image(systemName: "arrow.triangle.2.circlepath.circle.fill")
                    .font(.largeTitle)
                    .foregroundStyle(.blue)
                VStack(alignment: .leading, spacing: 3) {
                    Text("AIEnv App Updates")
                        .font(.title2.bold())
                    Text("Current: v\(info.version) (\(info.shortCommit)) • \(info.bundlePath)")
                        .font(.caption.monospaced())
                        .foregroundStyle(.secondary)
                        .lineLimit(1)
                }
                Spacer()
                statusBadge(result?.state)
            }

            Divider()

            VStack(alignment: .leading, spacing: 8) {
                Text("Source Repository: \(info.repoSlug)")
                    .font(.subheadline.weight(.medium))

                if let result {
                    if let latest = result.latestShortCommit {
                        Text("Remote main HEAD: \(latest) (checked \(result.checkedAt.formatted(date: .omitted, time: .shortened)))")
                            .font(.caption.monospaced())
                            .foregroundStyle(.secondary)
                    }
                    if case let .unknown(reason) = result.state {
                        Text(reason)
                            .font(.caption)
                            .foregroundStyle(.orange)
                    }
                }
            }

            if let commits = result?.recentCommits, !commits.isEmpty {
                VStack(alignment: .leading, spacing: 6) {
                    Text("Recent Commits on main")
                        .font(.headline)
                    ScrollView {
                        VStack(alignment: .leading, spacing: 6) {
                            ForEach(commits) { commit in
                                HStack(alignment: .top, spacing: 8) {
                                    Text(commit.shortSha)
                                        .font(.caption.monospaced())
                                        .foregroundStyle(.blue)
                                    Text(commit.message)
                                        .font(.callout)
                                        .lineLimit(2)
                                    Spacer()
                                }
                                .padding(8)
                                .background(Color(nsColor: .controlBackgroundColor), in: RoundedRectangle(cornerRadius: 6))
                            }
                        }
                    }
                    .frame(height: 160)
                }
            }

            if store.isUpdatingApp {
                HStack(spacing: 10) {
                    ProgressView().controlSize(.small)
                    Text(store.updateProgressMessage)
                        .font(.callout)
                        .foregroundStyle(.secondary)
                }
                .padding(10)
                .frame(maxWidth: .infinity, alignment: .leading)
                .background(Color.blue.opacity(0.1), in: RoundedRectangle(cornerRadius: 8))
            }

            if let errorMsg {
                Text(errorMsg)
                    .font(.caption)
                    .foregroundStyle(.red)
            }

            Spacer()

            HStack {
                Text(info.isInstalledInApplications
                    ? "Rebuilds in ~/.ai-env/updater and updates \(info.bundlePath)."
                    : "Rebuilds in ~/.ai-env/updater and installs to /Applications/AIEnv.app.")
                    .font(.caption)
                    .foregroundStyle(.secondary)

                Spacer()

                Button("Close") { dismiss() }
                    .keyboardShortcut(.cancelAction)

                Button {
                    Task { await store.checkForAppUpdates(silent: false) }
                } label: {
                    if store.isCheckingUpdates {
                        ProgressView().controlSize(.small)
                    } else {
                        Text("Check Again")
                    }
                }
                .disabled(store.isCheckingUpdates || store.isUpdatingApp)

                Button("Update & Relaunch") {
                    startUpdate()
                }
                .buttonStyle(.borderedProminent)
                .disabled(store.isUpdatingApp)
            }
        }
        .padding(22)
        .frame(width: 640, height: 460)
        .task {
            if store.updateCheckResult == nil {
                await store.checkForAppUpdates(silent: true)
            }
        }
    }

    @ViewBuilder
    private func statusBadge(_ state: AppUpdateState?) -> some View {
        switch state {
        case .upToDate:
            StatusBadge(text: "Up to Date", color: .green)
        case .updateAvailable:
            StatusBadge(text: "Update Available", color: .blue)
        case .unknown:
            StatusBadge(text: "Check Failed", color: .orange)
        case .none:
            StatusBadge(text: "Checking...", color: .secondary)
        }
    }

    private func startUpdate() {
        errorMsg = nil
        Task {
            do {
                try await store.performAppUpdateAndRelaunch()
            } catch {
                errorMsg = error.localizedDescription
            }
        }
    }
}
