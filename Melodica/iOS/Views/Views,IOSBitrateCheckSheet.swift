// Views,IOSBitrateCheckSheet.swift
// Audio quality and fake-lossless verification sheet for iOS supporting single and batch ScanSession queues.

#if os(iOS)
import SwiftUI

/// Sheet view presenting active or completed FakeDetector `ScanSession` results with per-track forensic breakdown.
struct IOSBitrateCheckSheet: View {
    @ObservedObject var coordinator: IOSBitrateScanCoordinator
    @Environment(\.dismiss) private var dismiss
    @ObservedObject private var theme = IOSThemeManager.shared

    @State private var headerIsOffscreen: Bool = false
    @State private var expandedItemIDs: Set<UUID> = []

    private var session: ScanSession { coordinator.session }

    var body: some View {
        NavigationStack {
            ZStack(alignment: .topTrailing) {
                ScrollView(.vertical, showsIndicators: true) {
                    VStack(spacing: 18) {
                        if session.items.count == 1, let singleItem = session.items.first {
                            singleTrackView(item: singleItem)
                        } else if session.items.count > 1 {
                            batchHeaderView
                            batchQueueListView
                        } else {
                            emptySessionView
                        }
                        Spacer().frame(height: 24)
                    }
                    .padding(.horizontal, 20)
                    .padding(.top, 16)
                }
                .onScrollGeometryChange(for: CGFloat.self) { geo in
                    geo.contentOffset.y
                } action: { _, newOffset in
                    let offscreen = newOffset > 140
                    if offscreen != headerIsOffscreen {
                        withAnimation(.easeInOut(duration: 0.18)) {
                            headerIsOffscreen = offscreen
                        }
                    }
                }

                if headerIsOffscreen && session.state != .idle {
                    compactFloatingBadge
                        .padding(.top, 10)
                        .padding(.trailing, 16)
                        .transition(.opacity.combined(with: .scale(scale: 0.92)))
                }
            }
            .navigationTitle(NSLocalizedString("bitrate_check_title", comment: "Audio Quality Check"))
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    if session.state == .scanning {
                        Button(role: .destructive) {
                            coordinator.cancelAndReset()
                            dismiss()
                        } label: {
                            Text(NSLocalizedString("stop", comment: "Stop"))
                                .foregroundColor(.red)
                        }
                    } else if session.state == .finished {
                        Button(NSLocalizedString("clear", comment: "Clear")) {
                            coordinator.cancelAndReset()
                            dismiss()
                        }
                    }
                }

                ToolbarItem(placement: .confirmationAction) {
                    Button {
                        if session.state == .finished {
                            coordinator.cancelAndReset()
                        } else {
                            coordinator.isPresented = false
                        }
                        dismiss()
                    } label: {
                        Text(session.state == .scanning
                             ? NSLocalizedString("minimize", comment: "Minimize")
                             : NSLocalizedString("done", comment: "Done"))
                            .font(.system(size: 16, weight: .semibold))
                            .foregroundColor(theme.accentColor)
                    }
                }
            }
            .onAppear {
                coordinator.hasUnreadCompletion = false
            }
            .onChange(of: session.state) { _, newState in
                if coordinator.isPresented && newState == .finished {
                    coordinator.hasUnreadCompletion = false
                }
            }
        }
        .presentationDetents([.medium, .large])
        .presentationDragIndicator(.visible)
    }

    // MARK: - Single Track Layout

    @ViewBuilder
    private func singleTrackView(item: ScanSession.Item) -> some View {
        trackHeaderCard(item.track)

        scanRingView(
            progress: item.status == .scanning ? session.currentTrackFraction : (item.status == .queued ? 0.05 : 1.0),
            isScanning: item.status == .scanning || item.status == .queued,
            stageLabel: item.status == .scanning ? session.currentStageLabel : BitrateAnalyzer.ScanStage.opened.label,
            result: item.result,
            failed: item.status == .failed,
            completedText: nil
        )
        .frame(width: 170, height: 170)
        .padding(.vertical, 6)

        if let r = item.result {
            verdictBannerView(r)
                .transition(.opacity.combined(with: .scale(scale: 0.96)))
            forensicDetailsCard(r)
                .transition(.opacity)
            if !r.reasons.isEmpty {
                reasonsCardView(r)
                    .transition(.opacity)
            }
        } else if item.status == .failed {
            scanFailedView(itemID: item.id)
                .transition(.opacity)
        }
    }

    // MARK: - Batch Queue Layout

    private var batchHeaderView: some View {
        VStack(spacing: 12) {
            scanRingView(
                progress: coordinator.overallProgress,
                isScanning: session.state == .scanning,
                stageLabel: session.state == .scanning ? session.currentStageLabel : nil,
                result: nil,
                failed: false,
                completedText: "\(session.completedCount) / \(session.total)"
            )
            .frame(width: 164, height: 164)

            Text(batchQueueStatusLabel)
                .font(.system(size: 13, weight: .medium))
                .foregroundColor(Color(uiColor: .secondaryLabel))
                .monospacedDigit()
        }
        .frame(maxWidth: .infinity)
        .padding(.vertical, 6)
    }

    private var batchQueueListView: some View {
        LazyVStack(spacing: 10) {
            ForEach(session.items) { item in
                let isExpanded = expandedItemIDs.contains(item.id)
                VStack(alignment: .leading, spacing: 10) {
                    Button {
                        guard item.result != nil || item.status == .failed else { return }
                        withAnimation(.easeInOut(duration: 0.18)) {
                            if isExpanded {
                                expandedItemIDs.remove(item.id)
                            } else {
                                expandedItemIDs.insert(item.id)
                            }
                        }
                    } label: {
                        HStack(spacing: 12) {
                            statusIcon(for: item)
                                .frame(width: 22, height: 22)

                            VStack(alignment: .leading, spacing: 2) {
                                Text(item.track.title.isEmpty ? item.track.fileName : item.track.title)
                                    .font(.system(size: 14, weight: .semibold))
                                    .foregroundColor(Color(uiColor: .label))
                                    .lineLimit(1)
                                Text(item.track.artist)
                                    .font(.system(size: 12))
                                    .foregroundColor(Color(uiColor: .secondaryLabel))
                                    .lineLimit(1)
                            }

                            Spacer(minLength: 8)

                            Text(batchTrailingText(for: item))
                                .font(.system(size: 11, weight: .medium, design: .monospaced))
                                .foregroundColor(item.result.map { verdictColor($0.verdict) } ?? Color(uiColor: .secondaryLabel))
                                .lineLimit(1)

                            if item.result != nil || item.status == .failed {
                                Image(systemName: "chevron.right")
                                    .font(.system(size: 11, weight: .semibold))
                                    .foregroundColor(Color(uiColor: .tertiaryLabel))
                                    .rotationEffect(.degrees(isExpanded ? 90 : 0))
                            }
                        }
                        .contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)

                    if isExpanded {
                        if let r = item.result {
                            verdictBannerView(r)
                            forensicDetailsCard(r)
                            if !r.reasons.isEmpty {
                                reasonsCardView(r)
                            }
                        } else if item.status == .failed {
                            scanFailedView(itemID: item.id)
                        }
                    }
                }
                .padding(14)
                .background(Color(uiColor: .secondarySystemGroupedBackground))
                .cornerRadius(14)
            }
        }
    }

    private var batchQueueStatusLabel: String {
        switch session.state {
        case .idle:
            return NSLocalizedString("scan_ready", comment: "Ready")
        case .scanning:
            return String(format: NSLocalizedString("scan_remaining", comment: ""), session.remainingCount, session.total)
        case .finished:
            return String(format: NSLocalizedString("scan_complete", comment: ""), session.total)
        }
    }

    private func batchTrailingText(for item: ScanSession.Item) -> String {
        if let r = item.result {
            let kbps = r.declaredKbps.map { "\($0) kbps" } ?? "—"
            return "\(kbps) · \(r.verdict.localized)"
        }
        switch item.status {
        case .queued:
            return NSLocalizedString("queued", comment: "Queued")
        case .scanning:
            return item.stageLabel
        case .failed:
            return NSLocalizedString("scan_failed", comment: "Failed")
        case .done:
            return NSLocalizedString("scan_done_short", comment: "Done")
        }
    }

    @ViewBuilder
    private func statusIcon(for item: ScanSession.Item) -> some View {
        switch item.status {
        case .queued:
            Image(systemName: "circle.dashed")
                .font(.system(size: 16))
                .foregroundColor(Color(uiColor: .tertiaryLabel))
        case .scanning:
            ProgressView()
                .tint(theme.accentColor)
        case .failed:
            Image(systemName: "exclamationmark.triangle.fill")
                .font(.system(size: 16))
                .foregroundColor(.orange)
        case .done:
            if let r = item.result {
                Image(systemName: verdictIcon(r.verdict))
                    .font(.system(size: 16))
                    .foregroundColor(verdictColor(r.verdict))
            } else {
                Image(systemName: "checkmark.circle.fill")
                    .font(.system(size: 16))
                    .foregroundColor(.green)
            }
        }
    }

    // MARK: - Compact Floating Badge

    private var compactFloatingBadge: some View {
        let prog = coordinator.overallProgress
        let isFinished = session.state == .finished
        return HStack(spacing: 8) {
            if isFinished {
                Image(systemName: "checkmark.circle.fill")
                    .font(.system(size: 14, weight: .semibold))
                    .foregroundColor(.green)
                Text("\(session.completedCount)/\(session.total)")
                    .font(.system(size: 12, weight: .bold, design: .monospaced))
            } else {
                Text("\(Int(prog * 100))%")
                    .font(.system(size: 12, weight: .bold, design: .rounded))
                    .monospacedDigit()
                ZStack {
                    Circle().stroke(Color.primary.opacity(0.15), lineWidth: 2.5)
                    Circle()
                        .trim(from: 0, to: CGFloat(max(0.02, min(1, prog))))
                        .stroke(theme.accentColor, style: StrokeStyle(lineWidth: 2.5, lineCap: .round))
                        .rotationEffect(.degrees(-90))
                }
                .frame(width: 18, height: 18)
            }
        }
        .padding(.horizontal, 12)
        .padding(.vertical, 6)
        .liquidGlass(Capsule(), interactive: false)
        .shadow(color: .black.opacity(0.15), radius: 6, y: 2)
    }

    // MARK: - Shared Subviews

    private var emptySessionView: some View {
        VStack(spacing: 12) {
            Image(systemName: "waveform.badge.magnifyingglass")
                .font(.system(size: 40))
                .foregroundColor(.secondary)
            Text(NSLocalizedString("scan_ready", comment: "Ready"))
                .font(.headline)
                .foregroundColor(.secondary)
        }
        .padding(.top, 80)
    }

    private func trackHeaderCard(_ track: Track) -> some View {
        HStack(spacing: 14) {
            IOSArtworkView(
                artURL: track.thumbURL(size: "84") ?? track.albumArtURL,
                trackURL: track.url,
                size: 56,
                cornerRadius: 10
            )

            VStack(alignment: .leading, spacing: 4) {
                Text(track.title.isEmpty ? track.fileName : track.title)
                    .font(.system(size: 16, weight: .semibold))
                    .foregroundColor(Color(uiColor: .label))
                    .lineLimit(1)

                Text(track.artist)
                    .font(.system(size: 14))
                    .foregroundColor(Color(uiColor: .secondaryLabel))
                    .lineLimit(1)

                HStack(spacing: 8) {
                    Text(track.url.pathExtension.uppercased())
                        .font(.system(size: 11, weight: .bold))
                        .foregroundColor(Color(uiColor: .secondaryLabel))
                        .padding(.horizontal, 6)
                        .padding(.vertical, 2)
                        .background(Color(uiColor: .tertiarySystemFill))
                        .cornerRadius(4)

                    if track.duration > 0 {
                        Text(formatTime(track.duration))
                            .font(.system(size: 12))
                            .foregroundColor(Color(uiColor: .tertiaryLabel))
                    }
                }
            }

            Spacer()
        }
        .padding(14)
        .background(Color(uiColor: .secondarySystemGroupedBackground))
        .cornerRadius(14)
    }

    private func scanRingView(
        progress: Double,
        isScanning: Bool,
        stageLabel: String?,
        result: BitrateAnalyzer.Result?,
        failed: Bool,
        completedText: String?
    ) -> some View {
        let finished = !isScanning && !failed
        return ZStack {
            Circle()
                .stroke(Color(uiColor: .tertiarySystemFill), lineWidth: 10)

            Circle()
                .trim(from: 0, to: CGFloat(min(max(progress, 0.01), 1.0)))
                .stroke(
                    finished && result == nil ? Color.green : (result.map { verdictColor($0.verdict) } ?? theme.accentColor),
                    style: StrokeStyle(lineWidth: 10, lineCap: .round)
                )
                .rotationEffect(.degrees(-90))
                .animation(.easeOut(duration: 0.15), value: progress)

            VStack(spacing: 4) {
                if isScanning {
                    Text("\(Int(progress * 100))%")
                        .font(.system(size: 32, weight: .bold, design: .rounded))
                        .monospacedDigit()
                        .foregroundColor(Color(uiColor: .label))

                    if let stageLabel, !stageLabel.isEmpty {
                        Text(stageLabel)
                            .font(.system(size: 12, weight: .medium))
                            .foregroundColor(Color(uiColor: .secondaryLabel))
                            .multilineTextAlignment(.center)
                            .lineLimit(2)
                            .padding(.horizontal, 10)
                    }
                } else if let result {
                    Image(systemName: verdictIcon(result.verdict))
                        .font(.system(size: 38, weight: .semibold))
                        .foregroundColor(verdictColor(result.verdict))

                    Text(result.verdict.localized)
                        .font(.system(size: 14, weight: .bold))
                        .foregroundColor(Color(uiColor: .label))
                        .multilineTextAlignment(.center)
                        .padding(.horizontal, 10)
                } else if failed {
                    Image(systemName: "exclamationmark.triangle.fill")
                        .font(.system(size: 36))
                        .foregroundColor(Color(uiColor: .systemOrange))

                    Text(NSLocalizedString("scan_failed", comment: "Scan Failed"))
                        .font(.system(size: 13, weight: .medium))
                        .foregroundColor(Color(uiColor: .secondaryLabel))
                } else {
                    Image(systemName: "checkmark")
                        .font(.system(size: 38, weight: .light))
                        .foregroundColor(.green)
                    Text(NSLocalizedString("scan_done_short", comment: "Done"))
                        .font(.system(size: 12, weight: .medium))
                        .foregroundColor(Color(uiColor: .secondaryLabel))
                }

                if let completedText {
                    Text(completedText)
                        .font(.system(size: 11, design: .monospaced))
                        .foregroundColor(Color(uiColor: .tertiaryLabel))
                }
            }
        }
    }

    private func verdictBannerView(_ r: BitrateAnalyzer.Result) -> some View {
        HStack(alignment: .top, spacing: 14) {
            Image(systemName: verdictIcon(r.verdict))
                .font(.system(size: 24, weight: .semibold))
                .foregroundColor(verdictColor(r.verdict))
                .padding(.top, 2)

            VStack(alignment: .leading, spacing: 4) {
                Text(r.verdict.localized)
                    .font(.system(size: 16, weight: .bold))
                    .foregroundColor(Color(uiColor: .label))

                Text(verdictExplanation(r))
                    .font(.system(size: 13))
                    .foregroundColor(Color(uiColor: .secondaryLabel))
                    .fixedSize(horizontal: false, vertical: true)
                    .textSelection(.enabled)
            }

            Spacer()
        }
        .padding(14)
        .background(verdictColor(r.verdict).opacity(0.12))
        .overlay(
            RoundedRectangle(cornerRadius: 14)
                .stroke(verdictColor(r.verdict).opacity(0.3), lineWidth: 1)
        )
        .cornerRadius(14)
    }

    private func forensicDetailsCard(_ r: BitrateAnalyzer.Result) -> some View {
        VStack(spacing: 10) {
            metricRow(
                title: NSLocalizedString("scan_file", comment: "File"),
                value: r.track.url.lastPathComponent
            )

            Divider()

            metricRow(
                title: NSLocalizedString("scan_format", comment: "Format"),
                value: r.containerFormat
            )

            Divider()

            metricRow(
                title: NSLocalizedString("scan_sample_rate", comment: "Sample Rate"),
                value: "\(r.sampleRate) Hz"
            )

            if let kbps = r.declaredKbps {
                Divider()
                metricRow(
                    title: NSLocalizedString("scan_declared", comment: "Declared Bitrate"),
                    value: "\(kbps) kbps (\(r.declaredSource))"
                )
            }

            if r.effectiveKbps > 0 {
                Divider()
                metricRow(
                    title: NSLocalizedString("scan_effective", comment: "Effective Bitrate"),
                    value: "~\(r.effectiveKbps) kbps"
                )
            }

            Divider()
            metricRow(
                title: NSLocalizedString("scan_cutoff", comment: "Cutoff Frequency"),
                value: r.cutoffHz > 0
                    ? String(format: "%.1f kHz", r.cutoffHz / 1000.0)
                    : NSLocalizedString("cutoff_full_spectrum", comment: "No cutoff detected")
            )

            if !r.evidenceFamilies.isEmpty {
                Divider()
                metricRow(
                    title: NSLocalizedString("scan_families", comment: "Evidence Families"),
                    value: r.evidenceFamilies.sorted().joined(separator: ", ")
                )
            }

            Divider()
            metricRow(
                title: NSLocalizedString("scan_score", comment: "Score"),
                value: "\(r.score)/86"
            )
        }
        .padding(14)
        .background(Color(uiColor: .secondarySystemGroupedBackground))
        .cornerRadius(14)
    }

    private func metricRow(title: String, value: String) -> some View {
        HStack(alignment: .top, spacing: 12) {
            Text(title)
                .font(.system(size: 13))
                .foregroundColor(Color(uiColor: .secondaryLabel))

            Spacer()

            Text(value)
                .font(.system(size: 13, weight: .semibold, design: .rounded))
                .foregroundColor(Color(uiColor: .label))
                .multilineTextAlignment(.trailing)
                .textSelection(.enabled)
        }
    }

    private func reasonsCardView(_ r: BitrateAnalyzer.Result) -> some View {
        VStack(alignment: .leading, spacing: 10) {
            Text(NSLocalizedString("scan_reasons", comment: "Analysis Findings"))
                .font(.system(size: 14, weight: .semibold))
                .foregroundColor(Color(uiColor: .secondaryLabel))
                .padding(.leading, 2)

            VStack(alignment: .leading, spacing: 8) {
                ForEach(r.reasons, id: \.self) { reason in
                    HStack(alignment: .top, spacing: 8) {
                        Image(systemName: "circle.fill")
                            .font(.system(size: 6))
                            .foregroundColor(theme.accentColor)
                            .padding(.top, 6)

                        Text(reason)
                            .font(.system(size: 13))
                            .foregroundColor(Color(uiColor: .label))
                            .fixedSize(horizontal: false, vertical: true)
                            .textSelection(.enabled)
                    }
                }
            }
            .padding(14)
            .frame(maxWidth: .infinity, alignment: .leading)
            .background(Color(uiColor: .secondarySystemGroupedBackground))
            .cornerRadius(14)
        }
    }

    private func scanFailedView(itemID: UUID) -> some View {
        VStack(spacing: 12) {
            Text(NSLocalizedString("scan_failed_desc", comment: "Could not decode or analyze this audio file."))
                .font(.system(size: 14))
                .foregroundColor(Color(uiColor: .secondaryLabel))
                .multilineTextAlignment(.center)
                .padding(.horizontal, 12)

            Button {
                coordinator.retry(itemID: itemID)
            } label: {
                Text(NSLocalizedString("retry", comment: "Retry"))
                    .font(.system(size: 15, weight: .semibold))
                    .foregroundColor(theme.accentColor)
            }
            .buttonStyle(.plain)
        }
        .padding(16)
    }

    // MARK: - Verdict Helpers

    private func verdictIcon(_ v: VerdictResult) -> String {
        switch v {
        case .authentic:             return "checkmark.shield.fill"
        case .warning:               return "exclamationmark.circle.fill"
        case .suspicious:            return "exclamationmark.triangle.fill"
        case .fakeCertain:           return "xmark.octagon.fill"
        case .suspectedDoubleEncode: return "arrow.triangle.2.circlepath.circle.fill"
        case .notAssessed:           return "questionmark.circle.fill"
        }
    }

    private func verdictColor(_ v: VerdictResult) -> Color {
        switch v {
        case .authentic:             return Color(uiColor: .systemGreen)
        case .warning:               return Color(uiColor: .systemYellow)
        case .suspicious:            return Color(uiColor: .systemOrange)
        case .fakeCertain:           return Color(uiColor: .systemRed)
        case .suspectedDoubleEncode: return Color(uiColor: .systemPurple)
        case .notAssessed:           return Color(uiColor: .secondaryLabel)
        }
    }

    private func verdictExplanation(_ r: BitrateAnalyzer.Result) -> String {
        switch r.verdict {
        case .authentic:
            return NSLocalizedString("verdict_authentic_desc", comment: "Audio exhibits authentic high-frequency spectrum consistent with lossless encoding.")
        case .warning:
            return NSLocalizedString("verdict_warning_desc", comment: "Slight anomaly detected in the high frequency spectrum; likely authentic or benign transcode.")
        case .suspicious:
            return NSLocalizedString("verdict_suspicious_desc", comment: "Characteristics indicate lossy compression artifacts or low-pass filtering.")
        case .fakeCertain:
            return NSLocalizedString("verdict_fake_desc", comment: "Decisive lossy cutoff detected. File is an upscaled/transcoded copy of a lossy original.")
        case .suspectedDoubleEncode:
            return NSLocalizedString("verdict_double_desc", comment: "Features suggest track was compressed multiple times across different lossy codecs.")
        case .notAssessed:
            return NSLocalizedString("verdict_not_assessed_desc", comment: "Audio properties could not be definitively matched against known encoder profiles.")
        }
    }

    private func formatTime(_ seconds: TimeInterval) -> String {
        guard !seconds.isNaN, seconds.isFinite, seconds > 0 else { return "0:00" }
        let mins = Int(seconds) / 60
        let secs = Int(seconds) % 60
        return String(format: "%d:%02d", mins, secs)
    }
}
#endif
