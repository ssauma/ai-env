import AIEnvCore
import AppKit
import SwiftUI

struct LLMBridgeView: View {
    @Bindable var store: AppStore

    @State private var linkClaude: Bool = true
    @State private var linkCodex: Bool = true
    @State private var linkCursor: Bool = true
    @State private var showSkillPreview: Bool = false
    @State private var skillMarkdown: String = ""

    private var binaryPath: String {
        LLMIntegrationService.mcpServerBinaryPath()
    }

    private var binaryExists: Bool {
        FileManager.default.isExecutableFile(atPath: binaryPath)
    }

    private var writableMCPTools: [ScannedTool] {
        (store.scanResult?.installedTools ?? []).filter { tool in
            tool.rule.mcpExtractors.contains(where: \.writable)
        }
    }

    private var registeredToolIds: Set<String> {
        Set((store.scanResult?.mcpServers ?? []).filter { $0.name == "ai-env" }.map(\.toolId))
    }

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 24) {
                headerSection
                mcpServerCard
                skillCard
                referenceCard
            }
            .padding(24)
        }
        .navigationTitle("LLM Bridge")
        .task {
            if let md = try? LLMIntegrationService.loadBundledSkillMarkdown() {
                skillMarkdown = md
            }
        }
    }

    private var headerSection: some View {
        VStack(alignment: .leading, spacing: 4) {
            Text("LLM Bridge (MCP & Skill)")
                .font(.largeTitle.bold())
            Text("Let any LLM inspect your AI environment, compare provider drift, and create safe redacted snapshots.")
                .foregroundStyle(.secondary)
        }
    }

    private var mcpServerCard: some View {
        VStack(alignment: .leading, spacing: 14) {
            HStack {
                VStack(alignment: .leading, spacing: 4) {
                    HStack(spacing: 8) {
                        Text("Built-in MCP Server (ai-env-mcp)")
                            .font(.title3.weight(.semibold))
                        StatusBadge(
                            text: binaryExists ? "Executable Ready" : "Build Required",
                            color: binaryExists ? .green : .orange
                        )
                    }
                    Text(binaryPath)
                        .font(.caption.monospaced())
                        .foregroundStyle(.secondary)
                        .textSelection(.enabled)
                }
                Spacer()

                Button("Copy JSON") {
                    copyToPasteboard(LLMIntegrationService.generateJSONSnippet(binaryPath: binaryPath))
                    store.showToast("Copied MCP JSON snippet")
                }
                .buttonStyle(.bordered)

                Button("Copy TOML") {
                    copyToPasteboard(LLMIntegrationService.generateTOMLSnippet(binaryPath: binaryPath))
                    store.showToast("Copied MCP TOML snippet")
                }
                .buttonStyle(.bordered)

                Button("Register All") {
                    Task {
                        do {
                            try await store.registerAIEnvMCPInAllWritableTools(binaryPath: binaryPath)
                        } catch {
                            store.errorMessage = error.localizedDescription
                        }
                    }
                }
                .buttonStyle(.borderedProminent)
                .disabled(writableMCPTools.isEmpty)
            }

            Divider()

            Text("One-Click Register in Detected Tools")
                .font(.subheadline.weight(.semibold))

            if writableMCPTools.isEmpty {
                Text("No writable MCP-capable tools detected.")
                    .font(.callout)
                    .foregroundStyle(.secondary)
            } else {
                VStack(spacing: 8) {
                    ForEach(writableMCPTools) { tool in
                        let isRegistered = registeredToolIds.contains(tool.id)
                        let existingEntry = store.scanResult?.mcpServers.first { $0.name == "ai-env" && $0.toolId == tool.id }
                        HStack(spacing: 12) {
                            ToolIconView(
                                toolId: tool.id,
                                provider: tool.rule.provider,
                                fallbackSymbol: tool.rule.symbolName,
                                size: 22
                            )
                            VStack(alignment: .leading, spacing: 2) {
                                Text(tool.rule.name)
                                    .font(.subheadline.weight(.medium))
                                if let cmd = existingEntry?.command {
                                    Text(cmd)
                                        .font(.caption2.monospaced())
                                        .foregroundStyle(.secondary)
                                        .lineLimit(1)
                                }
                            }
                            Spacer()
                            StatusBadge(
                                text: isRegistered ? "Registered" : "Not Registered",
                                color: isRegistered ? .green : .secondary
                            )
                            if isRegistered {
                                Button("Unregister", role: .destructive) {
                                    Task {
                                        do {
                                            try await store.unregisterAIEnvMCP(from: tool)
                                        } catch {
                                            store.errorMessage = error.localizedDescription
                                        }
                                    }
                                }
                                .buttonStyle(.bordered)
                                .controlSize(.small)
                            }
                            Button(isRegistered ? "Update Path" : "Register MCP") {
                                Task {
                                    do {
                                        try await store.registerAIEnvMCP(in: tool, binaryPath: binaryPath)
                                    } catch {
                                        store.errorMessage = error.localizedDescription
                                    }
                                }
                            }
                            .buttonStyle(.borderedProminent)
                            .controlSize(.small)
                        }
                        .padding(10)
                        .background(Color(nsColor: .windowBackgroundColor), in: RoundedRectangle(cornerRadius: 8))
                    }
                }
            }
        }
        .padding(18)
        .background(Color(nsColor: .controlBackgroundColor), in: RoundedRectangle(cornerRadius: 12))
        .overlay(RoundedRectangle(cornerRadius: 12).stroke(Color.primary.opacity(0.08)))
    }

    private var skillCard: some View {
        let status = store.skillStatus
        return VStack(alignment: .leading, spacing: 14) {
            HStack {
                VStack(alignment: .leading, spacing: 4) {
                    HStack(spacing: 8) {
                        Text("Companion Agent Skill (ai-env)")
                            .font(.title3.weight(.semibold))
                        StatusBadge(
                            text: status?.isSharedSkillInstalled == true ? "Installed" : "Not Installed",
                            color: status?.isSharedSkillInstalled == true ? .green : .secondary
                        )
                    }
                    Text("Installs ~/.agents/skills/ai-env/SKILL.md so LLMs know how to query AIEnv MCP or --cli fallback.")
                        .font(.callout)
                        .foregroundStyle(.secondary)
                }
                Spacer()
                if status?.isSharedSkillInstalled == true {
                    Button("Uninstall", role: .destructive) {
                        Task {
                            do {
                                try await store.uninstallAIEnvSkill()
                            } catch {
                                store.errorMessage = error.localizedDescription
                            }
                        }
                    }
                    .buttonStyle(.bordered)
                }
                Button(status?.isSharedSkillInstalled == true ? "Update Skill" : "Install Skill") {
                    Task {
                        do {
                            _ = try await store.installAIEnvSkill(
                                linkClaude: linkClaude,
                                linkCodex: linkCodex,
                                linkCursor: linkCursor
                            )
                        } catch {
                            store.errorMessage = error.localizedDescription
                        }
                    }
                }
                .buttonStyle(.borderedProminent)
            }

            HStack(spacing: 20) {
                Toggle("Link ~/.claude/skills/ai-env", isOn: $linkClaude)
                    .toggleStyle(.checkbox)
                Toggle("Link ~/.codex/skills/ai-env", isOn: $linkCodex)
                    .toggleStyle(.checkbox)
                Toggle("Link ~/.cursor/skills/ai-env", isOn: $linkCursor)
                    .toggleStyle(.checkbox)
            }

            if let status {
                HStack(spacing: 10) {
                    StatusBadge(text: "~/.agents: \(status.isSharedSkillInstalled ? "OK" : "Missing")", color: status.isSharedSkillInstalled ? .green : .secondary)
                    StatusBadge(text: "Claude: \(status.isLinkedInClaude ? "Linked" : "No")", color: status.isLinkedInClaude ? .blue : .secondary)
                    StatusBadge(text: "Codex: \(status.isLinkedInCodex ? "Linked" : "No")", color: status.isLinkedInCodex ? .blue : .secondary)
                    StatusBadge(text: "Cursor: \(status.isLinkedInCursor ? "Linked" : "No")", color: status.isLinkedInCursor ? .blue : .secondary)
                }
            }

            DisclosureGroup("Preview SKILL.md", isExpanded: $showSkillPreview) {
                ScrollView {
                    Text(skillMarkdown)
                        .font(.caption.monospaced())
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .textSelection(.enabled)
                        .padding(10)
                }
                .frame(height: 200)
                .background(Color(nsColor: .textBackgroundColor), in: RoundedRectangle(cornerRadius: 8))
            }
        }
        .padding(18)
        .background(Color(nsColor: .controlBackgroundColor), in: RoundedRectangle(cornerRadius: 12))
        .overlay(RoundedRectangle(cornerRadius: 12).stroke(Color.primary.opacity(0.08)))
    }

    private var referenceCard: some View {
        VStack(alignment: .leading, spacing: 10) {
            Text("Exposed MCP Tools & Security Guardrails")
                .font(.title3.weight(.semibold))

            Text("All MCP tools and CLI commands automatically redact API keys/tokens and block raw auth credential files.")
                .font(.callout)
                .foregroundStyle(.secondary)

            Grid(alignment: .leading, horizontalSpacing: 16, verticalSpacing: 6) {
                toolDocRow("aienv_overview", "Detected tools, ruleset version, diagnostics, and latest snapshot.")
                toolDocRow("aienv_compare_providers", "Compare settings, MCP drift, and skills/rules across providers.")
                toolDocRow("aienv_get_tool_config", "Inspect a tool's redacted settings and items (auth files blocked).")
                toolDocRow("aienv_list_mcp_servers", "List MCP servers with drift flags and masked env key names.")
                toolDocRow("aienv_list_snapshots", "List available backup snapshots.")
                toolDocRow("aienv_create_snapshot", "Create a redacted or full snapshot before making changes.")
                toolDocRow("aienv_diff_snapshot", "Diff a snapshot against current local configuration files.")
                toolDocRow("aienv_instruction_audit", "Audit CLAUDE.md, AGENTS.md, GEMINI.md tokens, heading overlap & CLIs.")
                toolDocRow("aienv_list_projects", "List discovered and manually registered projects with tool & error counts.")
                toolDocRow("aienv_get_project_harness", "Inspect a project's redacted harness structure, MCP env key names & overrides.")
                toolDocRow("aienv_assess_project", "Assess a project's harness health across 6 categories with redacted findings.")
                toolDocRow("aienv_improve_project", "Generate or apply goal-aligned project harness improvements with rollback backup.")
            }
            .padding(.top, 4)
        }
        .padding(18)
        .background(Color(nsColor: .controlBackgroundColor), in: RoundedRectangle(cornerRadius: 12))
        .overlay(RoundedRectangle(cornerRadius: 12).stroke(Color.primary.opacity(0.08)))
    }

    private func toolDocRow(_ name: String, _ desc: String) -> some View {
        GridRow {
            Text(name)
                .font(.caption.monospaced().weight(.semibold))
                .foregroundStyle(.blue)
            Text(desc)
                .font(.callout)
                .foregroundStyle(.secondary)
        }
    }

    private func copyToPasteboard(_ text: String) {
        let pb = NSPasteboard.general
        pb.clearContents()
        pb.setString(text, forType: .string)
    }
}
