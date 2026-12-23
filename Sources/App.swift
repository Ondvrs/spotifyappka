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
        .background(Color.black.ignoresSafeArea())
    }
}

private struct LoginView: View {
    @EnvironmentObject private var spotify: Spotify
    @State private var clientID = ""

    var body: some View {
        VStack(spacing: 22) {
            RoundedRectangle(cornerRadius: 32, style: .continuous)
                .fill(Color.white.opacity(0.10))
                .frame(width: 92, height: 92)
                .overlay {
                    Image(systemName: "car.fill")
                        .font(.system(size: 38, weight: .semibold))
                        .foregroundStyle(.white)
                }

            Text("Cruisify")
                .font(.system(size: 30, weight: .bold))
                .foregroundStyle(.white)

            TextField("Spotify Client ID", text: $clientID)
                .textInputAutocapitalization(.never)
                .autocorrectionDisabled()
                .padding(.horizontal, 18)
                .padding(.vertical, 15)
                .foregroundStyle(.white)
                .background(
                    RoundedRectangle(cornerRadius: 18, style: .continuous)
                        .fill(Color.white.opacity(0.10))
                        .overlay(
                            RoundedRectangle(cornerRadius: 18, style: .continuous)
                                .stroke(Color.white.opacity(0.14), lineWidth: 1)
                        )
                )
                .frame(maxWidth: 420)

            Button {
                spotify.login(clientID: clientID)
            } label: {
                Text("Přihlásit přes Spotify")
                    .font(.headline.weight(.semibold))
                    .foregroundStyle(.black)
                    .padding(.horizontal, 28)
                    .padding(.vertical, 14)
                    .background(Capsule().fill(Color.white))
            }
            .buttonStyle(.plain)

            if !spotify.message.isEmpty {
                Text(spotify.message)
                    .font(.footnote)
                    .foregroundStyle(Color.white.opacity(0.75))
                    .multilineTextAlignment(.center)
                    .padding(.horizontal)
            }
        }
        .padding(24)
    }
}

private struct AmbientBackdropView: View {
    let coverURL: URL?

    var body: some View {
        ZStack {
            Color.black

            if let coverURL {
                AsyncImage(url: coverURL) { phase in
                    if case .success(let image) = phase {
                        image
                            .resizable()
                            .scaledToFill()
                            .scaleEffect(1.35)
                            .blur(radius: 65)
                            .opacity(0.45)
                    }
                }
            }

            LinearGradient(
                colors: [
                    Color.black.opacity(0.35),
                    Color.black.opacity(0.65)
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
            AmbientBackdropView(coverURL: spotify.playback?.item?.album?.images?.first?.url)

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
                            .font(.system(size: 15, weight: .semibold))
                        Text("Zpět")
                            .font(.subheadline.weight(.semibold))
                    }
                    .foregroundStyle(.white)
                    .padding(.horizontal, 14)
                    .padding(.vertical, 9)
                    .background(
                        Capsule()
                            .fill(Color.white.opacity(0.14))
                    )
                }
                .buttonStyle(.plain)
            } else {
                Color.clear
                    .frame(width: 76, height: 36)
            }

            Spacer()

            Text(title)
                .font(.subheadline.weight(.semibold))
                .foregroundStyle(.white.opacity(0.85))
                .lineLimit(1)

            Spacer()

            if let trailingSystemImage, let onTrailing {
                Button(action: onTrailing) {
                    Image(systemName: trailingSystemImage)
                        .font(.system(size: 16, weight: .semibold))
                        .foregroundStyle(.white)
                        .frame(width: 40, height: 40)
                        .background(
                            Circle()
                                .fill(Color.white.opacity(0.14))
                        )
                }
                .buttonStyle(.plain)
            } else {
                Color.clear
                    .frame(width: 40, height: 40)
            }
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
                title: "",
                showBack: false,
                onBack: nil,
                trailingSystemImage: "list.bullet",
                onTrailing: onOpenMenu
            )

            if isLoading && spotify.playback?.item == nil {
                Spacer()
                ProgressView()
                    .tint(.white)
                Text("Načítám přehrávání…")
                    .font(.subheadline)
                    .foregroundStyle(.white.opacity(0.65))
                Spacer()
            } else {
                Spacer(minLength: 2)

                HStack(alignment: .center, spacing: 34) {
                    SquircleCoverView(
                        url: spotify.playback?.item?.album?.images?.first?.url,
                        size: 210,
                        cornerRadius: 34,
                        fallbackSymbol: "music.note"
                    )

                    VStack(alignment: .leading, spacing: 18) {
                        VStack(alignment: .leading, spacing: 5) {
                            Text(spotify.playback?.item?.name ?? "Nic nehraje")
                                .font(.system(size: 32, weight: .bold))
                                .foregroundStyle(.white)
                                .lineLimit(2)

                            Text(spotify.playback?.item?.artists?.map(\.name).joined(separator: ", ") ?? "Cruisify")
                                .font(.system(size: 19, weight: .medium))
                                .foregroundStyle(.white.opacity(0.65))
                                .lineLimit(1)
                        }

                        VStack(spacing: 8) {
                            GeometryReader { proxy in
                                ZStack(alignment: .leading) {
                                    Capsule()
                                        .fill(Color.white.opacity(0.24))
                                        .frame(height: 4)

                                    Capsule()
                                        .fill(Color.white)
                                        .frame(width: proxy.size.width * progressFraction, height: 4)

                                    Circle()
                                        .fill(Color.white)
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
                            .font(.system(size: 15, weight: .medium).monospacedDigit())
                            .foregroundStyle(.white.opacity(0.62))
                        }

                        HStack(spacing: 20) {
                            Button {
                                Task {
                                    await spotify.send("previous", "POST")
                                }
                            } label: {
                                Image(systemName: "backward.fill")
                                    .font(.system(size: 22, weight: .semibold))
                                    .foregroundStyle(.white)
                                    .frame(width: 68, height: 68)
                                    .background(
                                        Circle()
                                            .fill(Color.white.opacity(0.15))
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
                                    .font(.system(size: 28, weight: .bold))
                                    .foregroundStyle(.black)
                                    .frame(width: 82, height: 82)
                                    .background(
                                        Circle()
                                            .fill(Color.white)
                                    )
                            }
                            .buttonStyle(.plain)

                            Button {
                                Task {
                                    await spotify.send("next", "POST")
                                }
                            } label: {
                                Image(systemName: "forward.fill")
                                    .font(.system(size: 22, weight: .semibold))
                                    .foregroundStyle(.white)
                                    .frame(width: 68, height: 68)
                                    .background(
                                        Circle()
                                            .fill(Color.white.opacity(0.15))
                                    )
                            }
                            .buttonStyle(.plain)
                        }
                    }
                    .frame(maxWidth: .infinity, alignment: .leading)
                }

                Spacer(minLength: 2)

                if !spotify.message.isEmpty {
                    Text(spotify.message)
                        .font(.caption)
                        .foregroundStyle(.white.opacity(0.65))
                        .lineLimit(1)
                }
            }
        }
        .padding(.horizontal, 26)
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
                title: "Playlisty & Alba",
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
                                    size: 58,
                                    cornerRadius: 15,
                                    fallbackSymbol: "music.note.list"
                                )

                                VStack(alignment: .leading, spacing: 3) {
                                    Text(item.title)
                                        .font(.headline.weight(.semibold))
                                        .foregroundStyle(.white)
                                        .lineLimit(1)

                                    Text(item.subtitle)
                                        .font(.subheadline)
                                        .foregroundStyle(.white.opacity(0.62))
                                        .lineLimit(1)
                                }

                                Spacer()

                                Image(systemName: "chevron.right")
                                    .font(.subheadline.weight(.semibold))
                                    .foregroundStyle(.white.opacity(0.45))
                            }
                            .padding(.horizontal, 14)
                            .padding(.vertical, 10)
                            .background(
                                RoundedRectangle(cornerRadius: 20, style: .continuous)
                                    .fill(Color.white.opacity(0.10))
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
                title: entry.title,
                showBack: true,
                onBack: onBack,
                trailingSystemImage: nil,
                onTrailing: nil
            )

            HStack(spacing: 16) {
                SquircleCoverView(
                    url: entry.coverURL,
                    size: 74,
                    cornerRadius: 18,
                    fallbackSymbol: "music.note"
                )

                VStack(alignment: .leading, spacing: 4) {
                    Text(entry.title)
                        .font(.title3.weight(.bold))
                        .foregroundStyle(.white)
                        .lineLimit(1)

                    Text(entry.subtitle)
                        .font(.subheadline)
                        .foregroundStyle(.white.opacity(0.65))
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
                    .foregroundStyle(.black)
                    .padding(.horizontal, 18)
                    .padding(.vertical, 12)
                    .background(Capsule().fill(Color.white))
                }
                .buttonStyle(.plain)
            }
            .padding(14)
            .background(
                RoundedRectangle(cornerRadius: 22, style: .continuous)
                    .fill(Color.white.opacity(0.11))
            )

            if loading {
                Spacer()
                ProgressView()
                    .tint(.white)
                Text("Načítám skladby…")
                    .font(.subheadline)
                    .foregroundStyle(.white.opacity(0.62))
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
                                    Text("\(index + 1)")
                                        .font(.subheadline.monospacedDigit())
                                        .foregroundStyle(.white.opacity(0.48))
                                        .frame(width: 26, alignment: .leading)

                                    VStack(alignment: .leading, spacing: 2) {
                                        Text(track.name)
                                            .font(.body.weight(.semibold))
                                            .foregroundStyle(.white)
                                            .lineLimit(1)

                                        if !track.artistSummary.isEmpty {
                                            Text(track.artistSummary)
                                                .font(.caption)
                                                .foregroundStyle(.white.opacity(0.60))
                                                .lineLimit(1)
                                        }
                                    }

                                    Spacer()

                                    if let ms = track.duration_ms {
                                        Text(formatDuration(ms: ms))
                                            .font(.subheadline.monospacedDigit())
                                            .foregroundStyle(.white.opacity(0.55))
                                    }
                                }
                                .padding(.horizontal, 16)
                                .padding(.vertical, 12)
                                .background(
                                    RoundedRectangle(cornerRadius: 16, style: .continuous)
                                        .fill(Color.white.opacity(0.08))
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
                    Color.white.opacity(0.08)
                    ProgressView()
                        .tint(.white.opacity(0.75))
                }
            }
        }
        .frame(width: size, height: size)
        .clipShape(RoundedRectangle(cornerRadius: cornerRadius, style: .continuous))
        .shadow(color: .black.opacity(0.35), radius: 18, x: 0, y: 10)
    }

    private var fallback: some View {
        ZStack {
            Color.white.opacity(0.10)
            Image(systemName: fallbackSymbol)
                .font(.system(size: max(size * 0.28, 18), weight: .medium))
                .foregroundStyle(.white.opacity(0.6))
        }
    }
}
