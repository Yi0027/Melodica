// Views,IOSDeveloperDiagnosticsView.swift
// Interactive developer self-test suite, test tone generator, and markdown report exporter for iOS.

#if os(iOS)
import SwiftUI
import UIKit

/// Runs internal diagnostic self-tests, plays a 440Hz test tone, and exports Markdown reports on iOS.
struct IOSDeveloperDiagnosticsView: View {
    @ObservedObject private var diagnostics = DeveloperDiagnosticsService.shared
    @ObservedObject private var theme = IOSThemeManager.shared

    @State private var selectedCategory: DiagnosticCategory = .all
    @State private var expandedTestIDs: Set<String> = []
    @State private var copiedBannerVisible: Bool = false

    private var filteredResults: [DiagnosticTestResult] {
        diagnostics.results.filter { selectedCategory == .all || $0.category == selectedCategory }
    }

    private var passedCount: Int {
        filteredResults.filter { $0.status == .passed }.count
    }

    private var warningCount: Int {
        filteredResults.filter { $0.status == .warning }.count
    }

    private var failedCount: Int {
        filteredResults.filter { $0.status == .failed }.count
    }

    private var totalDurationMs: Double {
        filteredResults.reduce(0.0) { $0 + $1.durationMs }
    }

    var body: some View {
        List {
            // Category filter pills
            Section {
                ScrollView(.horizontal, showsIndicators: false) {
                    HStack(spacing: 8) {
                        ForEach(DiagnosticCategory.allCases) { cat in
                            let isSelected = selectedCategory == cat
                            Button {
                                HapticFeedbackService.shared.selection()
                                selectedCategory = cat
                            } label: {
                                HStack(spacing: 5) {
                                    Image(systemName: cat.icon)
                                        .font(.system(size: 12, weight: .semibold))
                                    Text(cat.title)
                                        .font(.system(size: 13, weight: isSelected ? .semibold : .medium))
                                }
                                .padding(.horizontal, 12)
                                .padding(.vertical, 7)
                                .background(isSelected ? theme.accentColor : Color(uiColor: .secondarySystemFill))
                                .foregroundColor(isSelected ? .white : .primary)
                                .clipShape(Capsule())
                            }
                            .buttonStyle(.plain)
                        }
                    }
                    .padding(.vertical, 4)
                }
            }

            // Summary & Controls
            Section(header: Text(LocalizedStringKey("dev_diag_controls"))) {
                HStack(spacing: 12) {
                    statusPill(labelKey: "dev_diag_passed", value: "\(passedCount)", color: .green)
                    statusPill(labelKey: "dev_diag_warnings", value: "\(warningCount)", color: .orange)
                    statusPill(labelKey: "dev_diag_failed", value: "\(failedCount)", color: .red)
                    statusPill(labelKey: "dev_diag_time", value: String(format: "%.0f ms", totalDurationMs), color: theme.accentColor)
                }
                .padding(.vertical, 4)

                Button {
                    Task {
                        if selectedCategory == .all {
                            await diagnostics.runAll()
                        } else {
                            await diagnostics.runCategory(selectedCategory)
                        }
                    }
                } label: {
                    HStack {
                        if diagnostics.isRunningAll {
                            ProgressView()
                                .controlSize(.small)
                            Text(LocalizedStringKey("dev_diag_running"))
                        } else {
                            Label(
                                selectedCategory == .all
                                    ? NSLocalizedString("dev_diag_run_all", comment: "Run All Tests")
                                    : String(format: NSLocalizedString("dev_diag_run_category_format", comment: "Run %@"), selectedCategory.title),
                                systemImage: "play.circle.fill"
                            )
                            .foregroundColor(theme.accentColor)
                        }
                    }
                }
                .disabled(diagnostics.isRunningAll)

                Button {
                    if diagnostics.toneIsPlaying {
                        diagnostics.stopTestTone()
                    } else {
                        diagnostics.playTestTone(frequency: 440.0, duration: 2.0)
                    }
                } label: {
                    Label(
                        LocalizedStringKey(diagnostics.toneIsPlaying ? "dev_diag_stop_tone" : "dev_diag_play_tone"),
                        systemImage: diagnostics.toneIsPlaying ? "stop.circle.fill" : "waveform"
                    )
                    .foregroundColor(diagnostics.toneIsPlaying ? .red : .primary)
                }

                HStack {
                    ShareLink(item: diagnostics.generateReport()) {
                        Label(LocalizedStringKey("dev_diag_share_report"), systemImage: "square.and.arrow.up")
                    }

                    Spacer()

                    Button {
                        UIPasteboard.general.string = diagnostics.generateReport()
                        HapticFeedbackService.shared.notification(.success)
                        withAnimation {
                            copiedBannerVisible = true
                        }
                        DispatchQueue.main.asyncAfter(deadline: .now() + 2.0) {
                            withAnimation {
                                copiedBannerVisible = false
                            }
                        }
                    } label: {
                        Text(LocalizedStringKey(copiedBannerVisible ? "copied" : "copy"))
                            .font(.system(size: 13, weight: .semibold))
                            .foregroundColor(theme.accentColor)
                    }
                    .buttonStyle(.plain)
                }

                Button(role: .destructive) {
                    diagnostics.resetTestRegistry()
                    expandedTestIDs.removeAll()
                } label: {
                    Label(LocalizedStringKey("reset"), systemImage: "arrow.counterclockwise")
                }
                .disabled(diagnostics.isRunningAll)
            }

            // Test Results
            Section(header: Text(LocalizedStringKey("dev_diag_results"))) {
                ForEach(filteredResults) { result in
                    DisclosureGroup(
                        isExpanded: Binding(
                            get: { expandedTestIDs.contains(result.id) },
                            set: { open in
                                if open {
                                    expandedTestIDs.insert(result.id)
                                } else {
                                    expandedTestIDs.remove(result.id)
                                }
                            }
                        )
                    ) {
                        VStack(alignment: .leading, spacing: 8) {
                            Text(result.summary)
                                .font(.system(size: 13, weight: .medium))
                                .foregroundColor(.primary)

                            if !result.logs.isEmpty {
                                VStack(alignment: .leading, spacing: 4) {
                                    ForEach(Array(result.logs.enumerated()), id: \.offset) { _, line in
                                        Text(line)
                                            .font(.system(size: 11, design: .monospaced))
                                            .foregroundColor(.secondary)
                                            .textSelection(.enabled)
                                    }
                                }
                                .padding(8)
                                .frame(maxWidth: .infinity, alignment: .leading)
                                .background(Color(uiColor: .secondarySystemBackground))
                                .cornerRadius(8)
                            }

                            HStack {
                                Text(result.category.title)
                                    .font(.system(size: 11))
                                    .foregroundColor(.secondary)
                                Spacer()
                                Button {
                                    Task {
                                        await diagnostics.runTest(id: result.id)
                                    }
                                } label: {
                                    Label(LocalizedStringKey("dev_diag_run_single"), systemImage: "play")
                                        .font(.system(size: 12, weight: .semibold))
                                        .foregroundColor(theme.accentColor)
                                }
                                .buttonStyle(.plain)
                                .disabled(diagnostics.isRunningAll)
                            }
                        }
                        .padding(.vertical, 4)
                    } label: {
                        HStack(spacing: 10) {
                            statusIcon(for: result.status)

                            VStack(alignment: .leading, spacing: 2) {
                                Text(result.name)
                                    .font(.system(size: 14, weight: .medium))
                                    .foregroundColor(.primary)
                                Text(result.summary)
                                    .font(.system(size: 12))
                                    .foregroundColor(.secondary)
                                    .lineLimit(1)
                            }

                            Spacer()

                            if result.durationMs > 0 {
                                Text(String(format: "%.1f ms", result.durationMs))
                                    .font(.system(size: 11, weight: .medium, design: .monospaced))
                                    .foregroundColor(.secondary)
                            }
                        }
                    }
                }
            }
        }
        .navigationTitle(LocalizedStringKey("dev_diagnostics_title"))
        .navigationBarTitleDisplayMode(.inline)
        .onDisappear {
            diagnostics.stopTestTone()
        }
    }

    private func statusPill(labelKey: String, value: String, color: Color) -> some View {
        VStack(spacing: 2) {
            Text(value)
                .font(.system(size: 14, weight: .bold, design: .monospaced))
                .foregroundColor(color)
            Text(LocalizedStringKey(labelKey))
                .font(.system(size: 10))
                .foregroundColor(.secondary)
                .lineLimit(1)
        }
        .frame(maxWidth: .infinity)
        .padding(.vertical, 6)
        .background(color.opacity(0.1))
        .cornerRadius(8)
    }

    @ViewBuilder
    private func statusIcon(for status: DiagnosticTestStatus) -> some View {
        switch status {
        case .passed:
            Image(systemName: "checkmark.circle.fill")
                .foregroundColor(.green)
        case .warning:
            Image(systemName: "exclamationmark.triangle.fill")
                .foregroundColor(.orange)
        case .failed:
            Image(systemName: "xmark.octagon.fill")
                .foregroundColor(.red)
        case .running:
            ProgressView()
                .controlSize(.small)
        case .notRun:
            Image(systemName: "circle.dashed")
                .foregroundColor(.secondary)
        }
    }
}
#endif
