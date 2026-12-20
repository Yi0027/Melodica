// Views,IOSTagEditorSheet.swift
// Touch-friendly audio metadata and cover art tag editor sheet for iOS with format/resize controls and per-field revert.

#if os(iOS)
import SwiftUI
import PhotosUI
import UniformTypeIdentifiers
import CryptoKit

/// Allows editing ID3/Vorbis/MP4 metadata tags and embedded cover artwork for a track on iOS.
struct IOSTagEditorSheet: View {
    let track: Track
    @ObservedObject var libraryVM: LibraryViewModel
    @ObservedObject var playerVM: PlayerViewModel
    var isEmbeddedInNavigationStack: Bool = false
    var onSaved: ((Track) -> Void)? = nil
    @Environment(\.dismiss) private var dismiss

    @State private var originalTags: TrackTags? = nil
    @State private var originalCoverImage: UIImage? = nil

    @State private var title: String = ""
    @State private var artist: String = ""
    @State private var album: String = ""
    @State private var albumArtist: String = ""
    @State private var year: String = ""
    @State private var genre: String = ""
    @State private var trackNumber: String = ""
    @State private var isLoading: Bool = true
    @State private var isSaving: Bool = false
    @State private var errorMessage: String? = nil
    @State private var showErrorAlert: Bool = false

    @State private var showPhotosPicker: Bool = false
    @State private var selectedPhotoItem: PhotosPickerItem? = nil
    @State private var showFilePicker: Bool = false
    @State private var newSelectedImage: UIImage? = nil
    @State private var newImageData: Data? = nil
    @State private var isCoverDeleted: Bool = false
    @State private var coverFormat: CoverFormat = .jpeg
    @State private var maxDimensionText: String = ""
    @State private var id3Version: ID3TargetVersion = .v2_3
    @State private var showID3Tooltip: Bool = false

    @ObservedObject private var theme = IOSThemeManager.shared

    private var isMP3: Bool {
        originalTags?.isMP3 ?? (MediaFormatDetector.detectContainer(for: track.url) == .mp3)
    }

    private var isYearWarningVisible: Bool {
        !year.isEmpty && (year.count != 4 || Int(year) == nil)
    }

    private var canRemoveCover: Bool {
        newSelectedImage != nil || (!isCoverDeleted && (originalCoverImage != nil || track.albumArtURL != nil))
    }

    private var isCoverModified: Bool {
        newSelectedImage != nil || isCoverDeleted
    }

    var body: some View {
        Group {
            if isEmbeddedInNavigationStack {
                formContent
            } else {
                NavigationStack {
                    formContent
                }
            }
        }
    }

    private var formContent: some View {
        Form {
            if isLoading {
                HStack {
                    Spacer()
                    ProgressView()
                        .padding()
                    Spacer()
                }
            } else {
                Section {
                    HStack(spacing: 14) {
                        ZStack(alignment: .bottomTrailing) {
                            if let newImg = newSelectedImage {
                                Image(uiImage: newImg)
                                    .resizable()
                                    .scaledToFill()
                                    .frame(width: 72, height: 72)
                                    .clipShape(RoundedRectangle(cornerRadius: 10, style: .continuous))
                            } else if isCoverDeleted {
                                coverPlaceholder
                            } else if let origImg = originalCoverImage {
                                Image(uiImage: origImg)
                                    .resizable()
                                    .scaledToFill()
                                    .frame(width: 72, height: 72)
                                    .clipShape(RoundedRectangle(cornerRadius: 10, style: .continuous))
                            } else if track.albumArtURL != nil {
                                IOSArtworkView(artURL: track.albumArtURL, trackURL: track.url, size: 72, cornerRadius: 10)
                            } else {
                                coverPlaceholder
                            }

                            Menu {
                                Button {
                                    showPhotosPicker = true
                                } label: {
                                    Label(NSLocalizedString("choose_from_photos", comment: "Choose from Photos"), systemImage: "photo.on.rectangle")
                                }

                                Button {
                                    showFilePicker = true
                                } label: {
                                    Label(NSLocalizedString("choose_from_files", comment: "Choose from Files"), systemImage: "folder")
                                }

                                if isCoverModified {
                                    Button {
                                        revertCover()
                                    } label: {
                                        Label(NSLocalizedString("revert", comment: "Revert"), systemImage: "arrow.uturn.backward")
                                    }
                                }

                                if canRemoveCover {
                                    Divider()
                                    Button(role: .destructive) {
                                        newSelectedImage = nil
                                        newImageData = nil
                                        isCoverDeleted = true
                                    } label: {
                                        Label(NSLocalizedString("delete_cover", comment: "Remove"), systemImage: "trash")
                                    }
                                }
                            } label: {
                                Image(systemName: "ellipsis")
                                    .font(.system(size: 11, weight: .bold))
                                    .foregroundColor(.white)
                                    .frame(width: 24, height: 24)
                                    .background(Color.black.opacity(0.75))
                                    .clipShape(Circle())
                            }
                            .offset(x: 4, y: 4)
                        }

                        VStack(alignment: .leading, spacing: 4) {
                            Text(track.fileName)
                                .font(.system(size: 15, weight: .semibold))
                                .lineLimit(2)
                            Text(track.url.pathExtension.uppercased())
                                .font(.caption)
                                .foregroundColor(.secondary)

                            if newSelectedImage != nil {
                                Text(NSLocalizedString("cover_changed", comment: "New cover selected"))
                                    .font(.caption2)
                                    .foregroundColor(theme.accentColor)
                            } else if isCoverDeleted {
                                Text(LocalizedStringKey("no_cover"))
                                    .font(.caption2)
                                    .foregroundColor(.red)
                            }

                            HStack(spacing: 10) {
                                Menu {
                                    Button {
                                        showPhotosPicker = true
                                    } label: {
                                        Label(NSLocalizedString("choose_from_photos", comment: "Choose from Photos"), systemImage: "photo.on.rectangle")
                                    }

                                    Button {
                                        showFilePicker = true
                                    } label: {
                                        Label(NSLocalizedString("choose_from_files", comment: "Choose from Files"), systemImage: "folder")
                                    }
                                } label: {
                                    Text(LocalizedStringKey("change_cover"))
                                        .font(.system(size: 12, weight: .semibold))
                                        .foregroundColor(theme.accentColor)
                                }

                                if isCoverModified {
                                    Button {
                                        revertCover()
                                    } label: {
                                        Image(systemName: "arrow.uturn.backward")
                                            .font(.system(size: 12, weight: .semibold))
                                            .foregroundColor(theme.accentColor)
                                    }
                                    .buttonStyle(.plain)
                                    .accessibilityLabel(Text(LocalizedStringKey("revert")))
                                }
                            }
                            .padding(.top, 2)
                        }
                    }
                    .padding(.vertical, 4)

                    if newImageData != nil {
                        HStack {
                            Text(LocalizedStringKey("format"))
                                .font(.system(size: 14))
                            Spacer()
                            Picker(LocalizedStringKey("format"), selection: $coverFormat) {
                                ForEach(CoverFormat.allCases) { fmt in
                                    Text(fmt.rawValue).tag(fmt)
                                }
                            }
                            .pickerStyle(.segmented)
                            .frame(width: 150)
                        }

                        HStack {
                            Text(LocalizedStringKey("max_px"))
                                .font(.system(size: 14))
                            Spacer()
                            TextField(LocalizedStringKey("cover_original_placeholder"), text: $maxDimensionText)
                                .keyboardType(.numberPad)
                                .multilineTextAlignment(.trailing)
                                .frame(width: 120)
                                .onChange(of: maxDimensionText) { _, newValue in
                                    let filtered = newValue.filter(\.isNumber)
                                    if filtered != newValue {
                                        maxDimensionText = filtered
                                    }
                                }
                        }
                    }
                }

                Section(header: Text(LocalizedStringKey("tag_basic_info"))) {
                    editableFieldRow(
                        labelKey: "tag_title",
                        text: $title,
                        originalValue: originalTags?.title ?? ""
                    )
                    editableFieldRow(
                        labelKey: "tag_artist",
                        text: $artist,
                        originalValue: originalTags?.artist ?? ""
                    )
                    editableFieldRow(
                        labelKey: "tag_album",
                        text: $album,
                        originalValue: originalTags?.album ?? ""
                    )
                    editableFieldRow(
                        labelKey: "tag_album_artist",
                        text: $albumArtist,
                        originalValue: originalTags?.albumArtist ?? ""
                    )
                }

                Section(header: Text(LocalizedStringKey("tag_details"))) {
                    editableFieldRow(
                        labelKey: "tag_track_number",
                        text: $trackNumber,
                        originalValue: originalTags?.trackNumber ?? "",
                        keyboardType: .numberPad,
                        isTrackNumber: true
                    )

                    VStack(alignment: .leading, spacing: 4) {
                        editableFieldRow(
                            labelKey: "tag_year",
                            text: $year,
                            originalValue: originalTags?.year ?? "",
                            keyboardType: .numberPad
                        )
                        if isYearWarningVisible {
                            HStack(spacing: 6) {
                                Image(systemName: "exclamationmark.triangle.fill")
                                    .font(.system(size: 11))
                                    .foregroundColor(.orange)
                                Text(LocalizedStringKey("tag_year_warning"))
                                    .font(.system(size: 12))
                                    .foregroundColor(.orange)
                            }
                            .padding(.top, 2)
                        }
                    }

                    editableFieldRow(
                        labelKey: "tag_genre",
                        text: $genre,
                        originalValue: originalTags?.genre ?? ""
                    )
                }

                if isMP3 {
                    Section(
                        header: HStack(spacing: 6) {
                            Text(LocalizedStringKey("id3_version"))
                            Button {
                                showID3Tooltip.toggle()
                            } label: {
                                Image(systemName: "questionmark.circle")
                                    .font(.system(size: 13))
                                    .foregroundColor(theme.accentColor)
                            }
                            .buttonStyle(.plain)
                            .popover(isPresented: $showID3Tooltip) {
                                Text(LocalizedStringKey("id3_version_tooltip"))
                                    .font(.system(size: 13))
                                    .padding(14)
                                    .frame(maxWidth: 280)
                                    .presentationCompactAdaptation(.popover)
                            }
                        }
                    ) {
                        Picker(LocalizedStringKey("id3_version"), selection: $id3Version) {
                            Text(LocalizedStringKey("id3_v23_recommended")).tag(ID3TargetVersion.v2_3)
                            Text("v2.4 (UTF-8)").tag(ID3TargetVersion.v2_4)
                        }
                        .pickerStyle(.segmented)
                    }
                }

                if let errorMessage {
                    Section {
                        Text(errorMessage)
                            .font(.footnote)
                            .foregroundColor(.red)
                    }
                }
            }
        }
        .navigationTitle(LocalizedStringKey("edit_tags"))
        .navigationBarTitleDisplayMode(.inline)
        .toolbar {
            if !isEmbeddedInNavigationStack {
                ToolbarItem(placement: .cancellationAction) {
                    Button(LocalizedStringKey("cancel")) {
                        dismiss()
                    }
                    .disabled(isSaving)
                }
            }
            ToolbarItem(placement: .confirmationAction) {
                Button {
                    saveTags()
                } label: {
                    if isSaving {
                        ProgressView()
                    } else {
                        Text(LocalizedStringKey("save"))
                            .bold()
                            .foregroundColor(theme.accentColor)
                    }
                }
                .disabled(isLoading || isSaving)
            }
        }
        .task {
            await loadTags()
        }
        .photosPicker(isPresented: $showPhotosPicker, selection: $selectedPhotoItem, matching: .images)
        .onChange(of: selectedPhotoItem) { _, item in
            Task {
                if let item = item,
                   let data = try? await item.loadTransferable(type: Data.self),
                   let img = UIImage(data: data) {
                    await MainActor.run {
                        newSelectedImage = img
                        newImageData = data
                        isCoverDeleted = false
                        selectedPhotoItem = nil
                    }
                }
            }
        }
        .fileImporter(isPresented: $showFilePicker, allowedContentTypes: [.image]) { result in
            switch result {
            case .success(let url):
                let didAccess = SecurityScopeManager.shared.startAccessing(url)
                defer {
                    if didAccess {
                        SecurityScopeManager.shared.stopAccessing(url)
                    }
                }
                if let data = try? Data(contentsOf: url), let img = UIImage(data: data) {
                    newSelectedImage = img
                    newImageData = data
                    isCoverDeleted = false
                }
            case .failure:
                break
            }
        }
        .alert(LocalizedStringKey("writing_failed_title"), isPresented: $showErrorAlert) {
            Button(LocalizedStringKey("ok"), role: .cancel) {}
        } message: {
            Text(errorMessage ?? "")
        }
    }

    private var coverPlaceholder: some View {
        RoundedRectangle(cornerRadius: 10, style: .continuous)
            .fill(Color(uiColor: .secondarySystemFill))
            .frame(width: 72, height: 72)
            .overlay(
                VStack(spacing: 4) {
                    Image(systemName: "photo")
                        .font(.system(size: 20))
                        .foregroundColor(Color(uiColor: .tertiaryLabel))
                    Text(LocalizedStringKey("no_cover"))
                        .font(.system(size: 9))
                        .foregroundColor(Color(uiColor: .secondaryLabel))
                        .lineLimit(1)
                }
                .padding(4)
            )
    }

    private func editableFieldRow(
        labelKey: String,
        text: Binding<String>,
        originalValue: String,
        keyboardType: UIKeyboardType = .default,
        isTrackNumber: Bool = false
    ) -> some View {
        HStack(spacing: 8) {
            Text(LocalizedStringKey(labelKey))
                .foregroundColor(.secondary)
                .frame(minWidth: 96, alignment: .leading)

            TextField("", text: text)
                .keyboardType(keyboardType)
                .multilineTextAlignment(.trailing)
                .onChange(of: text.wrappedValue) { _, newValue in
                    if isTrackNumber {
                        let filtered = newValue.filter(\.isNumber)
                        if let num = Int(filtered) {
                            let capped = String(min(num, 65535))
                            if text.wrappedValue != capped {
                                text.wrappedValue = capped
                            }
                        } else if text.wrappedValue != filtered {
                            text.wrappedValue = filtered
                        }
                    }
                }

            if text.wrappedValue != originalValue {
                Button {
                    withAnimation(.easeInOut(duration: 0.15)) {
                        text.wrappedValue = originalValue
                    }
                    HapticFeedbackService.shared.selection()
                } label: {
                    Image(systemName: "arrow.uturn.backward")
                        .font(.system(size: 13, weight: .semibold))
                        .foregroundColor(theme.accentColor)
                        .padding(4)
                }
                .buttonStyle(.plain)
                .accessibilityLabel(Text(LocalizedStringKey("revert")))
            }
        }
    }

    private func revertCover() {
        withAnimation(.easeInOut(duration: 0.15)) {
            newSelectedImage = nil
            newImageData = nil
            isCoverDeleted = false
        }
        HapticFeedbackService.shared.selection()
    }

    /// Reads current metadata tags directly from the audio file.
    private func loadTags() async {
        do {
            let tags = try await MetadataWriter.readTags(from: track.url)
            originalTags = tags
            title = tags.title
            artist = tags.artist
            album = tags.album
            albumArtist = tags.albumArtist
            year = tags.year
            genre = tags.genre
            trackNumber = tags.trackNumber
            if let coverData = tags.coverData, let origImg = UIImage(data: coverData) {
                originalCoverImage = origImg
            } else {
                originalCoverImage = nil
            }
            if let ver = tags.id3Version {
                id3Version = ver
            }
            isLoading = false
        } catch {
            let detectedIsMP3 = MediaFormatDetector.detectContainer(for: track.url) == .mp3
            let fallback = TrackTags(
                title: track.title,
                artist: track.artist,
                album: track.album,
                albumArtist: track.albumArtist ?? "",
                year: track.year.map { "\($0)" } ?? "",
                genre: track.genre ?? "",
                trackNumber: track.trackNumber.map { "\($0)" } ?? "",
                coverData: nil,
                coverMimeType: nil,
                id3Version: .v2_3,
                isMP3: detectedIsMP3
            )
            originalTags = fallback
            title = fallback.title
            artist = fallback.artist
            album = fallback.album
            albumArtist = fallback.albumArtist
            year = fallback.year
            genre = fallback.genre
            trackNumber = fallback.trackNumber
            originalCoverImage = nil
            isLoading = false
        }
    }

    /// Writes updated metadata tags to disk and synchronizes library, player, and metadata caches.
    private func saveTags() {
        isSaving = true
        errorMessage = nil

        let parsedMaxDim = Int(maxDimensionText.trimmingCharacters(in: .whitespacesAndNewlines))
        let effectiveMaxDim = (parsedMaxDim ?? 0) > 0 ? parsedMaxDim : nil

        let coverMod: CoverModification
        if isCoverDeleted {
            coverMod = .remove
        } else if let raw = newImageData {
            coverMod = .replace(data: raw, format: coverFormat, maxDimension: effectiveMaxDim)
        } else {
            coverMod = .keep
        }

        let payload = TagEditPayload(
            title: title.trimmingCharacters(in: .whitespacesAndNewlines),
            artist: artist.trimmingCharacters(in: .whitespacesAndNewlines),
            album: album.trimmingCharacters(in: .whitespacesAndNewlines),
            albumArtist: albumArtist.trimmingCharacters(in: .whitespacesAndNewlines),
            year: year.trimmingCharacters(in: .whitespacesAndNewlines),
            genre: genre.trimmingCharacters(in: .whitespacesAndNewlines),
            trackNumber: trackNumber.trimmingCharacters(in: .whitespacesAndNewlines),
            coverChange: coverMod,
            targetID3Version: isMP3 ? id3Version : nil
        )

        Task {
            let result = await MetadataWriter.writeTagsAsync(payload, to: track.url)
            await MainActor.run {
                isSaving = false
                switch result {
                case .success:
                    HapticFeedbackService.shared.notification(.success)
                    let updated = updateUIAndCacheAfterWrite(
                        payload: payload,
                        coverFormat: coverFormat,
                        maxDimension: effectiveMaxDim
                    )
                    onSaved?(updated)
                    dismiss()
                case .failure(let err):
                    HapticFeedbackService.shared.notification(.error)
                    errorMessage = err.localizedDescription
                    showErrorAlert = true
                }
            }
        }
    }

    /// Updates cached artwork thumbnails, library state, player queues, and `TrackMetadataCacheService` preserving track UUID.
    @discardableResult
    private func updateUIAndCacheAfterWrite(
        payload: TagEditPayload,
        coverFormat: CoverFormat,
        maxDimension: Int?
    ) -> Track {
        let cacheDir = ImageCache.cacheDirectory()
        let pathHash = SHA256.hash(data: track.url.path.data(using: .utf8) ?? Data())
            .compactMap { String(format: "%02x", $0) }
            .joined()
        let hashPrefix = String(pathHash.prefix(16))
        let fullDir = cacheDir.appendingPathComponent("full")

        var newArtURL: URL? = track.albumArtURL

        if isCoverDeleted {
            if let contents = try? FileManager.default.contentsOfDirectory(at: fullDir, includingPropertiesForKeys: nil) {
                for file in contents where file.lastPathComponent.hasPrefix("melodica_art_\(hashPrefix)") {
                    try? FileManager.default.removeItem(at: file)
                }
            }
            for folder in ["thumb_64", "thumb_84", "thumb_200", "thumb_400"] {
                let dir = cacheDir.appendingPathComponent(folder)
                if let contents = try? FileManager.default.contentsOfDirectory(at: dir, includingPropertiesForKeys: nil) {
                    for file in contents where file.lastPathComponent.hasPrefix("melodica_thumb_\(hashPrefix)") {
                        try? FileManager.default.removeItem(at: file)
                    }
                }
            }
            ImageCache.shared.clearMemory()
            newArtURL = nil
        } else if let raw = newImageData {
            if let contents = try? FileManager.default.contentsOfDirectory(at: fullDir, includingPropertiesForKeys: nil) {
                for file in contents where file.lastPathComponent.hasPrefix("melodica_art_\(hashPrefix)") {
                    try? FileManager.default.removeItem(at: file)
                }
            }
            for folder in ["thumb_64", "thumb_84", "thumb_200", "thumb_400"] {
                let dir = cacheDir.appendingPathComponent(folder)
                if let contents = try? FileManager.default.contentsOfDirectory(at: dir, includingPropertiesForKeys: nil) {
                    for file in contents where file.lastPathComponent.hasPrefix("melodica_thumb_\(hashPrefix)") {
                        try? FileManager.default.removeItem(at: file)
                    }
                }
            }

            let token = "\(Int(Date().timeIntervalSince1970))_\(UUID().uuidString.prefix(6))"
            let ext = coverFormat == .png ? "png" : "jpg"
            let artFile = fullDir.appendingPathComponent("melodica_art_\(hashPrefix)_\(token).\(ext)")

            if let processed = MetadataWriter.processCoverImage(data: raw, format: coverFormat, maxDimension: maxDimension) {
                try? FileManager.default.createDirectory(at: fullDir, withIntermediateDirectories: true)
                try? processed.write(to: artFile)

                if let img = UIImage(data: processed) {
                    for (folder, size) in [("thumb_64", CGFloat(64)), ("thumb_84", CGFloat(84)), ("thumb_200", CGFloat(200)), ("thumb_400", CGFloat(400))] {
                        let dir = cacheDir.appendingPathComponent(folder)
                        try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
                        let tf = dir.appendingPathComponent("melodica_thumb_\(hashPrefix)_\(token).jpg")
                        let thumbSize = CGSize(width: size, height: size)
                        let renderer = UIGraphicsImageRenderer(size: thumbSize)
                        let thumbImg = renderer.image { _ in
                            img.draw(in: CGRect(origin: .zero, size: thumbSize))
                        }
                        if let jThumb = thumbImg.jpegData(compressionQuality: 0.65) {
                            try? jThumb.write(to: tf)
                        }
                    }
                }
                newArtURL = artFile
            }
            ImageCache.shared.clearMemory()
        }

        let newSmartHash = SmartTrackIDService.makeHash(for: track.url)
        let effectiveNewHash = newSmartHash ?? track.smartHash ?? ""

        let finalTitle = payload.title.isEmpty ? track.fileName : payload.title
        let finalArtist = payload.artist.isEmpty ? NSLocalizedString("unknown_artist", comment: "Unknown Artist") : payload.artist
        let finalAlbum = payload.album.isEmpty ? NSLocalizedString("unknown_album", comment: "Unknown Album") : payload.album

        func applyChanges(to t: inout Track) {
            t.title = finalTitle
            t.artist = finalArtist
            t.album = finalAlbum
            t.albumArtist = payload.albumArtist.isEmpty ? nil : payload.albumArtist
            t.year = Int(payload.year)
            t.genre = payload.genre.isEmpty ? nil : payload.genre
            t.trackNumber = Int(payload.trackNumber)
            t.albumArtURL = newArtURL
            if let newSmartHash {
                t.smartHash = newSmartHash
            }
        }

        var updatedTrack = track
        applyChanges(to: &updatedTrack)

        for idx in libraryVM.tracks.indices {
            if libraryVM.tracks[idx].id == track.id || (libraryVM.tracks[idx].url == track.url && track.cueStartTime == nil) {
                applyChanges(to: &libraryVM.tracks[idx])
                if libraryVM.tracks[idx].id == track.id {
                    updatedTrack = libraryVM.tracks[idx]
                }
            }
        }

        for pIdx in libraryVM.playlists.indices {
            var didModifyPlaylist = false
            for tIdx in libraryVM.playlists[pIdx].tracks.indices {
                if libraryVM.playlists[pIdx].tracks[tIdx].id == track.id || (libraryVM.playlists[pIdx].tracks[tIdx].url == track.url && track.cueStartTime == nil) {
                    applyChanges(to: &libraryVM.playlists[pIdx].tracks[tIdx])
                    didModifyPlaylist = true
                }
            }
            if didModifyPlaylist {
                libraryVM.savePlaylistsToCache()
            }
        }

        libraryVM.updateFilteredTracks()
        libraryVM.saveTracksToCache()

        if var current = playerVM.currentTrack, current.id == track.id || (current.url == track.url && track.cueStartTime == nil) {
            applyChanges(to: &current)
            playerVM.currentTrack = current
            MediaKeysHandler.shared.updateTrackInfo(track: current, isPlaying: playerVM.isPlaying, currentTime: playerVM.currentTime)
            LiveActivityManager.shared.updateNowPlaying()
        }

        var favoritesChanged = false
        for i in playerVM.favorites.indices {
            if playerVM.favorites[i].id == track.id || (playerVM.favorites[i].url == track.url && track.cueStartTime == nil) {
                applyChanges(to: &playerVM.favorites[i])
                favoritesChanged = true
            }
        }
        if favoritesChanged {
            playerVM.saveState()
        }

        for i in playerVM.queue.indices {
            if playerVM.queue[i].track.id == track.id || (playerVM.queue[i].track.url == track.url && track.cueStartTime == nil) {
                var qTrack = playerVM.queue[i].track
                applyChanges(to: &qTrack)
                playerVM.queue[i] = QueueItem(id: playerVM.queue[i].id, track: qTrack)
            }
        }

        for i in playerVM.playerTracks.indices {
            if playerVM.playerTracks[i].id == track.id || (playerVM.playerTracks[i].url == track.url && track.cueStartTime == nil) {
                applyChanges(to: &playerVM.playerTracks[i])
            }
        }

        let oldHash = track.smartHash
        Task {
            await TrackMetadataCacheService.shared.updateTags(
                oldHash: oldHash,
                newHash: effectiveNewHash,
                title: finalTitle,
                artist: finalArtist,
                albumArtist: payload.albumArtist.isEmpty ? nil : payload.albumArtist,
                album: finalAlbum,
                year: Int(payload.year),
                trackNumber: Int(payload.trackNumber),
                genre: payload.genre.isEmpty ? nil : payload.genre,
                fallbackTrack: updatedTrack
            )
            await TrackMetadataCacheService.shared.flush()
        }
        return updatedTrack
    }
}

/// Multi-track wrapper sheet presenting either single-track `IOSTagEditorSheet` or a navigable list of selected tracks.
struct IOSTagEditorContainerSheet: View {
    @State private var tracks: [Track]
    @ObservedObject var libraryVM: LibraryViewModel
    @ObservedObject var playerVM: PlayerViewModel
    @Environment(\.dismiss) private var dismiss
    @ObservedObject private var theme = IOSThemeManager.shared

    init(tracks: [Track], libraryVM: LibraryViewModel, playerVM: PlayerViewModel) {
        self._tracks = State(initialValue: tracks.filter { $0.cueStartTime == nil })
        self.libraryVM = libraryVM
        self.playerVM = playerVM
    }

    var body: some View {
        if tracks.count == 1, let single = tracks.first {
            IOSTagEditorSheet(track: single, libraryVM: libraryVM, playerVM: playerVM)
        } else {
            NavigationStack {
                List {
                    ForEach(tracks) { track in
                        NavigationLink {
                            IOSTagEditorSheet(
                                track: track,
                                libraryVM: libraryVM,
                                playerVM: playerVM,
                                isEmbeddedInNavigationStack: true
                            ) { updated in
                                if let idx = tracks.firstIndex(where: { $0.id == updated.id }) {
                                    tracks[idx] = updated
                                }
                            }
                        } label: {
                            HStack(spacing: 12) {
                                IOSArtworkView(
                                    artURL: track.thumbURL(size: "84") ?? track.albumArtURL,
                                    trackURL: track.url,
                                    size: 44,
                                    cornerRadius: 6
                                )
                                VStack(alignment: .leading, spacing: 2) {
                                    Text(track.title.isEmpty ? track.fileName : track.title)
                                        .font(.system(size: 15, weight: .semibold))
                                        .lineLimit(1)
                                    Text(track.artist)
                                        .font(.system(size: 13))
                                        .foregroundColor(.secondary)
                                        .lineLimit(1)
                                }
                                Spacer()
                                Text(track.url.pathExtension.uppercased())
                                    .font(.system(size: 10, weight: .bold))
                                    .foregroundColor(.secondary)
                                    .padding(.horizontal, 6)
                                    .padding(.vertical, 2)
                                    .background(Color(uiColor: .tertiarySystemFill))
                                    .cornerRadius(4)
                            }
                            .padding(.vertical, 2)
                        }
                    }
                }
                .navigationTitle(String(format: NSLocalizedString("selected_count_format", comment: "Selected: %d"), tracks.count))
                .navigationBarTitleDisplayMode(.inline)
                .toolbar {
                    ToolbarItem(placement: .confirmationAction) {
                        Button(NSLocalizedString("done", comment: "Done")) {
                            dismiss()
                        }
                        .foregroundColor(theme.accentColor)
                    }
                }
            }
        }
    }
}
#endif
