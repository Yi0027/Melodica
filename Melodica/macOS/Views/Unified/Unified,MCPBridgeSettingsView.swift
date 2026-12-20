//
//  Unified,MCPBridgeSettingsView.swift
//  macOS Settings tab for configuring the local App Store-safe MCP Bridge (Server, Permissions, AI Recovery, Activity).
//

#if os(macOS)
import SwiftUI
import AppKit

/// Full management console for Melodica's loopback-only MCP Bridge inside Settings.
struct MCPBridgeSettingsView: View {
    @ObservedObject private var manager = MCPBridgeManager.shared
    @State private var selectedTab: MCPTab = .server
    @State private var portInput: String = ""
    @State private var showToken: Bool = false
    @State private var copiedLabel: String? = nil
    @State private var activityFilter: MCPActivityFilter = .all
    @State private var restoreTarget: MCPSnapshotItem? = nil
    @State private var restoreError: String? = nil
    @State private var showClearRecoveryConfirm = false
    @State private var showClearActivityConfirm = false

    enum MCPTab: String, CaseIterable, Identifiable {
        case server
        case permissions
        case recovery
        case activity

        var id: String { rawValue }

        var titleKey: String {
            switch self {
            case .server: return "mcp_tab_server"
            case .permissions: return "mcp_tab_permissions"
            case .recovery: return "mcp_tab_recovery"
            case .activity: return "mcp_tab_activity"
            }
        }
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            headerCard
            tabSelector

            switch selectedTab {
            case .server:
                serverTab
            case .permissions:
                permissionsTab
            case .recovery:
                recoveryTab
            case .activity:
                activityTab
            }
        }
        .padding(20)
        .onAppear {
            portInput = String(manager.config.port)
            manager.refreshHistory()
        }
        .alert(
            NSLocalizedString("mcp_restore_confirm_title", comment: ""),
            isPresented: Binding(
                get: { restoreTarget != nil },
                set: { if !$0 { restoreTarget = nil } }
            ),
            presenting: restoreTarget
        ) { snapshot in
            Button(NSLocalizedString("mcp_restore_button", comment: ""), role: .destructive) {
                Task {
                    let result = await manager.restoreSnapshot(snapshot)
                    if case .failure(let err) = result {
                        restoreError = err.localizedDescription
                    }
                }
            }
            Button(NSLocalizedString("cancel", comment: ""), role: .cancel) {}
        } message: { snapshot in
            Text(snapshot.summary)
        }
        .alert(
            NSLocalizedString("error", comment: ""),
            isPresented: Binding(
                get: { restoreError != nil },
                set: { if !$0 { restoreError = nil } }
            )
        ) {
            Button("OK", role: .cancel) {}
        } message: {
            Text(restoreError ?? "")
        }
        .confirmationDialog(
            NSLocalizedString("mcp_clear_recovery_confirm", comment: ""),
            isPresented: $showClearRecoveryConfirm,
            titleVisibility: .visible
        ) {
            Button(NSLocalizedString("mcp_clear_button", comment: ""), role: .destructive) {
                manager.clearSnapshots()
            }
            Button(NSLocalizedString("cancel", comment: ""), role: .cancel) {}
        }
        .confirmationDialog(
            NSLocalizedString("mcp_clear_activity_confirm", comment: ""),
            isPresented: $showClearActivityConfirm,
            titleVisibility: .visible
        ) {
            Button(NSLocalizedString("mcp_clear_button", comment: ""), role: .destructive) {
                manager.clearActivities()
            }
            Button(NSLocalizedString("cancel", comment: ""), role: .cancel) {}
        }
    }

    // MARK: - Header & Tab Bar

    private var headerCard: some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack(alignment: .center, spacing: 10) {
                Image(systemName: "antenna.radiowaves.left.and.right")
                    .font(.system(size: 16, weight: .semibold))
                    .foregroundColor(.accent)

                VStack(alignment: .leading, spacing: 2) {
                    HStack(spacing: 8) {
                        Text(LocalizedStringKey("mcp_bridge_header_title"))
                            .font(.system(size: 14, weight: .bold))
                            .foregroundColor(.textMain)

                        statusPill
                    }

                    Text(LocalizedStringKey("mcp_bridge_header_subtitle"))
                        .font(.system(size: 11))
                        .foregroundColor(.textMuted)
                }

                Spacer()

                Toggle("", isOn: Binding(
                    get: { manager.isRunning },
                    set: { enabled in
                        if enabled {
                            manager.start()
                        } else {
                            manager.stop()
                        }
                    }
                ))
                .toggleStyle(.switch)
                .labelsHidden()
                .tint(.accent)
            }

            if let error = manager.lastError, !error.isEmpty {
                HStack(spacing: 6) {
                    Image(systemName: "exclamationmark.triangle.fill")
                        .font(.system(size: 11))
                        .foregroundColor(.orange)
                    Text(error)
                        .font(.system(size: 11))
                        .foregroundColor(.orange)
                        .textSelection(.enabled)
                }
                .padding(.top, 2)
            }
        }
        .padding(14)
        .background(Color.darkSurface.opacity(0.6))
        .cornerRadius(10)
    }

    private var statusPill: some View {
        let port = manager.runningPort ?? manager.config.port
        return HStack(spacing: 5) {
            Circle()
                .fill(manager.isRunning ? Color.green : Color.gray.opacity(0.7))
                .frame(width: 7, height: 7)
            Text(manager.isRunning
                 ? String(format: NSLocalizedString("mcp_status_running_format", comment: ""), Int(port))
                 : NSLocalizedString("mcp_status_stopped", comment: ""))
                .font(.system(size: 10, weight: .semibold))
                .foregroundColor(manager.isRunning ? Color.green : Color.textMuted)
        }
        .padding(.horizontal, 8)
        .padding(.vertical, 3)
        .background(
            Capsule()
                .fill(manager.isRunning ? Color.green.opacity(0.16) : Color.white.opacity(0.06))
        )
    }

    private var tabSelector: some View {
        HStack(spacing: 4) {
            ForEach(MCPTab.allCases) { tab in
                Button {
                    withAnimation(.easeInOut(duration: 0.15)) {
                        selectedTab = tab
                    }
                } label: {
                    Text(LocalizedStringKey(tab.titleKey))
                        .font(.system(size: 12, weight: selectedTab == tab ? .semibold : .regular))
                        .foregroundColor(selectedTab == tab ? .black : .textMain)
                        .frame(maxWidth: .infinity)
                        .padding(.vertical, 7)
                        .background(
                            RoundedRectangle(cornerRadius: 7)
                                .fill(selectedTab == tab ? Color.accent : Color.darkSurface.opacity(0.6))
                        )
                }
                .buttonStyle(.plain)
            }
        }
        .padding(3)
        .background(Color.darkSurface.opacity(0.35))
        .cornerRadius(9)
    }

    // MARK: - 1. Server Tab

    private var serverTab: some View {
        VStack(alignment: .leading, spacing: 14) {
            sectionHeader("mcp_section_lifecycle")
            cardContainer {
                toggleRow(
                    titleKey: "mcp_autostart_label",
                    isOn: Binding(
                        get: { manager.config.autoStartOnLaunch },
                        set: { val in
                            manager.config.autoStartOnLaunch = val
                            manager.saveConfig()
                        }
                    )
                )

                Divider().opacity(0.15)

                HStack {
                    Text(LocalizedStringKey("mcp_loopback_endpoint"))
                        .font(.system(size: 12))
                        .foregroundColor(.textMain)
                    Spacer()
                    let endpoint = MCPClientConfigFormatter.endpointURLString(port: manager.runningPort ?? manager.config.port)
                    Text(endpoint)
                        .font(.system(size: 11, design: .monospaced))
                        .foregroundColor(.textMuted)
                        .textSelection(.enabled)
                    Button {
                        copyToPasteboard(endpoint, label: "endpoint")
                    } label: {
                        Image(systemName: copiedLabel == "endpoint" ? "checkmark" : "doc.on.doc")
                            .font(.system(size: 11))
                            .foregroundColor(.accent)
                    }
                    .buttonStyle(.plain)
                }
                .padding(.vertical, 4)

                Divider().opacity(0.15)

                HStack(spacing: 8) {
                    Text(LocalizedStringKey("mcp_port_label"))
                        .font(.system(size: 12))
                        .foregroundColor(.textMain)
                    Spacer()
                    TextField("27125", text: $portInput)
                        .textFieldStyle(.plain)
                        .font(.system(size: 12, design: .monospaced))
                        .foregroundColor(.textMain)
                        .multilineTextAlignment(.center)
                        .frame(width: 68)
                        .padding(.horizontal, 8)
                        .padding(.vertical, 5)
                        .background(Color.darkBg.opacity(0.7))
                        .cornerRadius(6)

                    Button {
                        if let parsed = UInt16(portInput.trimmingCharacters(in: .whitespacesAndNewlines)), parsed >= 1024 {
                            manager.applyPortAndRestart(parsed)
                        } else {
                            manager.applyPortAndRestart(0)
                        }
                    } label: {
                        Text(LocalizedStringKey("mcp_apply_restart"))
                            .font(.system(size: 11, weight: .semibold))
                            .foregroundColor(.accent)
                            .padding(.horizontal, 10)
                            .padding(.vertical, 5)
                            .background(Color.accent.opacity(0.15))
                            .cornerRadius(6)
                    }
                    .buttonStyle(.plain)
                }
                .padding(.vertical, 2)
            }

            sectionHeader("mcp_section_auth")
            cardContainer {
                toggleRow(
                    titleKey: "mcp_require_bearer",
                    isOn: Binding(
                        get: { manager.config.requireBearerToken },
                        set: { manager.setRequireBearerToken($0) }
                    )
                )

                Divider().opacity(0.15)

                HStack(spacing: 8) {
                    Text(LocalizedStringKey("mcp_token_label"))
                        .font(.system(size: 12))
                        .foregroundColor(.textMain)
                    Spacer()
                    Text(showToken ? manager.token : MCPClientConfigFormatter.maskedToken(manager.token))
                        .font(.system(size: 11, design: .monospaced))
                        .foregroundColor(.textMuted)
                        .textSelection(.enabled)

                    Button {
                        showToken.toggle()
                    } label: {
                        Image(systemName: showToken ? "eye.slash" : "eye")
                            .font(.system(size: 12))
                            .foregroundColor(.accent)
                            .padding(5)
                            .background(Color.accent.opacity(0.12))
                            .cornerRadius(5)
                    }
                    .buttonStyle(.plain)

                    Button {
                        copyToPasteboard(manager.token, label: "token")
                    } label: {
                        Text(LocalizedStringKey(copiedLabel == "token" ? "mcp_copied" : "mcp_copy_token"))
                            .font(.system(size: 11, weight: .semibold))
                            .foregroundColor(.accent)
                            .padding(.horizontal, 9)
                            .padding(.vertical, 5)
                            .background(Color.accent.opacity(0.15))
                            .cornerRadius(6)
                    }
                    .buttonStyle(.plain)

                    Button {
                        manager.regenerateToken()
                    } label: {
                        Text(LocalizedStringKey("mcp_regenerate"))
                            .font(.system(size: 11, weight: .semibold))
                            .foregroundColor(.accent)
                            .padding(.horizontal, 9)
                            .padding(.vertical, 5)
                            .background(Color.accent.opacity(0.15))
                            .cornerRadius(6)
                    }
                    .buttonStyle(.plain)
                }
                .padding(.vertical, 2)
            }

            sectionHeader("mcp_section_client_connection")
            cardContainer {
                HStack(spacing: 8) {
                    clientCopyButton(titleKey: "mcp_copy_json", tag: "json", highlighted: true) {
                        manager.makeClientConfigJSON()
                    }
                    clientCopyButton(titleKey: "mcp_copy_toml", tag: "toml", highlighted: false) {
                        manager.makeClientConfigTOML()
                    }
                    clientCopyButton(titleKey: "mcp_copy_yaml", tag: "yaml", highlighted: false) {
                        manager.makeClientConfigYAML()
                    }
                    Spacer()
                }
                .padding(.vertical, 4)

                Divider().opacity(0.15)

                VStack(alignment: .leading, spacing: 6) {
                    Text(LocalizedStringKey("mcp_note_plaintext"))
                        .font(.system(size: 10))
                        .foregroundColor(.textMuted)
                    Text(LocalizedStringKey("mcp_note_privacy"))
                        .font(.system(size: 10))
                        .foregroundColor(.textMuted.opacity(0.85))
                }
                .padding(.top, 2)
            }
        }
    }

    // MARK: - 2. Permissions Tab

    private var permissionsTab: some View {
        VStack(alignment: .leading, spacing: 14) {
            sectionHeader("mcp_section_access_level")
            cardContainer {
                HStack {
                    Text(LocalizedStringKey("mcp_permission_mode"))
                        .font(.system(size: 12))
                        .foregroundColor(.textMain)
                    Spacer()
                    Picker("", selection: Binding(
                        get: { manager.config.permissionMode },
                        set: { mode in
                            manager.config.permissionMode = mode
                            manager.saveConfig()
                        }
                    )) {
                        ForEach(MCPPermissionMode.allCases) { mode in
                            Text(LocalizedStringKey(mode.titleKey)).tag(mode)
                        }
                    }
                    .pickerStyle(.menu)
                    .labelsHidden()
                    .tint(.accent)
                }

                Text(LocalizedStringKey(manager.config.permissionMode.descriptionKey))
                    .font(.system(size: 10))
                    .foregroundColor(.textMuted)
                    .padding(.bottom, 2)

                Divider().opacity(0.15)

                toggleRow(
                    titleKey: "mcp_allow_playlist_delete",
                    isOn: Binding(
                        get: { manager.config.allowPlaylistDeletion },
                        set: { val in
                            manager.config.allowPlaylistDeletion = val
                            manager.saveConfig()
                        }
                    )
                )

                Divider().opacity(0.15)

                toggleRow(
                    titleKey: "mcp_allow_tag_writes",
                    subtitleKey: "mcp_allow_tag_writes_desc",
                    isOn: Binding(
                        get: { manager.config.allowTagDiskWrites },
                        set: { val in
                            manager.config.allowTagDiskWrites = val
                            manager.saveConfig()
                        }
                    )
                )

                Divider().opacity(0.15)

                toggleRow(
                    titleKey: "mcp_allow_m3u_export",
                    isOn: Binding(
                        get: { manager.config.allowM3UExport },
                        set: { val in
                            manager.config.allowM3UExport = val
                            manager.saveConfig()
                        }
                    )
                )

                Divider().opacity(0.15)

                toggleRow(
                    titleKey: "mcp_allow_ui_control",
                    subtitleKey: "mcp_allow_ui_control_desc",
                    isOn: Binding(
                        get: { manager.config.allowUIAndSettingsControl },
                        set: { val in
                            manager.config.allowUIAndSettingsControl = val
                            manager.saveConfig()
                        }
                    )
                )

                Divider().opacity(0.15)

                toggleRow(
                    titleKey: "mcp_auto_capture_recovery",
                    isOn: Binding(
                        get: { manager.config.autoCaptureRecoverySnapshots },
                        set: { val in
                            manager.config.autoCaptureRecoverySnapshots = val
                            manager.saveConfig()
                        }
                    )
                )
            }

            sectionHeader("mcp_section_tool_groups")
            cardContainer {
                ForEach(Array(MCPToolGroup.allCases.enumerated()), id: \.element.id) { index, group in
                    if index > 0 {
                        Divider().opacity(0.15)
                    }
                    toggleRow(
                        titleKey: group.titleKey,
                        subtitleKey: group.descriptionKey,
                        isOn: Binding(
                            get: { manager.config.enabledToolGroups.contains(group) },
                            set: { enabled in
                                if enabled {
                                    manager.config.enabledToolGroups.insert(group)
                                } else {
                                    manager.config.enabledToolGroups.remove(group)
                                }
                                manager.saveConfig()
                            }
                        )
                    )
                }
            }

            sectionHeader("mcp_section_privacy_scope")
            cardContainer {
                toggleRow(
                    titleKey: "mcp_respect_hidden_folders",
                    subtitleKey: "mcp_respect_hidden_folders_desc",
                    isOn: Binding(
                        get: { manager.config.privacy.respectHiddenWatchedFolders },
                        set: { val in
                            manager.config.privacy.respectHiddenWatchedFolders = val
                            manager.saveConfig()
                        }
                    )
                )

                Divider().opacity(0.15)

                MCPUnifiedScopeEditor(
                    titleKey: "mcp_scope_blocked",
                    allowedKinds: [.folder, .playlist, .track],
                    folders: Binding(
                        get: { manager.config.privacy.blockedFolders },
                        set: { manager.config.privacy.blockedFolders = $0; manager.saveConfig() }
                    ),
                    playlists: Binding(
                        get: { manager.config.privacy.blockedPlaylists },
                        set: { manager.config.privacy.blockedPlaylists = $0; manager.saveConfig() }
                    ),
                    files: Binding(
                        get: { manager.config.privacy.blockedFiles },
                        set: { manager.config.privacy.blockedFiles = $0; manager.saveConfig() }
                    ),
                    libraryVM: manager.libraryVM
                )

                Divider().opacity(0.15)

                MCPUnifiedScopeEditor(
                    titleKey: "mcp_scope_metadata_only",
                    allowedKinds: [.folder, .track],
                    folders: Binding(
                        get: { manager.config.privacy.metadataOnlyFolders },
                        set: { manager.config.privacy.metadataOnlyFolders = $0; manager.saveConfig() }
                    ),
                    playlists: .constant([]),
                    files: Binding(
                        get: { manager.config.privacy.metadataOnlyFiles },
                        set: { manager.config.privacy.metadataOnlyFiles = $0; manager.saveConfig() }
                    ),
                    libraryVM: manager.libraryVM
                )

                Divider().opacity(0.15)

                MCPUnifiedScopeEditor(
                    titleKey: "mcp_scope_allowed_write",
                    allowedKinds: [.folder, .track],
                    folders: Binding(
                        get: { manager.config.privacy.allowedWriteFolders },
                        set: { manager.config.privacy.allowedWriteFolders = $0; manager.saveConfig() }
                    ),
                    playlists: .constant([]),
                    files: Binding(
                        get: { manager.config.privacy.allowedWriteFiles },
                        set: { manager.config.privacy.allowedWriteFiles = $0; manager.saveConfig() }
                    ),
                    libraryVM: manager.libraryVM
                )

                Divider().opacity(0.15)

                confirmRulesSection
            }
        }
    }

    private var confirmRulesSection: some View {
        VStack(alignment: .leading, spacing: 8) {
            Text(LocalizedStringKey("mcp_confirm_before_modifying"))
                .font(.system(size: 12, weight: .semibold))
                .foregroundColor(.textMain)

            LazyVGrid(columns: [GridItem(.adaptive(minimum: 190), spacing: 6)], alignment: .leading, spacing: 6) {
                ForEach(MCPConfirmCategory.allCases) { cat in
                    let isActive = manager.config.privacy.confirmCategories.contains(cat)
                    Button {
                        if isActive {
                            manager.config.privacy.confirmCategories.remove(cat)
                        } else {
                            manager.config.privacy.confirmCategories.insert(cat)
                        }
                        manager.saveConfig()
                    } label: {
                        HStack(spacing: 6) {
                            Image(systemName: isActive ? "checkmark.square.fill" : "square")
                                .font(.system(size: 11))
                                .foregroundColor(isActive ? .accent : .textMuted)
                            Text(LocalizedStringKey(cat.titleKey))
                                .font(.system(size: 11))
                                .foregroundColor(.textMain)
                                .lineLimit(1)
                            Spacer()
                        }
                        .padding(.horizontal, 8)
                        .padding(.vertical, 5)
                        .background(Color.darkBg.opacity(0.45))
                        .cornerRadius(6)
                    }
                    .buttonStyle(.plain)
                }
            }

            MCPUnifiedScopeEditor(
                titleKey: "mcp_scope_confirm_targets",
                allowedKinds: [.folder, .playlist, .track],
                folders: Binding(
                    get: { manager.config.privacy.confirmFolders },
                    set: { manager.config.privacy.confirmFolders = $0; manager.saveConfig() }
                ),
                playlists: Binding(
                    get: { manager.config.privacy.confirmPlaylists },
                    set: { manager.config.privacy.confirmPlaylists = $0; manager.saveConfig() }
                ),
                files: Binding(
                    get: { manager.config.privacy.confirmFiles },
                    set: { manager.config.privacy.confirmFiles = $0; manager.saveConfig() }
                ),
                libraryVM: manager.libraryVM
            )
        }
        .padding(.vertical, 4)
    }

    // MARK: - 3. AI Recovery Tab

    private var recoveryTab: some View {
        VStack(alignment: .leading, spacing: 12) {
            HStack {
                Text(String(format: NSLocalizedString("mcp_recovery_count_format", comment: ""), manager.snapshots.count))
                    .font(.system(size: 12, weight: .semibold))
                    .foregroundColor(.textMain)
                Spacer()
                if !manager.snapshots.isEmpty {
                    Button {
                        showClearRecoveryConfirm = true
                    } label: {
                        Text(LocalizedStringKey("mcp_clear_button"))
                            .font(.system(size: 11, weight: .medium))
                            .foregroundColor(.red.opacity(0.9))
                            .padding(.horizontal, 10)
                            .padding(.vertical, 5)
                            .background(Color.red.opacity(0.12))
                            .cornerRadius(6)
                    }
                    .buttonStyle(.plain)
                }
            }

            if manager.snapshots.isEmpty {
                emptyStateCard(
                    icon: "clock.arrow.circlepath",
                    titleKey: "mcp_recovery_empty_title",
                    subtitleKey: "mcp_recovery_empty_subtitle"
                )
            } else {
                cardContainer {
                    ForEach(Array(manager.snapshots.enumerated()), id: \.element.id) { index, snapshot in
                        if index > 0 {
                            Divider().opacity(0.15)
                        }
                        HStack(alignment: .center, spacing: 10) {
                            VStack(alignment: .leading, spacing: 4) {
                                HStack(spacing: 6) {
                                    Text(snapshot.toolName)
                                        .font(.system(size: 11, weight: .semibold, design: .monospaced))
                                        .foregroundColor(.accent)
                                        .padding(.horizontal, 6)
                                        .padding(.vertical, 2)
                                        .background(Color.accent.opacity(0.14))
                                        .cornerRadius(4)

                                    Text(snapshot.createdAt.formatted(date: .abbreviated, time: .shortened))
                                        .font(.system(size: 10))
                                        .foregroundColor(.textMuted)

                                    if snapshot.isRestored {
                                        Text(LocalizedStringKey("mcp_restored_badge"))
                                            .font(.system(size: 9, weight: .semibold))
                                            .foregroundColor(.green)
                                            .padding(.horizontal, 6)
                                            .padding(.vertical, 2)
                                            .background(Color.green.opacity(0.14))
                                            .cornerRadius(4)
                                    }
                                }

                                Text(snapshot.summary)
                                    .font(.system(size: 12))
                                    .foregroundColor(.textMain)
                            }

                            Spacer()

                            Button {
                                restoreTarget = snapshot
                            } label: {
                                Text(LocalizedStringKey("mcp_restore_button"))
                                    .font(.system(size: 11, weight: .semibold))
                                    .foregroundColor(.accent)
                                    .padding(.horizontal, 10)
                                    .padding(.vertical, 5)
                                    .background(Color.accent.opacity(0.15))
                                    .cornerRadius(6)
                            }
                            .buttonStyle(.plain)
                        }
                        .padding(.vertical, 4)
                    }
                }
            }
        }
    }

    // MARK: - 4. Activity Tab

    private var filteredActivities: [MCPActivityItem] {
        switch activityFilter {
        case .all: return manager.activities
        case .allowed: return manager.activities.filter { $0.status == .allowed }
        case .denied: return manager.activities.filter { $0.status == .denied || $0.status == .cancelled }
        case .errors: return manager.activities.filter { $0.status == .error }
        }
    }

    private var activityTab: some View {
        VStack(alignment: .leading, spacing: 12) {
            HStack(spacing: 8) {
                HStack(spacing: 3) {
                    ForEach(MCPActivityFilter.allCases) { f in
                        Button {
                            withAnimation(.easeInOut(duration: 0.15)) {
                                activityFilter = f
                            }
                        } label: {
                            Text(LocalizedStringKey(f.titleKey))
                                .font(.system(size: 11, weight: activityFilter == f ? .semibold : .regular))
                                .foregroundColor(activityFilter == f ? .black : .textMain)
                                .padding(.horizontal, 12)
                                .padding(.vertical, 5)
                                .background(
                                    RoundedRectangle(cornerRadius: 6)
                                        .fill(activityFilter == f ? Color.accent : Color.darkSurface.opacity(0.6))
                                )
                        }
                        .buttonStyle(.plain)
                    }
                }
                .padding(3)
                .background(Color.darkSurface.opacity(0.35))
                .cornerRadius(8)

                Spacer()

                if !manager.activities.isEmpty {
                    Button {
                        showClearActivityConfirm = true
                    } label: {
                        Text(LocalizedStringKey("mcp_clear_button"))
                            .font(.system(size: 11, weight: .medium))
                            .foregroundColor(.red.opacity(0.9))
                            .padding(.horizontal, 10)
                            .padding(.vertical, 5)
                            .background(Color.red.opacity(0.12))
                            .cornerRadius(6)
                    }
                    .buttonStyle(.plain)
                }
            }

            if filteredActivities.isEmpty {
                emptyStateCard(
                    icon: "list.bullet.rectangle",
                    titleKey: "mcp_activity_empty_title",
                    subtitleKey: "mcp_activity_empty_subtitle"
                )
            } else {
                cardContainer {
                    ForEach(Array(filteredActivities.enumerated()), id: \.element.id) { index, item in
                        if index > 0 {
                            Divider().opacity(0.15)
                        }
                        HStack(alignment: .top, spacing: 10) {
                            Circle()
                                .fill(statusColor(item.status))
                                .frame(width: 7, height: 7)
                                .padding(.top, 5)

                            VStack(alignment: .leading, spacing: 3) {
                                HStack(spacing: 6) {
                                    Text(item.toolName)
                                        .font(.system(size: 11, weight: .semibold, design: .monospaced))
                                        .foregroundColor(.textMain)

                                    Text(item.status.rawValue.uppercased())
                                        .font(.system(size: 9, weight: .bold))
                                        .foregroundColor(statusColor(item.status))
                                        .padding(.horizontal, 5)
                                        .padding(.vertical, 1)
                                        .background(statusColor(item.status).opacity(0.14))
                                        .cornerRadius(4)

                                    Spacer()

                                    Text("\(item.durationMs) ms")
                                        .font(.system(size: 10, design: .monospaced))
                                        .foregroundColor(.textMuted)

                                    Text(item.timestamp.formatted(date: .omitted, time: .standard))
                                        .font(.system(size: 10, design: .monospaced))
                                        .foregroundColor(.textMuted.opacity(0.8))
                                }

                                if !item.argsSummary.isEmpty && item.argsSummary != "{}" {
                                    Text(item.argsSummary)
                                        .font(.system(size: 10, design: .monospaced))
                                        .foregroundColor(.textMuted)
                                        .lineLimit(2)
                                }

                                if item.message != "OK" {
                                    Text(item.message)
                                        .font(.system(size: 10))
                                        .foregroundColor(statusColor(item.status).opacity(0.9))
                                        .lineLimit(2)
                                }
                            }
                        }
                        .padding(.vertical, 3)
                    }
                }
            }
        }
    }

    // MARK: - Reusable Subviews

    private func sectionHeader(_ key: String) -> some View {
        Text(LocalizedStringKey(key))
            .font(.system(size: 12, weight: .semibold))
            .foregroundColor(.textMain)
            .padding(.top, 2)
    }

    private func cardContainer<Content: View>(@ViewBuilder content: () -> Content) -> some View {
        VStack(alignment: .leading, spacing: 8) {
            content()
        }
        .padding(12)
        .background(Color.darkSurface.opacity(0.55))
        .cornerRadius(10)
    }

    private func toggleRow(
        titleKey: String,
        subtitleKey: String? = nil,
        isOn: Binding<Bool>
    ) -> some View {
        VStack(alignment: .leading, spacing: 4) {
            HStack(spacing: 10) {
                Text(LocalizedStringKey(titleKey))
                    .font(.system(size: 12))
                    .foregroundColor(.textMain)
                Spacer()
                Toggle("", isOn: isOn)
                    .toggleStyle(.switch)
                    .labelsHidden()
                    .tint(.accent)
            }
            if let subtitleKey {
                Text(LocalizedStringKey(subtitleKey))
                    .font(.system(size: 10))
                    .foregroundColor(.textMuted)
            }
        }
        .padding(.vertical, 2)
    }

    private func clientCopyButton(
        titleKey: String,
        tag: String,
        highlighted: Bool,
        builder: @escaping () -> String
    ) -> some View {
        Button {
            copyToPasteboard(builder(), label: tag)
        } label: {
            HStack(spacing: 6) {
                Image(systemName: copiedLabel == tag ? "checkmark" : "doc.on.clipboard")
                    .font(.system(size: 11))
                Text(LocalizedStringKey(copiedLabel == tag ? "mcp_copied" : titleKey))
                    .font(.system(size: 11, weight: .semibold))
            }
            .foregroundColor(highlighted ? .black : .accent)
            .padding(.horizontal, 12)
            .padding(.vertical, 6)
            .background(highlighted ? Color.accent : Color.accent.opacity(0.16))
            .cornerRadius(7)
        }
        .buttonStyle(.plain)
    }

    private func emptyStateCard(icon: String, titleKey: String, subtitleKey: String) -> some View {
        VStack(spacing: 8) {
            Image(systemName: icon)
                .font(.system(size: 24))
                .foregroundColor(.textMuted.opacity(0.5))
            Text(LocalizedStringKey(titleKey))
                .font(.system(size: 12, weight: .semibold))
                .foregroundColor(.textMain)
            Text(LocalizedStringKey(subtitleKey))
                .font(.system(size: 11))
                .foregroundColor(.textMuted)
                .multilineTextAlignment(.center)
        }
        .frame(maxWidth: .infinity)
        .padding(.vertical, 28)
        .background(Color.darkSurface.opacity(0.45))
        .cornerRadius(10)
    }

    private func statusColor(_ status: MCPActivityStatus) -> Color {
        switch status {
        case .allowed: return .green
        case .denied, .cancelled: return .orange
        case .error: return .red
        }
    }

    private func copyToPasteboard(_ text: String, label: String) {
        let pb = NSPasteboard.general
        pb.clearContents()
        pb.setString(text, forType: .string)
        copiedLabel = label
        DispatchQueue.main.asyncAfter(deadline: .now() + 1.6) {
            if copiedLabel == label {
                copiedLabel = nil
            }
        }
    }
}

// MARK: - Unified Textra-Style Privacy Scope Picker

private enum MCPScopeTargetKind: String, Identifiable {
    case folder
    case playlist
    case track

    var id: String { rawValue }

    var titleKey: String {
        switch self {
        case .folder: return "mcp_kind_folder"
        case .playlist: return "mcp_kind_playlist"
        case .track: return "mcp_kind_track"
        }
    }

    var placeholderKey: String {
        switch self {
        case .folder: return "mcp_placeholder_folder"
        case .playlist: return "mcp_placeholder_playlist"
        case .track: return "mcp_placeholder_track"
        }
    }

    var icon: String {
        switch self {
        case .folder: return "folder.fill"
        case .playlist: return "music.note.list"
        case .track: return "music.note"
        }
    }
}

private struct MCPSearchCandidate: Identifiable {
    let id: String
    let kind: MCPScopeTargetKind
    let title: String
    let subtitle: String?
    let ruleValue: String
}

private struct MCPScopeChipEntry: Identifiable {
    let id: String
    let kind: MCPScopeTargetKind
    let rawValue: String
    let displayTitle: String
}

private struct MCPUnifiedScopeEditor: View {
    let titleKey: String
    let allowedKinds: [MCPScopeTargetKind]
    @Binding var folders: [String]
    @Binding var playlists: [String]
    @Binding var files: [String]
    let libraryVM: LibraryViewModel?

    @State private var selectedKind: MCPScopeTargetKind
    @State private var draftText: String = ""

    init(
        titleKey: String,
        allowedKinds: [MCPScopeTargetKind],
        folders: Binding<[String]>,
        playlists: Binding<[String]>,
        files: Binding<[String]>,
        libraryVM: LibraryViewModel?
    ) {
        self.titleKey = titleKey
        self.allowedKinds = allowedKinds
        self._folders = folders
        self._playlists = playlists
        self._files = files
        self.libraryVM = libraryVM
        self._selectedKind = State(initialValue: allowedKinds.first ?? .folder)
    }

    private var quickPickCandidates: [MCPSearchCandidate] {
        Array(allCandidates(for: selectedKind).prefix(25))
    }

    private var liveSearchResults: [MCPSearchCandidate] {
        let trimmed = draftText.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return [] }
        let terms = trimmed.lowercased().split(separator: " ").map(String.init)
        guard !terms.isEmpty else { return [] }

        switch selectedKind {
        case .folder:
            return Array(allCandidates(for: .folder).filter { candidate in
                let haystack = "\(candidate.title) \(candidate.ruleValue)".lowercased()
                return terms.allSatisfy { haystack.contains($0) }
            }.prefix(10))

        case .playlist:
            return Array(allCandidates(for: .playlist).filter { candidate in
                let haystack = candidate.title.lowercased()
                return terms.allSatisfy { haystack.contains($0) }
            }.prefix(10))

        case .track:
            let tracks = libraryVM?.tracks ?? []
            var matches: [MCPSearchCandidate] = []
            for track in tracks {
                let haystack = "\(track.fileName) \(track.title) \(track.artist) \(track.albumArtist ?? "")".lowercased()
                if terms.allSatisfy({ haystack.contains($0) }) {
                    let parent = track.url.deletingLastPathComponent().lastPathComponent
                    matches.append(MCPSearchCandidate(
                        id: "track|\(track.id.uuidString)",
                        kind: .track,
                        title: track.artist.isEmpty ? track.title : "\(track.title) — \(track.artist)",
                        subtitle: parent.isEmpty ? track.fileName : "\(track.fileName) · \(parent)",
                        ruleValue: track.url.path
                    ))
                    if matches.count >= 10 { break }
                }
            }
            return matches
        }
    }

    private var combinedEntries: [MCPScopeChipEntry] {
        var result: [MCPScopeChipEntry] = []
        if allowedKinds.contains(.folder) {
            for f in folders {
                let label = f.hasPrefix("/") ? URL(fileURLWithPath: f).lastPathComponent : f
                result.append(MCPScopeChipEntry(
                    id: "folder:\(f)",
                    kind: .folder,
                    rawValue: f,
                    displayTitle: label.isEmpty ? f : label
                ))
            }
        }
        if allowedKinds.contains(.playlist) {
            for p in playlists {
                result.append(MCPScopeChipEntry(
                    id: "playlist:\(p)",
                    kind: .playlist,
                    rawValue: p,
                    displayTitle: p
                ))
            }
        }
        if allowedKinds.contains(.track) {
            let tracks = libraryVM?.tracks ?? []
            for fileRule in files {
                let matched = tracks.first {
                    $0.url.path == fileRule || $0.fileName.caseInsensitiveCompare(fileRule) == .orderedSame
                }
                let fallback = URL(fileURLWithPath: fileRule).lastPathComponent
                let display = matched.map {
                    $0.artist.isEmpty ? $0.title : "\($0.title) — \($0.artist)"
                } ?? (fallback.isEmpty ? fileRule : fallback)
                result.append(MCPScopeChipEntry(
                    id: "track:\(fileRule)",
                    kind: .track,
                    rawValue: fileRule,
                    displayTitle: display
                ))
            }
        }
        return result
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 7) {
            Text(LocalizedStringKey(titleKey))
                .font(.system(size: 11, weight: .semibold))
                .foregroundColor(.textMain)

            HStack(spacing: 8) {
                // Textra-style segmented kind switcher using Melodica's internal Color.accent
                HStack(spacing: 3) {
                    ForEach(allowedKinds) { kind in
                        Button {
                            selectedKind = kind
                        } label: {
                            Text(LocalizedStringKey(kind.titleKey))
                                .font(.system(size: 11, weight: selectedKind == kind ? .semibold : .regular))
                                .foregroundColor(selectedKind == kind ? .black : .textMain)
                                .padding(.horizontal, 10)
                                .padding(.vertical, 5)
                                .background(
                                    RoundedRectangle(cornerRadius: 6)
                                        .fill(selectedKind == kind ? Color.accent : Color.darkSurface.opacity(0.6))
                                )
                        }
                        .buttonStyle(.plain)
                    }
                }
                .padding(2)
                .background(Color.darkBg.opacity(0.55))
                .cornerRadius(7)

                HStack(spacing: 6) {
                    Image(systemName: "magnifyingglass")
                        .font(.system(size: 10))
                        .foregroundColor(.textMuted)

                    TextField(NSLocalizedString(selectedKind.placeholderKey, comment: ""), text: $draftText)
                        .textFieldStyle(.plain)
                        .font(.system(size: 11))
                        .foregroundColor(.textMain)
                        .onSubmit { addDraftOrFirstMatch() }

                    if !draftText.isEmpty {
                        Button {
                            draftText = ""
                        } label: {
                            Image(systemName: "xmark.circle.fill")
                                .font(.system(size: 11))
                                .foregroundColor(.textMuted)
                        }
                        .buttonStyle(.plain)
                    }
                }
                .frame(maxWidth: .infinity)
                .padding(.horizontal, 8)
                .padding(.vertical, 5)
                .background(Color.darkBg.opacity(0.7))
                .cornerRadius(6)

                if !quickPickCandidates.isEmpty {
                    Menu {
                        ForEach(quickPickCandidates) { candidate in
                            Button(candidate.title) {
                                addRule(candidate.ruleValue, kind: candidate.kind)
                            }
                        }
                    } label: {
                        Image(systemName: "chevron.down.circle")
                            .font(.system(size: 13))
                            .foregroundColor(.accent)
                            .frame(width: 22, height: 22)
                            .contentShape(Rectangle())
                    }
                    .menuStyle(.borderlessButton)
                    .menuIndicator(.hidden)
                    .fixedSize()
                }

                Button {
                    addDraftOrFirstMatch()
                } label: {
                    Text(LocalizedStringKey("add"))
                        .font(.system(size: 11, weight: .semibold))
                        .foregroundColor(.accent)
                        .padding(.horizontal, 9)
                        .padding(.vertical, 5)
                        .background(Color.accent.opacity(0.15))
                        .cornerRadius(6)
                }
                .buttonStyle(.plain)
                .disabled(draftText.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
            }

            if !draftText.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                liveResultsDropdown
            }

            if !combinedEntries.isEmpty {
                LazyVGrid(columns: [GridItem(.adaptive(minimum: 200), spacing: 6)], alignment: .leading, spacing: 6) {
                    ForEach(combinedEntries) { entry in
                        HStack(spacing: 6) {
                            Image(systemName: entry.kind.icon)
                                .font(.system(size: 10))
                                .foregroundColor(.accent)

                            Text(entry.displayTitle)
                                .font(.system(size: 10, weight: .medium))
                                .foregroundColor(.textMain)
                                .lineLimit(1)
                                .truncationMode(.middle)

                            Spacer()

                            Button {
                                removeEntry(entry)
                            } label: {
                                Image(systemName: "xmark.circle.fill")
                                    .font(.system(size: 11))
                                    .foregroundColor(.textMuted)
                            }
                            .buttonStyle(.plain)
                        }
                        .help(entry.rawValue)
                        .padding(.horizontal, 8)
                        .padding(.vertical, 4)
                        .background(Color.darkBg.opacity(0.55))
                        .cornerRadius(6)
                    }
                }
            }
        }
        .padding(.vertical, 3)
    }

    @ViewBuilder
    private var liveResultsDropdown: some View {
        let results = liveSearchResults
        VStack(alignment: .leading, spacing: 0) {
            if results.isEmpty {
                Text(LocalizedStringKey("mcp_search_no_matches"))
                    .font(.system(size: 11))
                    .foregroundColor(.textMuted)
                    .padding(.horizontal, 10)
                    .padding(.vertical, 8)
            } else {
                ScrollView {
                    LazyVStack(alignment: .leading, spacing: 2) {
                        ForEach(results) { candidate in
                            Button {
                                addRule(candidate.ruleValue, kind: candidate.kind)
                                draftText = ""
                            } label: {
                                HStack(spacing: 8) {
                                    Image(systemName: candidate.kind.icon)
                                        .font(.system(size: 11))
                                        .foregroundColor(.accent)
                                        .frame(width: 14)

                                    VStack(alignment: .leading, spacing: 1) {
                                        Text(candidate.title)
                                            .font(.system(size: 11, weight: .medium))
                                            .foregroundColor(.textMain)
                                            .lineLimit(1)
                                            .truncationMode(.tail)
                                        if let subtitle = candidate.subtitle {
                                            Text(subtitle)
                                                .font(.system(size: 9, design: .monospaced))
                                                .foregroundColor(.textMuted)
                                                .lineLimit(1)
                                                .truncationMode(.middle)
                                        }
                                    }

                                    Spacer()

                                    Image(systemName: "plus.circle")
                                        .font(.system(size: 11))
                                        .foregroundColor(.accent.opacity(0.85))
                                }
                                .padding(.horizontal, 8)
                                .padding(.vertical, 5)
                                .background(Color.darkSurface.opacity(0.55))
                                .cornerRadius(5)
                                .contentShape(Rectangle())
                            }
                            .buttonStyle(.plain)
                        }
                    }
                    .padding(5)
                }
                .frame(maxHeight: 170)
            }
        }
        .background(Color.darkBg.opacity(0.92))
        .cornerRadius(7)
        .overlay(
            RoundedRectangle(cornerRadius: 7)
                .stroke(Color.accent.opacity(0.3), lineWidth: 1)
        )
    }

    private func allCandidates(for kind: MCPScopeTargetKind) -> [MCPSearchCandidate] {
        switch kind {
        case .folder:
            var seen = Set<String>()
            var out: [MCPSearchCandidate] = []
            for wf in libraryVM?.watchedFolders ?? [] {
                let p = wf.url.path
                if seen.insert(p).inserted {
                    out.append(MCPSearchCandidate(
                        id: "wf|\(p)",
                        kind: .folder,
                        title: wf.url.lastPathComponent,
                        subtitle: p,
                        ruleValue: p
                    ))
                }
            }
            for track in libraryVM?.tracks ?? [] {
                let dir = track.url.deletingLastPathComponent()
                let p = dir.path
                if seen.insert(p).inserted {
                    out.append(MCPSearchCandidate(
                        id: "dir|\(p)",
                        kind: .folder,
                        title: dir.lastPathComponent,
                        subtitle: p,
                        ruleValue: p
                    ))
                }
            }
            return out.sorted { $0.title.localizedCaseInsensitiveCompare($1.title) == .orderedAscending }

        case .playlist:
            let regular = (libraryVM?.playlists ?? []).map(\.name)
            let smart = SmartPlaylistViewModel.shared.playlists.map(\.name)
            let unique = Array(Set(regular + smart)).sorted {
                $0.localizedCaseInsensitiveCompare($1) == .orderedAscending
            }
            return unique.map {
                MCPSearchCandidate(id: "pl|\($0)", kind: .playlist, title: $0, subtitle: nil, ruleValue: $0)
            }

        case .track:
            return (libraryVM?.tracks ?? []).prefix(25).map { track in
                MCPSearchCandidate(
                    id: "trk|\(track.id.uuidString)",
                    kind: .track,
                    title: track.artist.isEmpty ? track.title : "\(track.title) — \(track.artist)",
                    subtitle: track.fileName,
                    ruleValue: track.url.path
                )
            }
        }
    }

    private func addDraftOrFirstMatch() {
        let trimmed = draftText.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return }
        if let first = liveSearchResults.first {
            addRule(first.ruleValue, kind: first.kind)
        } else {
            addRule(trimmed, kind: selectedKind)
        }
        draftText = ""
    }

    private func addRule(_ raw: String, kind: MCPScopeTargetKind) {
        let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return }
        switch kind {
        case .folder:
            if !folders.contains(where: { $0.caseInsensitiveCompare(trimmed) == .orderedSame }) {
                folders.append(trimmed)
            }
        case .playlist:
            if !playlists.contains(where: { $0.caseInsensitiveCompare(trimmed) == .orderedSame }) {
                playlists.append(trimmed)
            }
        case .track:
            if !files.contains(where: { $0.caseInsensitiveCompare(trimmed) == .orderedSame }) {
                files.append(trimmed)
            }
        }
    }

    private func removeEntry(_ entry: MCPScopeChipEntry) {
        switch entry.kind {
        case .folder:
            folders.removeAll { $0 == entry.rawValue }
        case .playlist:
            playlists.removeAll { $0 == entry.rawValue }
        case .track:
            files.removeAll { $0 == entry.rawValue }
        }
    }
}
#endif
