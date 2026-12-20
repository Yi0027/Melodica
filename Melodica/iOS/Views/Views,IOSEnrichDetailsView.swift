// Views,IOSEnrichDetailsView.swift
// Modal sheet displaying multi-phase library scanning, thumbnail generation, and waveform caching progress on iOS.

#if os(iOS)
import SwiftUI

/// Displays detailed progress, phase breakdown, and estimated remaining time for background library enrichment.
struct IOSEnrichDetailsView: View {
    @ObservedObject var libraryVM: LibraryViewModel
    @ObservedObject private var settings = SettingsManager.shared
    @ObservedObject private var theme = IOSThemeManager.shared
    @Environment(\.dismiss) private var dismiss

    private var phaseName: String {
        switch libraryVM.enrichPhase {
        case 1: return NSLocalizedString("phase_scanning", comment: "")
        case 2: return NSLocalizedString("phase_thumbnails", comment: "")
        case 3: return NSLocalizedString("phase_waveforms", comment: "")
        default: return "..."
        }
    }

    private var phaseIcon: String {
        switch libraryVM.enrichPhase {
        case 1: return "doc.text.magnifyingglass"
        case 2: return "photo.stack.fill"
        case 3: return "waveform.path"
        default: return "hourglass"
        }
    }

    private var percentCompleted: Double {
        guard libraryVM.enrichProgress.total > 0 else { return 0 }
        return Double(libraryVM.enrichProgress.current) / Double(libraryVM.enrichProgress.total)
    }

    private var maxPhases: Int {
        settings.waveformCacheMode == "active" ? 3 : 2
    }

    var body: some View {
        NavigationStack {
            ScrollView {
                VStack(spacing: 20) {
                    // Phase Badge
                    VStack(spacing: 6) {
                        Text(String(format: NSLocalizedString("phase_format", comment: ""), libraryVM.enrichPhase, maxPhases))
                            .font(.system(size: 26, weight: .bold))
                            .foregroundColor(theme.accentColor)

                        HStack(spacing: 6) {
                            Image(systemName: phaseIcon)
                                .font(.system(size: 14))
                            Text(phaseName)
                                .font(.system(size: 15, weight: .medium))
                        }
                        .foregroundColor(Color(uiColor: .secondaryLabel))
                    }
                    .frame(maxWidth: .infinity)
                    .padding(.vertical, 16)
                    .background(Color(uiColor: .secondarySystemBackground))
                    .clipShape(RoundedRectangle(cornerRadius: 16, style: .continuous))

                    // Progress Bar & Counts
                    VStack(spacing: 10) {
                        GeometryReader { geo in
                            ZStack(alignment: .leading) {
                                Capsule()
                                    .fill(Color(uiColor: .tertiarySystemFill))
                                    .frame(height: 10)

                                Capsule()
                                    .fill(theme.accentColor)
                                    .frame(width: max(0, min(geo.size.width * percentCompleted, geo.size.width)), height: 10)
                                    .animation(.easeOut(duration: 0.3), value: percentCompleted)
                            }
                        }
                        .frame(height: 10)

                        HStack {
                            Text("\(libraryVM.enrichProgress.current) / \(libraryVM.enrichProgress.total)")
                                .font(.system(size: 13, weight: .medium, design: .monospaced))
                                .foregroundColor(Color(uiColor: .secondaryLabel))

                            Spacer()

                            Text(String(format: "%.0f%%", percentCompleted * 100))
                                .font(.system(size: 15, weight: .bold, design: .monospaced))
                                .foregroundColor(theme.accentColor)
                        }
                    }
                    .padding(16)
                    .background(Color(uiColor: .secondarySystemBackground))
                    .clipShape(RoundedRectangle(cornerRadius: 16, style: .continuous))

                    // Time Remaining
                    HStack {
                        Image(systemName: "clock")
                            .font(.system(size: 15))
                            .foregroundColor(Color(uiColor: .secondaryLabel))

                        Text(LocalizedStringKey("estimated_time"))
                            .font(.system(size: 14))
                            .foregroundColor(Color(uiColor: .secondaryLabel))

                        Spacer()

                        Text(libraryVM.enrichFormattedTime)
                            .font(.system(size: 15, weight: .semibold, design: .monospaced))
                            .foregroundColor(Color(uiColor: .label))
                    }
                    .padding(16)
                    .background(Color(uiColor: .secondarySystemBackground))
                    .clipShape(RoundedRectangle(cornerRadius: 16, style: .continuous))

                    // Folder queue if present
                    if libraryVM.folderQueueCount > 0 {
                        HStack(spacing: 8) {
                            Image(systemName: "folder.badge.plus")
                                .font(.system(size: 14))
                                .foregroundColor(theme.accentColor)

                            Text(String(format: NSLocalizedString("queue_folders_count", comment: ""), libraryVM.folderQueueCount))
                                .font(.system(size: 13))
                                .foregroundColor(Color(uiColor: .secondaryLabel))

                            Spacer()
                        }
                        .padding(14)
                        .background(Color(uiColor: .secondarySystemBackground))
                        .clipShape(RoundedRectangle(cornerRadius: 14, style: .continuous))
                    }

                    // Phases Breakdown List
                    VStack(alignment: .leading, spacing: 14) {
                        phaseRow(
                            phase: 1,
                            icon: "doc.text.magnifyingglass",
                            title: NSLocalizedString("phase_scanning", comment: ""),
                            desc: NSLocalizedString("phase_scanning_desc", comment: ""),
                            isActive: libraryVM.enrichPhase == 1,
                            isDone: libraryVM.enrichPhase > 1
                        )

                        Divider()

                        phaseRow(
                            phase: 2,
                            icon: "photo.stack.fill",
                            title: NSLocalizedString("phase_thumbnails", comment: ""),
                            desc: NSLocalizedString("phase_thumbnails_desc", comment: ""),
                            isActive: libraryVM.enrichPhase == 2,
                            isDone: libraryVM.enrichPhase > 2
                        )

                        if settings.waveformCacheMode == "active" {
                            Divider()

                            phaseRow(
                                phase: 3,
                                icon: "waveform.path",
                                title: NSLocalizedString("phase_waveforms", comment: ""),
                                desc: NSLocalizedString("phase_waveforms_desc", comment: ""),
                                isActive: libraryVM.enrichPhase == 3,
                                isDone: false
                            )
                        }
                    }
                    .padding(16)
                    .background(Color(uiColor: .secondarySystemBackground))
                    .clipShape(RoundedRectangle(cornerRadius: 16, style: .continuous))

                    // Dismiss Button
                    Button {
                        dismiss()
                    } label: {
                        Text(LocalizedStringKey("done"))
                            .font(.system(size: 16, weight: .semibold))
                            .foregroundColor(theme.accentColor)
                            .frame(maxWidth: .infinity)
                            .frame(height: 50)
                            .background(theme.accentColor.opacity(0.12))
                            .clipShape(RoundedRectangle(cornerRadius: 14, style: .continuous))
                    }
                }
                .padding(20)
            }
            .navigationTitle(LocalizedStringKey("enrichment_progress"))
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .confirmationAction) {
                    Button(LocalizedStringKey("done")) {
                        dismiss()
                    }
                    .foregroundColor(theme.accentColor)
                }
            }
        }
    }

    private func phaseRow(phase: Int, icon: String, title: String, desc: String, isActive: Bool, isDone: Bool) -> some View {
        HStack(spacing: 12) {
            ZStack {
                Circle()
                    .fill(isDone ? theme.accentColor : (isActive ? theme.accentColor.opacity(0.2) : Color(uiColor: .tertiarySystemFill)))
                    .frame(width: 28, height: 28)

                if isDone {
                    Image(systemName: "checkmark")
                        .font(.system(size: 12, weight: .bold))
                        .foregroundColor(.white)
                } else if isActive {
                    ProgressView()
                        .progressViewStyle(CircularProgressViewStyle(tint: theme.accentColor))
                        .scaleEffect(0.7)
                } else {
                    Image(systemName: icon)
                        .font(.system(size: 12))
                        .foregroundColor(Color(uiColor: .tertiaryLabel))
                }
            }

            VStack(alignment: .leading, spacing: 2) {
                Text(title)
                    .font(.system(size: 14, weight: isActive ? .semibold : .medium))
                    .foregroundColor(isActive ? Color(uiColor: .label) : Color(uiColor: .secondaryLabel))

                Text(desc)
                    .font(.system(size: 12))
                    .foregroundColor(Color(uiColor: .tertiaryLabel))
            }

            Spacer()
        }
    }
}
#endif
