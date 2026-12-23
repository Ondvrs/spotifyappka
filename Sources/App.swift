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
}

private enum ActiveScreen {
    case player
    case menu
    case detail(LibraryEntry)
}

private enum SonyPalette {
    static let bgBlack = Color(red: 0.03, green: 0.04, blue: 0.06)
    static let panelFill = Color(red: 0.07, green: 0.10, blue: 0.15)
    static let panelStroke = Color(red: 0.25, green: 0.56, blue: 0.88).opacity(0.32)
    static let accentCyan = Color(red: 0.24, green: 0.68, blue: 1.0)
    static let accentGlow = Color(red: 0.12, green: 0.42, blue: 0.78)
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
        VStack(spacing: 22) {
            RoundedRectangle(cornerRadius: 28, style: .continuous)
                .fill(SonyPalette.panelFill)
                .frame(width: 90, height: 90)
                .overlay {
                    RoundedRectangle(cornerRadius: 28, style: .continuous)
                        .stroke(SonyPalette.panelStroke, lineWidth: 1.2)
                }
                .overlay {
                    Image(systemName: "car.fill")
                        .font(.system(size: 36, weight: .semibold))
                        .foregroundStyle(SonyPalette.accentCyan)
                }

            Text("CRUISIFY")
                .font(.system(size: 28, weight: .bold).monospaced())
                .foregroundStyle(.white)

            TextField("Spotify Client ID", text: $clientID)
                .textInputAutocapitalization(.never)
                .autocorrectionDisabled()
                .padding(.horizontal, 18)
                .padding(.vertical, 15)
                .foregroundStyle(.white)
                .background(
                    RoundedRectangle(cornerRadius: 16, style: .continuous)
                        .fill(SonyPalette.panelFill)
                        .overlay(
                            RoundedRectangle(cornerRadius: 16, style: .continuous)
                                .stroke(SonyPalette.panelStroke, lineWidth: 1)
                        )
                )
                .frame(maxWidth: 420)

            Button {
                spotify.login(clientID: clientID)
            } label: {
                Text("Přihlásit přes Spotify")
                    .font(.headline.weight(.bold))
                    .foregroundStyle(SonyPalette.bgBlack)
                    .padding(.horizontal, 28)
                    .padding(.vertical, 14)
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
        .padding(24)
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
                            .scaleEffect(1.35)
                            .blur(radius: 70)
                            .opacity(0.28)
                    }
                }
            }

            RadialGradient(
                colors: [
                    SonyPalette.accentGlow.opacity(0.32),
                    Color.clear
                ],
                center: .topLeading,
                startRadius: 20,
                endRadius: 520
            )

            LinearGradient(
                colors: [
                    SonyPalette.bgBlack.opacity(0.45),
                    SonyPalette.bgBlack.opacity(0.85)
                ],
                startPoint: .top,
                endPoint: .bottom
            )
        }
        .ignoresSafeArea()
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
    let trailingSystemImage: String?
    let onTrailing: (() -> Void)?

    var body: some View {
        HStack(spacing: 12) {
            if showBack, let onBack {
                Button(action: onBack) {
                    HStack(spacing: 6) {
                        Image(systemName: "chevron.left")
                            .font(.system(size: 15, weight: .bold))
                        Text("Zpět")
                            .font(.subheadline.weight(.semibold))
                    }
                    .foregroundStyle(.white)
                    .padding(.horizontal, 14)
                    .padding(.vertical, 9)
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
                    .frame(width: 76, height: 36)
            }

            Spacer()

            Text(title)
                .font(.caption.weight(.bold).monospaced())
                .foregroundStyle(SonyPalette.accentCyan)
                .lineLimit(1)

            Spacer()

            if let trailingSystemImage, let onTrailing {
                Button(action: onTrailing) {
                    Image(systemName: trailingSystemImage)
                        .font(.system(size: 16, weight: .bold))
                        .foregroundStyle(SonyPalette.accentCyan)
                        .frame(width: 40, height: 40)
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
                    .frame(width: 40, height: 40)
            }
        }
        .padding(.bottom, 6)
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
        VStack(spacing: 14) {
            TopBarView(
                title: "CD / BT AUDIO",
                showBack: false,
                onBack: nil,
                trailingSystemImage: "list.bullet",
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
                Spacer(minLength: 2)

                HStack(alignment: .center, spacing: 30) {
                    SquircleCoverView(
                        url: spotify.playback?.item?.album?.images?.first?.url,
                        size: 205,
                        cornerRadius: 28,
                        fallbackSymbol: "music.note"
                    )

                    VStack(alignment: .leading, spacing: 16) {
                        VStack(alignment: .leading, spacing: 5) {
                            Text(spotify.playback?.item?.name ?? "Nic nehraje")
                                .font(.system(size: 30, weight: .bold))
                                .foregroundStyle(.white)
                                .lineLimit(2)

                            Text(spotify.playback?.item?.artists?.map(\.name).joined(separator: ", ") ?? "Cruisify")
                                .font(.system(size: 18, weight: .medium))
                                .foregroundStyle(SonyPalette.accentCyan.opacity(0.9))
                                .lineLimit(1)
                        }

                        VStack(spacing: 8) {
                            GeometryReader { proxy in
                                ZStack(alignment: .leading) {
                                    Capsule()
                                        .fill(Color.white.opacity(0.18))
                                        .frame(height: 5)

                                    Capsule()
                                        .fill(SonyPalette.accentCyan)
                                        .frame(width: proxy.size.width * progressFraction, height: 5)

                                    Circle()
                                        .fill(.white)
                                        .frame(width: 10, height: 10)
                                        .offset(x: max(min(proxy.size.width * progressFraction - 5, proxy.size.width - 10), 0))
                                }
                            }
                            .frame(height: 10)

                            HStack {
                                Text(formatTime(ms: Int(progressMs)))
                                Spacer()
                                Text(formatTime(ms: Int(durationMs)))
                            }
                            .font(.system(size: 14, weight: .semibold).monospacedDigit())
                            .foregroundStyle(.white.opacity(0.68))
                        }

                        HStack(spacing: 18) {
                            Button {
                                Task {
                                    await spotify.send("previous", "POST")
                                }
                            } label: {
                                Image(systemName: "backward.fill")
                                    .font(.system(size: 22, weight: .bold))
                                    .foregroundStyle(.white)
                                    .frame(width: 66, height: 66)
                                    .background(
                                        RoundedRectangle(cornerRadius: 20, style: .continuous)
                                            .fill(SonyPalette.panelFill)
                                            .overlay(
                                                RoundedRectangle(cornerRadius: 20, style: .continuous)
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
                                    .font(.system(size: 27, weight: .bold))
                                    .foregroundStyle(SonyPalette.bgBlack)
                                    .frame(width: 82, height: 66)
                                    .background(
                                        RoundedRectangle(cornerRadius: 20, style: .continuous)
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
                                    .font(.system(size: 22, weight: .bold))
                                    .foregroundStyle(.white)
                                    .frame(width: 66, height: 66)
                                    .background(
                                        RoundedRectangle(cornerRadius: 20, style: .continuous)
                                            .fill(SonyPalette.panelFill)
                                            .overlay(
                                                RoundedRectangle(cornerRadius: 20, style: .continuous)
                                                    .stroke(SonyPalette.panelStroke, lineWidth: 1)
                                            )
                                    )
                            }
                            .buttonStyle(.plain)
                        }
                    }
                    .frame(maxWidth: .infinity, alignment: .leading)
                }
                .padding(18)
                .background(
                    RoundedRectangle(cornerRadius: 28, style: .continuous)
                        .fill(SonyPalette.panelFill.opacity(0.68))
                        .overlay(
                            RoundedRectangle(cornerRadius: 28, style: .continuous)
                                .stroke(SonyPalette.panelStroke, lineWidth: 1)
                        )
                )

                Spacer(minLength: 2)

                if !spotify.message.isEmpty {
                    Text(spotify.message)
                        .font(.caption.monospaced())
                        .foregroundStyle(.white.opacity(0.68))
                        .lineLimit(1)
                }
            }
        }
        .padding(.horizontal, 24)
        .padding(.top, 14)
        .padding(.bottom, 18)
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

    private var combinedItems: [LibraryEntry] {
        let pl = spotify.playlists.map(LibraryEntry.playlist)
        let al = spotify.albums.map(LibraryEntry.album)
        return pl + al
    }

    var body: some View {
        VStack(spacing: 14) {
            TopBarView(
                title: "LIBRARY",
                showBack: true,
                onBack: onBack,
                trailingSystemImage: "arrow.clockwise",
                onTrailing: {
                    Task { await spotify.loadLibrary() }
                }
            )

            ScrollView {
                LazyVStack(spacing: 10) {
                    ForEach(combinedItems) { item in
                        Button {
                            onSelectEntry(item)
                        } label: {
                            HStack(spacing: 14) {
                                SquircleCoverView(
                                    url: item.coverURL,
                                    size: 56,
                                    cornerRadius: 14,
                                    fallbackSymbol: "music.note.list"
                                )

                                VStack(alignment: .leading, spacing: 3) {
                                    Text(item.title)
                                        .font(.headline.weight(.semibold))
                                        .foregroundStyle(.white)
                                        .lineLimit(1)

                                    Text(item.subtitle.uppercased())
                                        .font(.caption2.weight(.semibold).monospaced())
                                        .foregroundStyle(SonyPalette.accentCyan.opacity(0.85))
                                        .lineLimit(1)
                                }

                                Spacer()

                                Image(systemName: "chevron.right")
                                    .font(.subheadline.weight(.bold))
                                    .foregroundStyle(SonyPalette.accentCyan.opacity(0.75))
                            }
                            .padding(.horizontal, 14)
                            .padding(.vertical, 10)
                            .background(
                                RoundedRectangle(cornerRadius: 18, style: .continuous)
                                    .fill(SonyPalette.panelFill.opacity(0.82))
                                    .overlay(
                                        RoundedRectangle(cornerRadius: 18, style: .continuous)
                                            .stroke(SonyPalette.panelStroke, lineWidth: 1)
                                    )
                            )
                        }
                        .buttonStyle(.plain)
                    }
                }
                .padding(.vertical, 4)
            }
        }
        .padding(.horizontal, 24)
        .padding(.top, 14)
        .padding(.bottom, 18)
    }
}

private struct EntryDetailView: View {
    @EnvironmentObject private var spotify: Spotify
    let entry: LibraryEntry
    let onBack: () -> Void

    @State private var tracks: [TrackItem] = []
    @State private var loading = true

    var body: some View {
        VStack(spacing: 14) {
            TopBarView(
                title: entry.title.uppercased(),
                showBack: true,
                onBack: onBack,
                trailingSystemImage: nil,
                onTrailing: nil
            )

            HStack(spacing: 16) {
                SquircleCoverView(
                    url: entry.coverURL,
                    size: 72,
                    cornerRadius: 16,
                    fallbackSymbol: "music.note"
                )

                VStack(alignment: .leading, spacing: 4) {
                    Text(entry.title)
                        .font(.title3.weight(.bold))
                        .foregroundStyle(.white)
                        .lineLimit(1)

                    Text(entry.subtitle.uppercased())
                        .font(.caption.weight(.semibold).monospaced())
                        .foregroundStyle(SonyPalette.accentCyan.opacity(0.9))
                        .lineLimit(1)
                }

                Spacer()

                Button {
                    Task {
                        await spotify.playContext(contextURI: entry.contextURI, shuffle: true)
                    }
                } label: {
                    HStack(spacing: 8) {
                        Image(systemName: "shuffle")
                            .font(.subheadline.weight(.bold))
                        Text("Shuffle")
                            .font(.subheadline.weight(.bold))
                    }
                    .foregroundStyle(SonyPalette.bgBlack)
                    .padding(.horizontal, 18)
                    .padding(.vertical, 12)
                    .background(
                        RoundedRectangle(cornerRadius: 14, style: .continuous)
                            .fill(SonyPalette.accentCyan)
                    )
                }
                .buttonStyle(.plain)
            }
            .padding(14)
            .background(
                RoundedRectangle(cornerRadius: 20, style: .continuous)
                    .fill(SonyPalette.panelFill.opacity(0.85))
                    .overlay(
                        RoundedRectangle(cornerRadius: 20, style: .continuous)
                            .stroke(SonyPalette.panelStroke, lineWidth: 1)
                    )
            )

            if loading {
                Spacer()
                ProgressView()
                    .tint(SonyPalette.accentCyan)
                Text("Načítám skladby…")
                    .font(.subheadline.monospaced())
                    .foregroundStyle(.white.opacity(0.65))
                Spacer()
            } else {
                ScrollView {
                    LazyVStack(spacing: 8) {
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
                                HStack(spacing: 14) {
                                    Text(String(format: "%02d", index + 1))
                                        .font(.subheadline.weight(.semibold).monospacedDigit())
                                        .foregroundStyle(SonyPalette.accentCyan.opacity(0.8))
                                        .frame(width: 28, alignment: .leading)

                                    VStack(alignment: .leading, spacing: 2) {
                                        Text(track.name)
                                            .font(.body.weight(.semibold))
                                            .foregroundStyle(.white)
                                            .lineLimit(1)

                                        if !track.artistSummary.isEmpty {
                                            Text(track.artistSummary)
                                                .font(.caption)
                                                .foregroundStyle(.white.opacity(0.62))
                                                .lineLimit(1)
                                        }
                                    }

                                    Spacer()

                                    if let ms = track.duration_ms {
                                        Text(formatDuration(ms: ms))
                                            .font(.subheadline.monospacedDigit())
                                            .foregroundStyle(.white.opacity(0.58))
                                    }
                                }
                                .padding(.horizontal, 16)
                                .padding(.vertical, 12)
                                .background(
                                    RoundedRectangle(cornerRadius: 16, style: .continuous)
                                        .fill(SonyPalette.panelFill.opacity(0.72))
                                        .overlay(
                                            RoundedRectangle(cornerRadius: 16, style: .continuous)
                                                .stroke(SonyPalette.panelStroke.opacity(0.7), lineWidth: 1)
                                        )
                                )
                            }
                            .buttonStyle(.plain)
                        }
                    }
                }
            }
        }
        .padding(.horizontal, 24)
        .padding(.top, 14)
        .padding(.bottom, 18)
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
        .shadow(color: SonyPalette.accentGlow.opacity(0.28), radius: 20, x: 0, y: 10)
    }

    private var fallback: some View {
        ZStack {
            SonyPalette.panelFill
            Image(systemName: fallbackSymbol)
                .font(.system(size: max(size * 0.28, 18), weight: .medium))
                .foregroundStyle(SonyPalette.accentCyan.opacity(0.75))
        }
    }
}
