//
//  Views,ScrollingText.swift
//  Marquee scrolling text views for displaying long track titles and artist names on macOS and iOS.
//

#if os(macOS) || os(iOS)
import SwiftUI

// MARK: - Synchronized Track Info (Title + Artist + Optional Subtitle)

/// Two- or three-line marquee view that scrolls overflowing track title, artist, and optional metadata labels in synchronized cycles.
struct SynchronizedScrollingTrackInfo: View {
    let title: String
    let artist: String
    var subtitle: String? = nil
    var titleFont: Font = .system(size: 12, weight: .medium)
    var titleColor: Color = .primary
    var artistFont: Font = .system(size: 10.5)
    var artistColor: Color = .secondary
    var subtitleFont: Font = .system(size: 12, weight: .medium)
    var subtitleColor: Color = .secondary
    var spacing: CGFloat = 2
    var subtitleTopPadding: CGFloat = 0
    var speed: Double = 25
    var pauseDelay: Double = 2.0
    var gap: CGFloat = 36

    @State private var containerWidth: CGFloat = 0
    @State private var titleWidth: CGFloat = 0
    @State private var artistWidth: CGFloat = 0
    @State private var subtitleWidth: CGFloat = 0
    @State private var titleOffset: CGFloat = 0
    @State private var artistOffset: CGFloat = 0
    @State private var subtitleOffset: CGFloat = 0

    private enum MarqueeLine {
        case title
        case artist
        case subtitle
    }

    var body: some View {
        VStack(alignment: .leading, spacing: spacing) {
            marqueeRow(
                text: title,
                font: titleFont,
                color: titleColor,
                textWidth: titleWidth,
                offset: titleOffset
            )
            marqueeRow(
                text: artist,
                font: artistFont,
                color: artistColor,
                textWidth: artistWidth,
                offset: artistOffset
            )
            if let subtitle, !subtitle.isEmpty {
                marqueeRow(
                    text: subtitle,
                    font: subtitleFont,
                    color: subtitleColor,
                    textWidth: subtitleWidth,
                    offset: subtitleOffset
                )
                .padding(.top, subtitleTopPadding)
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(
            GeometryReader { geo in
                Color.clear.preference(
                    key: SynchronizedWidthKey.self,
                    value: geo.size.width
                )
            }
        )
        .background(
            VStack {
                Text(title.isEmpty ? " " : title)
                    .font(titleFont)
                    .lineLimit(1)
                    .fixedSize(horizontal: true, vertical: false)
                    .background(
                        GeometryReader { geo in
                            Color.clear.preference(
                                key: SynchronizedTitleWidthKey.self,
                                value: geo.size.width
                            )
                        }
                    )
                Text(artist.isEmpty ? " " : artist)
                    .font(artistFont)
                    .lineLimit(1)
                    .fixedSize(horizontal: true, vertical: false)
                    .background(
                        GeometryReader { geo in
                            Color.clear.preference(
                                key: SynchronizedArtistWidthKey.self,
                                value: geo.size.width
                            )
                        }
                    )
                if let subtitle, !subtitle.isEmpty {
                    Text(subtitle)
                        .font(subtitleFont)
                        .lineLimit(1)
                        .fixedSize(horizontal: true, vertical: false)
                        .background(
                            GeometryReader { geo in
                                Color.clear.preference(
                                    key: SynchronizedSubtitleWidthKey.self,
                                    value: geo.size.width
                                )
                            }
                        )
                }
            }
            .hidden()
        )
        .onPreferenceChange(SynchronizedWidthKey.self) { newWidth in
            containerWidth = newWidth
        }
        .onPreferenceChange(SynchronizedTitleWidthKey.self) { newWidth in
            titleWidth = newWidth
        }
        .onPreferenceChange(SynchronizedArtistWidthKey.self) { newWidth in
            artistWidth = newWidth
        }
        .onPreferenceChange(SynchronizedSubtitleWidthKey.self) { newWidth in
            subtitleWidth = newWidth
        }
        .task(id: "\(title)|\(artist)|\(subtitle ?? "")|\(Int(containerWidth))|\(Int(titleWidth))|\(Int(artistWidth))|\(Int(subtitleWidth))") {
            var resetTx = Transaction()
            resetTx.disablesAnimations = true
            withTransaction(resetTx) {
                titleOffset = 0
                artistOffset = 0
                subtitleOffset = 0
            }

            let needsScrollTitle = (titleWidth - containerWidth) > 1.0 && containerWidth > 0
            let needsScrollArtist = (artistWidth - containerWidth) > 1.0 && containerWidth > 0
            let needsScrollSubtitle = !(subtitle?.isEmpty ?? true) && (subtitleWidth - containerWidth) > 1.0 && containerWidth > 0

            var activeLines: [(line: MarqueeLine, distance: CGFloat, duration: Double)] = []
            if needsScrollTitle {
                let distance = titleWidth + gap
                activeLines.append((.title, distance, distance / speed))
            }
            if needsScrollArtist {
                let distance = artistWidth + gap
                activeLines.append((.artist, distance, distance / speed))
            }
            if needsScrollSubtitle {
                let distance = subtitleWidth + gap
                activeLines.append((.subtitle, distance, distance / speed))
            }

            guard !activeLines.isEmpty else { return }
            let sortedLines = activeLines.sorted { $0.duration < $1.duration }

            while !Task.isCancelled {
                // Pause at start (countdown before scroll begins)
                try? await Task.sleep(nanoseconds: UInt64(pauseDelay * 1_000_000_000))
                if Task.isCancelled { break }

                // All overflowing lines scroll together at the exact same speed
                for item in sortedLines {
                    withAnimation(.linear(duration: item.duration)) {
                        setOffset(-item.distance, for: item.line)
                    }
                }

                var elapsed: Double = 0
                var tx = Transaction()
                tx.disablesAnimations = true

                for item in sortedLines {
                    let remaining = max(0, item.duration - elapsed)
                    if remaining > 0.001 {
                        try? await Task.sleep(nanoseconds: UInt64(remaining * 1_000_000_000))
                        if Task.isCancelled { return }
                        elapsed = item.duration
                    }
                    withTransaction(tx) {
                        setOffset(0, for: item.line)
                    }
                }
                // All offsets are now 0. Countdown (pauseDelay) runs before next scroll begins.
            }
        }
    }

    private func setOffset(_ value: CGFloat, for line: MarqueeLine) {
        switch line {
        case .title: titleOffset = value
        case .artist: artistOffset = value
        case .subtitle: subtitleOffset = value
        }
    }

    private func marqueeRow(
        text: String,
        font: Font,
        color: Color,
        textWidth: CGFloat,
        offset: CGFloat
    ) -> some View {
        let needsScroll = (textWidth - containerWidth) > 1.0 && containerWidth > 0
        return Text(text.isEmpty ? " " : text)
            .font(font)
            .lineLimit(1)
            .opacity(0)
            .frame(maxWidth: .infinity, alignment: .leading)
            .overlay(
                ZStack(alignment: .leading) {
                    if needsScroll {
                        HStack(spacing: gap) {
                            Text(text)
                                .font(font)
                                .foregroundColor(color)
                                .lineLimit(1)
                                .fixedSize(horizontal: true, vertical: false)

                            Text(text)
                                .font(font)
                                .foregroundColor(color)
                                .lineLimit(1)
                                .fixedSize(horizontal: true, vertical: false)
                        }
                        .offset(x: offset)
                        .frame(width: containerWidth, alignment: .leading)
                        .clipped()
                        .mask(marqueeMask(offset: offset))
                    } else {
                        Text(text)
                            .font(font)
                            .foregroundColor(color)
                            .lineLimit(1)
                            .frame(maxWidth: .infinity, alignment: .leading)
                    }
                },
                alignment: .leading
            )
    }

    private func marqueeMask(offset: CGFloat) -> some View {
        HStack(spacing: 0) {
            LinearGradient(
                colors: [offset < -2 ? Color.clear : Color.black, Color.black],
                startPoint: .leading,
                endPoint: .trailing
            )
            .frame(width: 8)

            Rectangle().fill(Color.black)

            LinearGradient(
                colors: [Color.black, Color.clear],
                startPoint: .leading,
                endPoint: .trailing
            )
            .frame(width: 12)
        }
    }
}

private struct SynchronizedWidthKey: PreferenceKey {
    static var defaultValue: CGFloat = 0
    static func reduce(value: inout CGFloat, nextValue: () -> CGFloat) {
        value = max(value, nextValue())
    }
}

private struct SynchronizedTitleWidthKey: PreferenceKey {
    static var defaultValue: CGFloat = 0
    static func reduce(value: inout CGFloat, nextValue: () -> CGFloat) {
        value = max(value, nextValue())
    }
}

private struct SynchronizedArtistWidthKey: PreferenceKey {
    static var defaultValue: CGFloat = 0
    static func reduce(value: inout CGFloat, nextValue: () -> CGFloat) {
        value = max(value, nextValue())
    }
}

private struct SynchronizedSubtitleWidthKey: PreferenceKey {
    static var defaultValue: CGFloat = 0
    static func reduce(value: inout CGFloat, nextValue: () -> CGFloat) {
        value = max(value, nextValue())
    }
}

// MARK: - Standalone Scrolling Text

/// Single-line marquee view that scrolls text horizontally when it exceeds the available container width.
struct ScrollingText: View {
    let text: String
    var font: Font = .system(size: 12)
    var color: Color = .primary
    var speed: Double = 25
    var pauseDelay: Double = 2.0
    var gap: CGFloat = 36
    var expandToFill: Bool = true
    
    @State private var textWidth: CGFloat = 0
    @State private var textHeight: CGFloat = 0
    @State private var containerWidth: CGFloat = 0
    @State private var offset: CGFloat = 0
    
    var body: some View {
        Text(text.isEmpty ? " " : text)
            .font(font)
            .lineLimit(1)
            .opacity(0)
            .frame(maxWidth: expandToFill ? .infinity : nil, alignment: .leading)
            .overlay(
                GeometryReader { geo in
                    let availableWidth = geo.size.width
                    let needsScroll = (textWidth - availableWidth) > 1.0 && availableWidth > 0
                    
                    ZStack(alignment: .leading) {
                        if needsScroll {
                            HStack(spacing: gap) {
                                Text(text)
                                    .font(font)
                                    .foregroundColor(color)
                                    .lineLimit(1)
                                    .fixedSize(horizontal: true, vertical: false)
                                
                                Text(text)
                                    .font(font)
                                    .foregroundColor(color)
                                    .lineLimit(1)
                                    .fixedSize(horizontal: true, vertical: false)
                            }
                            .offset(x: offset)
                            .frame(width: availableWidth, alignment: .leading)
                            .clipped()
                            .mask(
                                HStack(spacing: 0) {
                                    LinearGradient(
                                        colors: [offset < -2 ? Color.clear : Color.black, Color.black],
                                        startPoint: .leading,
                                        endPoint: .trailing
                                    )
                                    .frame(width: 8)
                                    
                                    Rectangle().fill(Color.black)
                                    
                                    LinearGradient(
                                        colors: [Color.black, Color.clear],
                                        startPoint: .leading,
                                        endPoint: .trailing
                                    )
                                    .frame(width: 12)
                                }
                            )
                        } else {
                            Text(text)
                                .font(font)
                                .foregroundColor(color)
                                .lineLimit(1)
                                .frame(maxWidth: .infinity, alignment: .leading)
                        }
                    }
                    .onAppear {
                        containerWidth = availableWidth
                    }
                    .onChange(of: availableWidth) {
                        containerWidth = availableWidth
                    }
                }
            )
            .background(
                Text(text.isEmpty ? " " : text)
                    .font(font)
                    .lineLimit(1)
                    .fixedSize(horizontal: true, vertical: false)
                    .background(
                        GeometryReader { textGeo in
                            Color.clear.preference(
                                key: ScrollingTextSizeKey.self,
                                value: textGeo.size
                            )
                        }
                    )
                    .hidden()
            )
            .onPreferenceChange(ScrollingTextSizeKey.self) { size in
                textWidth = size.width
                textHeight = size.height
            }
            .task(id: "\(text)|\(Int(containerWidth))|\(Int(textWidth))") {
                var resetTx = Transaction()
                resetTx.disablesAnimations = true
                withTransaction(resetTx) {
                    offset = 0
                }
                
                guard containerWidth > 0, (textWidth - containerWidth) > 1.0 else { return }
                
                let totalDistance = textWidth + gap
                let duration = totalDistance / speed
                
                while !Task.isCancelled {
                    try? await Task.sleep(nanoseconds: UInt64(pauseDelay * 1_000_000_000))
                    if Task.isCancelled { break }
                    
                    withAnimation(.linear(duration: duration)) {
                        offset = -totalDistance
                    }
                    
                    try? await Task.sleep(nanoseconds: UInt64(duration * 1_000_000_000))
                    if Task.isCancelled { break }
                    
                    var loopTx = Transaction()
                    loopTx.disablesAnimations = true
                    withTransaction(loopTx) {
                        offset = 0
                    }
                }
            }
    }
}

private struct ScrollingTextSizeKey: PreferenceKey {
    static var defaultValue: CGSize = .zero
    static func reduce(value: inout CGSize, nextValue: () -> CGSize) {
        let next = nextValue()
        value = CGSize(
            width: max(value.width, next.width),
            height: max(value.height, next.height)
        )
    }
}

#endif
