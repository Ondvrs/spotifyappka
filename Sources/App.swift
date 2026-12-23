import SwiftUI

private enum LibraryEntry: Identifiable {
    case playlist(Playlist)
    case album(AlbumInfo)

    var id: String {
        switch self {
        case .playlist(let p): return "pl-\(p.identifier)"
        case .album(let a): return "al-\(a.identifier)"
        }
    }

    var title: String {
        switch self {
        case .playlist(let p): return p.name
        case .album(let a): return a.name
        }
    }

    var subtitle: String {
        switch self {
        case .playlist: return "Playlist"
        case .album(let a): return a.artistSummary.isEmpty ? "Album" : a.artistSummary
        }
    }

    var contextURI: String {
        switch self {
        case .playlist(let p): return p.uri
        case .album(let a): return a.uri
        }
    }

    var coverURL: URL? {
        switch self {
        case .playlist(let p): return p.coverURL
        case .album(let a): return a.coverURL
        }
    }

    var searchableText: String {
        "\(title) \(subtitle)".lowercased()
    }
}

private enum ActiveScreen {
    case player
    case menu
    case detail(LibraryEntry)
}

private enum SonyPalette {
    static let bgBlack = Color(red: 0.03, green: 0.04, blue: 0.06)
    static let panelFill = Color(red: 0.07, green: 0.11, blue: 0.17)
    static let panelStroke = Color(red: 0.25, green: 0.58, blue: 0.92).opacity(0.36)
    static let accentCyan = Color(red: 0.24, green: 0.70, blue: 1.0)
    static let accentGlow = Color(red: 0.12, green: 0.44, blue: 0.82)
}

@main
struct CruisifyApp: App {
    @StateObject private var spotify = Spotify()

    var body: some Scene {
        WindowGroup {
            RootView()
                .environmentObject(spotify)
                .preferredColorScheme(.dark)
        }
    }
}

private struct RootView: View {
    @EnvironmentObject private var spotify: Spotify

    var body: some View {
        Group {
            if spotify.loggedIn {
                MainShellView()
            } else {
                LoginView()
            }
        }
        .background(SonyPalette.bgBlack.ignoresSafeArea())
    }
}

private struct LoginView: View {
    @EnvironmentObject private var spotify: Spotify
    @State private var clientID = ""

    var body: some View {
        VStack(spacing: 20) {
            RoundedRectangle(cornerRadius: 28, style: .continuous)
                .fill(SonyPalette.panelFill)
                .frame(width: 84, height: 84)
                .overlay {
                    RoundedRectangle(cornerRadius: 28, style: .continuous)
                        .stroke(SonyPalette.panelStroke, lineWidth: 1.2)
                }
                .overlay {
                    Image(systemName: "car.fill")
                        .font(.system(size: 34, weight: .semibold))
                        .foregroundStyle(SonyPalette.accentCyan)
                }

            Text("CRUISIFY")
                .font(.system(size: 26, weight: .bold).monospaced())
                .foregroundStyle(.white)

            TextField("Spotify Client ID", text: $clientID)
                .textInputAutocapitalization(.never)
                .autocorrectionDisabled()
                .padding(.horizontal, 16)
                .padding(.vertical, 14)
                .foregroundStyle(.white)
                .background(
                    RoundedRectangle(cornerRadius: 16, style: .continuous)
                        .fill(SonyPalette.panelFill)
                        .overlay(
                            RoundedRectangle(cornerRadius: 16, style: .continuous)
                                .stroke(SonyPalette.panelStroke, lineWidth: 1)
                        )
                )
                .frame(maxWidth: 400)

            Button {
                spotify.login(clientID: clientID)
            } label: {
                Text("Přihlásit přes Spotify")
                    .font(.headline.weight(.bold))
                    .foregroundStyle(SonyPalette.bgBlack)
                    .padding(.horizontal, 26)
                    .padding(.vertical, 13)
                    .background(
                        RoundedRectangle(cornerRadius: 16, style: .continuous)
                            .fill(SonyPalette.accentCyan)
                    )
            }
            .buttonStyle(.plain)

            if !spotify.message.isEmpty {
                Text(spotify.message)
                    .font(.footnote.monospaced())
                    .foregroundStyle(.white.opacity(0.75))
                    .multilineTextAlignment(.center)
                    .padding(.horizontal)
            }
        }
        .padding(20)
    }
}

private struct SonyBackdropView: View {
    let coverURL: URL?

    var body: some View {
        ZStack {
            SonyPalette.bgBlack

            if let coverURL {
                AsyncImage(url: coverURL) { phase in
                    if case .success(let image) = phase {
                        image
                            .resizable()
                            .scaledToFill()
                            .frame(maxWidth: .infinity, maxHeight: .infinity)
                            .scaleEffect(1.3)
                            .blur(radius: 65)
                            .opacity(0.24)
                    }
                }
                .id(coverURL)
            }

            RadialGradient(
                colors: [
                    SonyPalette.accentGlow.opacity(0.28),
                    Color.clear
                ],
                center: .topLeading,
                startRadius: 15,
                endRadius: 480
            )

            LinearGradient(
                colors: [
                    SonyPalette.bgBlack.opacity(0.45),
                    SonyPalette.bgBlack.opacity(0.88)
                ],
                startPoint: .top,
                endPoint: .bottom
            )
        }
        .ignoresSafeArea()
        .allowsHitTesting(false)
    }
}

private struct MainShellView: View {
    @EnvironmentObject private var spotify: Spotify
    @State private var screen: ActiveScreen = .player
    @State private var isLoadingInitial = true
    @State private var displayProgressMs: Double = 0
    @State private var lastSyncDate: Date = .now

    var body: some View {
        ZStack {
            SonyBackdropView(coverURL: spotify.playback?.item?.album?.images?.first?.url)

            Group {
                switch screen {
                case .player:
                    PlayerHomeView(
                        isLoading: isLoadingInitial,
                        progressMs: currentInterpolatedProgressMs(),
                        onOpenMenu: { screen = .menu }
                    )
                case .menu:
                    CombinedLibraryMenuView(
                        onBack: { screen = .player },
                        onSelectEntry: { entry in screen = .detail(entry) }
                    )
                case .detail(let entry):
                    EntryDetailView(
                        entry: entry,
                        onBack: { screen = .menu }
                    )
                }
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
            .safeAreaPadding(.top, 8)
            .safeAreaPadding(.bottom, 8)
        }
        .task {
            isLoadingInitial = true
            await spotify.refresh()
            syncProgressFromPlayback()
            await spotify.loadLibrary()
            isLoadingInitial = false
        }
        .onChange(of: spotify.playback?.progress_ms) { _, _ in
            syncProgressFromPlayback()
        }
        .onChange(of: spotify.playback?.is_playing) { _, _ in
            syncProgressFromPlayback()
        }
        .onChange(of: spotify.playback?.item?.name) { _, _ in
            syncProgressFromPlayback()
        }
        .task(id: spotify.playback?.is_playing == true) {
            while !Task.isCancelled {
                try? await Task.sleep(for: .milliseconds(250))
                if spotify.playback?.is_playing == true {
                    let duration = Double(spotify.playback?.item?.duration_ms ?? 0)
                    let next = currentInterpolatedProgressMs()
                    displayProgressMs = duration > 0 ? min(next, duration) : next
                    lastSyncDate = .now
                }
            }
        }
        .task {
            while !Task.isCancelled {
                try? await Task.sleep(for: .seconds(5))
                if spotify.loggedIn {
                    await spotify.refresh()
                }
            }
        }
    }

    private func syncProgressFromPlayback() {
        displayProgressMs = Double(spotify.playback?.progress_ms ?? 0)
        lastSyncDate = .now
    }

    private func currentInterpolatedProgressMs() -> Double {
        let base = displayProgressMs
        guard spotify.playback?.is_playing == true else { return base }
        let elapsedMs = Date.now.timeIntervalSince(lastSyncDate) * 1000
        let total = Double(spotify.playback?.item?.duration_ms ?? Int.max)
        return min(max(base + elapsedMs, 0), total)
    }
}

private struct TopBarView: View {
    let title: String
    let showBack: Bool
    let onBack: (() -> Void)?
    let trailingLabel: String?
    let trailingSystemImage: String?
    let onTrailing: (() -> Void)?

    var body: some View {
        HStack(spacing: 10) {
            if showBack, let onBack {
                Button(action: onBack) {
                    HStack(spacing: 6) {
                        Image(systemName: "chevron.left")
                            .font(.system(size: 15, weight: .bold))
                        Text("Zpět")
                            .font(.subheadline.weight(.semibold))
                    }
                    .foregroundStyle(.white)
                    .padding(.horizontal, 12)
                    .padding(.vertical, 8)
                    .background(
                        RoundedRectangle(cornerRadius: 12, style: .continuous)
                            .fill(SonyPalette.panelFill)
                            .overlay(
                                RoundedRectangle(cornerRadius: 12, style: .continuous)
                                    .stroke(SonyPalette.panelStroke, lineWidth: 1)
                            )
                    )
                }
                .buttonStyle(.plain)
            } else {
                Color.clear
                    .frame(width: 44, height: 36)
            }

            Spacer(minLength: 6)

            if !title.isEmpty {
                Text(title)
                    .font(.caption.weight(.bold).monospaced())
                    .foregroundStyle(SonyPalette.accentCyan)
                    .lineLimit(1)
            }

            Spacer(minLength: 6)

            if let trailingSystemImage, let onTrailing {
                Button(action: onTrailing) {
                    HStack(spacing: 6) {
                        Image(systemName: trailingSystemImage)
                            .font(.system(size: 15, weight: .bold))
                        if let trailingLabel, !trailingLabel.isEmpty {
                            Text(trailingLabel)
                                .font(.caption.weight(.bold).monospaced())
                        }
                    }
                    .foregroundStyle(SonyPalette.accentCyan)
                    .padding(.horizontal, trailingLabel == nil ? 10 : 12)
                    .frame(height: 36)
                    .background(
                        RoundedRectangle(cornerRadius: 12, style: .continuous)
                            .fill(SonyPalette.panelFill)
                            .overlay(
                                RoundedRectangle(cornerRadius: 12, style: .continuous)
                                    .stroke(SonyPalette.panelStroke, lineWidth: 1)
                            )
                    )
                }
                .buttonStyle(.plain)
            } else {
                Color.clear
                    .frame(width: 44, height: 36)
            }
        }
        .frame(height: 40)
        .padding(.bottom, 4)
        .overlay(alignment: .bottom) {
            Rectangle()
                .fill(SonyPalette.panelStroke)
                .frame(height: 1)
        }
    }
}

private struct PlayerHomeView: View {
    @EnvironmentObject private var spotify: Spotify
    let isLoading: Bool
    let progressMs: Double
    let onOpenMenu: () -> Void

    @State private var optimisticPlaying: Bool?

    private var effectivePlaying: Bool {
        optimisticPlaying ?? (spotify.playback?.is_playing == true)
    }

    private var durationMs: Double {
        Double(spotify.playback?.item?.duration_ms ?? 0)
    }

    private var progressFraction: Double {
        guard durationMs > 0 else { return 0 }
        return min(max(progressMs / durationMs, 0), 1)
    }

    var body: some View {
        VStack(spacing: 10) {
            TopBarView(
                title: "CD / BT AUDIO",
                showBack: false,
                onBack: nil,
                trailingLabel: "MENU",
                trailingSystemImage: "music.note.list",
                onTrailing: onOpenMenu
            )

            if isLoading && spotify.playback?.item == nil {
                Spacer()
                ProgressView()
                    .tint(SonyPalette.accentCyan)
                Text("Načítám přehrávání…")
                    .font(.subheadline.monospaced())
                    .foregroundStyle(.white.opacity(0.68))
                Spacer()
            } else {
                HStack(alignment: .center, spacing: 24) {
                    SquircleCoverView(
                        url: spotify.playback?.item?.album?.images?.first?.url,
                        size: 172,
                        cornerRadius: 28,
                        fallbackSymbol: "music.note"
                    )

                    VStack(alignment: .leading, spacing: 12) {
                        VStack(alignment: .leading, spacing: 4) {
                            Text(spotify.playback?.item?.name ?? "Nic nehraje")
                                .font(.system(size: 26, weight: .bold))
                                .foregroundStyle(.white)
                                .lineLimit(2)

                            Text(spotify.playback?.item?.artists?.map(\.name).joined(separator: ", ") ?? "Cruisify")
                                .font(.system(size: 16, weight: .medium))
                                .foregroundStyle(SonyPalette.accentCyan.opacity(0.92))
                                .lineLimit(1)
                        }

                        VStack(spacing: 6) {
                            GeometryReader { proxy in
                                ZStack(alignment: .leading) {
                                    Capsule()
                                        .fill(Color.white.opacity(0.20))
                                        .frame(height: 5)

                                    Capsule()
                                        .fill(SonyPalette.accentCyan)
                                        .frame(width: max(proxy.size.width * progressFraction, 0), height: 5)

                                    Circle()
                                        .fill(.white)
                                        .frame(width: 9, height: 9)
                                        .offset(x: max(min(proxy.size.width * progressFraction - 4.5, proxy.size.width - 9), 0))
                                }
                            }
                            .frame(height: 10)

                            HStack {
                                Text(formatTime(ms: Int(progressMs)))
                                Spacer()
                                Text(formatTime(ms: Int(durationMs)))
                            }
                            .font(.system(size: 13, weight: .semibold).monospacedDigit())
                            .foregroundStyle(.white.opacity(0.68))
                        }

                        HStack(spacing: 16) {
                            Button {
                                Task {
                                    await spotify.send("previous", "POST")
                                }
                            } label: {
                                Image(systemName: "backward.fill")
                                    .font(.system(size: 20, weight: .bold))
                                    .foregroundStyle(.white)
                                    .frame(width: 60, height: 56)
                                    .background(
                                        RoundedRectangle(cornerRadius: 18, style: .continuous)
                                            .fill(SonyPalette.panelFill)
                                            .overlay(
                                                RoundedRectangle(cornerRadius: 18, style: .continuous)
                                                    .stroke(SonyPalette.panelStroke, lineWidth: 1)
                                            )
                                    )
                            }
                            .buttonStyle(.plain)

                            Button {
                                let targetPlaying = !effectivePlaying
                                optimisticPlaying = targetPlaying
                                Task {
                                    await spotify.send(targetPlaying ? "play" : "pause", "PUT")
                                    optimisticPlaying = nil
                                }
                            } label: {
                                Image(systemName: effectivePlaying ? "pause.fill" : "play.fill")
                                    .font(.system(size: 24, weight: .bold))
                                    .foregroundStyle(SonyPalette.bgBlack)
                                    .frame(width: 74, height: 56)
                                    .background(
                                        RoundedRectangle(cornerRadius: 18, style: .continuous)
                                            .fill(SonyPalette.accentCyan)
                                    )
                            }
                            .buttonStyle(.plain)

                            Button {
                                Task {
                                    await spotify.send("next", "POST")
                                }
                            } label: {
                                Image(systemName: "forward.fill")
                                    .font(.system(size: 20, weight: .bold))
                                    .foregroundStyle(.white)
                                    .frame(width: 60, height: 56)
                                    .background(
                                        RoundedRectangle(cornerRadius: 18, style: .continuous)
                                            .fill(SonyPalette.panelFill)
                                            .overlay(
                                                RoundedRectangle(cornerRadius: 18, style: .continuous)
                                                    .stroke(SonyPalette.panelStroke, lineWidth: 1)
                                            )
                                    )
                            }
                            .buttonStyle(.plain)
                        }
                    }
                    .frame(maxWidth: .infinity, alignment: .leading)
                }
                .padding(14)
                .frame(maxWidth: .infinity, maxHeight: .infinity)
                .background(
                    RoundedRectangle(cornerRadius: 24, style: .continuous)
                        .fill(SonyPalette.panelFill.opacity(0.72))
                        .overlay(
                            RoundedRectangle(cornerRadius: 24, style: .continuous)
                                .stroke(SonyPalette.panelStroke, lineWidth: 1)
                        )
                )

                if !spotify.message.isEmpty {
                    Text(spotify.message)
                        .font(.caption2.monospaced())
                        .foregroundStyle(.white.opacity(0.65))
                        .lineLimit(1)
                }
            }
        }
        .padding(.horizontal, 20)
        .onChange(of: spotify.playback?.is_playing) { _, _ in
            optimisticPlaying = nil
        }
    }

    private func formatTime(ms: Int) -> String {
        let sec = max(ms / 1000, 0)
        return String(format: "%d:%02d", sec / 60, sec % 60)
    }
}

private struct CombinedLibraryMenuView: View {
    @EnvironmentObject private var spotify: Spotify
    let onBack: () -> Void
    let onSelectEntry: (LibraryEntry) -> Void

    @State private var searchText = ""

    private var combinedItems: [LibraryEntry] {
        let all = spotify.playlists.map(LibraryEntry.playlist) + spotify.albums.map(LibraryEntry.album)
        let query = searchText.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        guard !query.isEmpty else { return all }
        return all.filter { $0.searchableText.contains(query) }
    }

    var body: some View {
        VStack(spacing: 10) {
            TopBarView(
                title: "PLAYLISTY & ALBA",
                showBack: true,
                onBack: onBack,
                trailingLabel: nil,
                trailingSystemImage: "arrow.clockwise",
                onTrailing: {
                    Task { await spotify.loadLibrary() }
                }
            )

            HStack(spacing: 10) {
                Image(systemName: "magnifyingglass")
                    .font(.system(size: 14, weight: .semibold))
                    .foregroundStyle(SonyPalette.accentCyan)

                TextField("Hledat playlist nebo album…", text: $searchText)
                    .textInputAutocapitalization(.never)
                    .autocorrectionDisabled()
                    .font(.subheadline)
                    .foregroundStyle(.white)

                if !searchText.isEmpty {
                    Button {
                        searchText = ""
                    } label: {
                        Image(systemName: "xmark.circle.fill")
                            .foregroundStyle(.white.opacity(0.55))
                    }
                    .buttonStyle(.plain)
                }
            }
            .padding(.horizontal, 12)
            .padding(.vertical, 9)
            .background(
                RoundedRectangle(cornerRadius: 14, style: .continuous)
                    .fill(SonyPalette.panelFill.opacity(0.88))
                    .overlay(
                        RoundedRectangle(cornerRadius: 14, style: .continuous)
                            .stroke(SonyPalette.panelStroke, lineWidth: 1)
                    )
            )

            ScrollView {
                LazyVStack(spacing: 8) {
                    ForEach(combinedItems) { item in
                        Button {
                            onSelectEntry(item)
                        } label: {
                            HStack(spacing: 12) {
                                SquircleCoverView(
                                    url: item.coverURL,
                                    size: 50,
                                    cornerRadius: 13,
                                    fallbackSymbol: "music.note.list"
                                )

                                VStack(alignment: .leading, spacing: 2) {
                                    Text(item.title)
                                        .font(.body.weight(.semibold))
                                        .foregroundStyle(.white)
                                        .lineLimit(1)

                                    Text(item.subtitle.uppercased())
                                        .font(.caption2.weight(.semibold).monospaced())
                                        .foregroundStyle(SonyPalette.accentCyan.opacity(0.88))
                                        .lineLimit(1)
                                }

                                Spacer()

                                Image(systemName: "chevron.right")
                                    .font(.caption.weight(.bold))
                                    .foregroundStyle(SonyPalette.accentCyan.opacity(0.8))
                            }
                            .padding(.horizontal, 12)
                            .padding(.vertical, 8)
                            .background(
                                RoundedRectangle(cornerRadius: 16, style: .continuous)
                                    .fill(SonyPalette.panelFill.opacity(0.82))
                                    .overlay(
                                        RoundedRectangle(cornerRadius: 16, style: .continuous)
                                            .stroke(SonyPalette.panelStroke, lineWidth: 1)
                                    )
                            )
                        }
                        .buttonStyle(.plain)
                    }
                }
                .padding(.top, 2)
            }
        }
        .padding(.horizontal, 20)
    }
}

private struct EntryDetailView: View {
    @EnvironmentObject private var spotify: Spotify
    let entry: LibraryEntry
    let onBack: () -> Void

    @State private var tracks: [TrackItem] = []
    @State private var loading = true

    var body: some View {
        VStack(spacing: 10) {
            TopBarView(
                title: entry.title.uppercased(),
                showBack: true,
                onBack: onBack,
                trailingLabel: nil,
                trailingSystemImage: nil,
                onTrailing: nil
            )

            HStack(spacing: 12) {
                SquircleCoverView(
                    url: entry.coverURL,
                    size: 56,
                    cornerRadius: 14,
                    fallbackSymbol: "music.note"
                )

                VStack(alignment: .leading, spacing: 2) {
                    Text(entry.title)
                        .font(.headline.weight(.bold))
                        .foregroundStyle(.white)
                        .lineLimit(1)

                    Text(entry.subtitle.uppercased())
                        .font(.caption2.weight(.semibold).monospaced())
                        .foregroundStyle(SonyPalette.accentCyan.opacity(0.9))
                        .lineLimit(1)
                }

                Spacer()

                Button {
                    Task {
                        await spotify.playContext(contextURI: entry.contextURI, shuffle: true)
                    }
                } label: {
                    HStack(spacing: 6) {
                        Image(systemName: "shuffle")
                            .font(.caption.weight(.bold))
                        Text("Shuffle")
                            .font(.subheadline.weight(.bold))
                    }
                    .foregroundStyle(SonyPalette.bgBlack)
                    .padding(.horizontal, 14)
                    .padding(.vertical, 9)
                    .background(
                        RoundedRectangle(cornerRadius: 12, style: .continuous)
                            .fill(SonyPalette.accentCyan)
                    )
                }
                .buttonStyle(.plain)
            }
            .padding(10)
            .background(
                RoundedRectangle(cornerRadius: 16, style: .continuous)
                    .fill(SonyPalette.panelFill.opacity(0.86))
                    .overlay(
                        RoundedRectangle(cornerRadius: 16, style: .continuous)
                            .stroke(SonyPalette.panelStroke, lineWidth: 1)
                    )
            )

            if loading {
                Spacer()
                ProgressView()
                    .tint(SonyPalette.accentCyan)
                Text("Načítám skladby…")
                    .font(.caption.monospaced())
                    .foregroundStyle(.white.opacity(0.65))
                Spacer()
            } else {
                ScrollView {
                    LazyVStack(spacing: 6) {
                        ForEach(Array(tracks.enumerated()), id: \.element.id) { index, track in
                            Button {
                                Task {
                                    await spotify.playContext(
                                        contextURI: entry.contextURI,
                                        trackIndex: index,
                                        shuffle: false
                                    )
                                }
                            } label: {
                                HStack(spacing: 12) {
                                    Text(String(format: "%02d", index + 1))
                                        .font(.caption.weight(.semibold).monospacedDigit())
                                        .foregroundStyle(SonyPalette.accentCyan.opacity(0.85))
                                        .frame(width: 24, alignment: .leading)

                                    VStack(alignment: .leading, spacing: 2) {
                                        Text(track.name)
                                            .font(.subheadline.weight(.semibold))
                                            .foregroundStyle(.white)
                                            .lineLimit(1)

                                        if !track.artistSummary.isEmpty {
                                            Text(track.artistSummary)
                                                .font(.caption2)
                                                .foregroundStyle(.white.opacity(0.60))
                                                .lineLimit(1)
                                        }
                                    }

                                    Spacer()

                                    if let ms = track.duration_ms {
                                        Text(formatDuration(ms: ms))
                                            .font(.caption.monospacedDigit())
                                            .foregroundStyle(.white.opacity(0.58))
                                    }
                                }
                                .padding(.horizontal, 12)
                                .padding(.vertical, 9)
                                .background(
                                    RoundedRectangle(cornerRadius: 14, style: .continuous)
                                        .fill(SonyPalette.panelFill.opacity(0.75))
                                        .overlay(
                                            RoundedRectangle(cornerRadius: 14, style: .continuous)
                                                .stroke(SonyPalette.panelStroke.opacity(0.65), lineWidth: 1)
                                        )
                                )
                            }
                            .buttonStyle(.plain)
                        }
                    }
                }
            }
        }
        .padding(.horizontal, 20)
        .task(id: entry.id) {
            loading = true
            switch entry {
            case .playlist(let playlist):
                tracks = await spotify.fetchPlaylistTracks(playlist: playlist)
            case .album(let album):
                tracks = await spotify.fetchAlbumTracks(album: album)
            }
            loading = false
        }
    }

    private func formatDuration(ms: Int) -> String {
        let total = max(ms / 1000, 0)
        return String(format: "%d:%02d", total / 60, total % 60)
    }
}

private struct SquircleCoverView: View {
    let url: URL?
    let size: CGFloat
    let cornerRadius: CGFloat
    let fallbackSymbol: String

    var body: some View {
        AsyncImage(url: url) { phase in
            switch phase {
            case .success(let image):
                image
                    .resizable()
                    .scaledToFill()
            case .failure:
                fallback
            default:
                ZStack {
                    SonyPalette.panelFill
                    ProgressView()
                        .tint(SonyPalette.accentCyan)
                }
            }
        }
        .frame(width: size, height: size)
        .clipShape(RoundedRectangle(cornerRadius: cornerRadius, style: .continuous))
        .overlay(
            RoundedRectangle(cornerRadius: cornerRadius, style: .continuous)
                .stroke(SonyPalette.panelStroke, lineWidth: 1.2)
        )
        .shadow(color: SonyPalette.accentGlow.opacity(0.24), radius: 14, x: 0, y: 6)
    }

    private var fallback: some View {
        ZStack {
            SonyPalette.panelFill
            Image(systemName: fallbackSymbol)
                .font(.system(size: max(size * 0.28, 16), weight: .medium))
                .foregroundStyle(SonyPalette.accentCyan.opacity(0.75))
        }
    }
}
