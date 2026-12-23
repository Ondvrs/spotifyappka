import SwiftUI

private enum LibrarySource {
    case playlist(Playlist)
    case album(AlbumInfo)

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
                MainCruisifyView()
            } else {
                LoginView()
            }
        }
    }
}

private struct LoginView: View {
    @EnvironmentObject private var spotify: Spotify
    @State private var clientID = ""

    var body: some View {
        VStack(spacing: 18) {
            Text("Cruisify")
                .font(.largeTitle.bold())

            TextField("Spotify Client ID", text: $clientID)
                .textInputAutocapitalization(.never)
                .autocorrectionDisabled()
                .padding()
                .background(.white.opacity(0.08), in: RoundedRectangle(cornerRadius: 12))
                .frame(maxWidth: 420)

            Button("Přihlásit přes Spotify") {
                spotify.login(clientID: clientID)
            }
            .buttonStyle(.borderedProminent)

            if !spotify.message.isEmpty {
                Text(spotify.message)
                    .font(.footnote)
                    .foregroundStyle(.red)
                    .multilineTextAlignment(.center)
            }
        }
        .padding()
    }
}

private struct MainCruisifyView: View {
    @EnvironmentObject private var spotify: Spotify
    @State private var selectedSource: LibrarySource?

    var body: some View {
        HStack(spacing: 16) {
            LibraryMenuView(selectedSource: $selectedSource)
                .frame(maxWidth: .infinity)

            NowPlayingPaneView(selectedSource: $selectedSource)
                .frame(width: 340)
        }
        .padding()
        .background(Color.black.ignoresSafeArea())
        .task {
            await spotify.refresh()
            await spotify.loadLibrary()
        }
    }
}

private struct LibraryMenuView: View {
    @EnvironmentObject private var spotify: Spotify
    @Binding var selectedSource: LibrarySource?
    @State private var tab = 0 // 0 = Playlisty, 1 = Alba

    private let columns = [
        GridItem(.adaptive(minimum: 145), spacing: 14)
    ]

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            HStack {
                Picker("Knihovna", selection: $tab) {
                    Text("Playlisty").tag(0)
                    Text("Alba").tag(1)
                }
                .pickerStyle(.segmented)
                .frame(maxWidth: 260)

                Spacer()

                Button {
                    Task { await spotify.loadLibrary() }
                } label: {
                    Image(systemName: "arrow.clockwise")
                        .font(.title3)
                }
                .buttonStyle(.bordered)
            }

            if let active = selectedSource {
                SourceDetailView(source: active) {
                    selectedSource = nil
                }
            } else {
                ScrollView {
                    LazyVGrid(columns: columns, spacing: 14) {
                        if tab == 0 {
                            ForEach(spotify.playlists) { playlist in
                                CoverTileView(
                                    title: playlist.name,
                                    subtitle: "Playlist",
                                    coverURL: playlist.coverURL,
                                    fallbackIcon: "music.note.list"
                                )
                                .onTapGesture {
                                    selectedSource = .playlist(playlist)
                                }
                            }
                        } else {
                            ForEach(spotify.albums) { album in
                                CoverTileView(
                                    title: album.name,
                                    subtitle: album.artistSummary,
                                    coverURL: album.coverURL,
                                    fallbackIcon: "square.stack"
                                )
                                .onTapGesture {
                                    selectedSource = .album(album)
                                }
                            }
                        }
                    }
                    .padding(.vertical, 4)
                }
            }
        }
    }
}

private struct CoverTileView: View {
    let title: String
    let subtitle: String
    let coverURL: URL?
    let fallbackIcon: String

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            AsyncImage(url: coverURL) { phase in
                switch phase {
                case .success(let image):
                    image
                        .resizable()
                        .scaledToFill()
                case .failure:
                    placeholder
                default:
                    ProgressView()
                        .frame(maxWidth: .infinity, maxHeight: .infinity)
                        .background(.white.opacity(0.06))
                }
            }
            .frame(height: 135)
            .frame(maxWidth: .infinity)
            .clipShape(RoundedRectangle(cornerRadius: 12))

            Text(title)
                .font(.subheadline.weight(.semibold))
                .lineLimit(1)

            if !subtitle.isEmpty {
                Text(subtitle)
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .lineLimit(1)
            }
        }
        .padding(8)
        .background(.white.opacity(0.05), in: RoundedRectangle(cornerRadius: 14))
    }

    private var placeholder: some View {
        ZStack {
            RoundedRectangle(cornerRadius: 12)
                .fill(.white.opacity(0.08))
            Image(systemName: fallbackIcon)
                .font(.title2)
                .foregroundStyle(.secondary)
        }
    }
}

private struct SourceDetailView: View {
    @EnvironmentObject private var spotify: Spotify
    let source: LibrarySource
    let onBack: () -> Void

    @State private var tracks: [TrackItem] = []
    @State private var loading = true

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            HStack(spacing: 12) {
                Button {
                    onBack()
                } label: {
                    Label("Zpět", systemImage: "chevron.left")
                }
                .buttonStyle(.bordered)

                AsyncImage(url: source.coverURL) { phase in
                    if case .success(let image) = phase {
                        image.resizable().scaledToFill()
                    } else {
                        Color.white.opacity(0.08)
                    }
                }
                .frame(width: 64, height: 64)
                .clipShape(RoundedRectangle(cornerRadius: 10))

                VStack(alignment: .leading, spacing: 2) {
                    Text(source.title)
                        .font(.headline)
                        .lineLimit(1)
                    Text(source.subtitle)
                        .font(.caption)
                        .foregroundStyle(.secondary)
                        .lineLimit(1)
                }

                Spacer()

                Button {
                    Task {
                        await spotify.playContext(contextURI: source.contextURI, shuffle: true)
                    }
                } label: {
                    Label("Shuffle", systemImage: "shuffle")
                        .font(.subheadline.weight(.semibold))
                }
                .buttonStyle(.borderedProminent)
            }

            if loading {
                ProgressView("Načítám skladby...")
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
            } else {
                List {
                    ForEach(Array(tracks.enumerated()), id: \.element.identifier) { index, track in
                        Button {
                            Task {
                                await spotify.playContext(
                                    contextURI: source.contextURI,
                                    trackIndex: index,
                                    shuffle: false
                                )
                            }
                        } label: {
                            HStack {
                                Text("\(index + 1)")
                                    .font(.caption.monospacedDigit())
                                    .foregroundStyle(.secondary)
                                    .frame(width: 24, alignment: .leading)

                                VStack(alignment: .leading, spacing: 2) {
                                    Text(track.name)
                                        .font(.subheadline.weight(.medium))
                                        .lineLimit(1)
                                    if !track.artistSummary.isEmpty {
                                        Text(track.artistSummary)
                                            .font(.caption)
                                            .foregroundStyle(.secondary)
                                            .lineLimit(1)
                                    }
                                }

                                Spacer()

                                if let ms = track.duration_ms {
                                    Text(formatDuration(ms: ms))
                                        .font(.caption.monospacedDigit())
                                        .foregroundStyle(.secondary)
                                }
                            }
                        }
                        .buttonStyle(.plain)
                    }
                }
                .listStyle(.plain)
                .scrollContentBackground(.hidden)
            }
        }
        .task(id: source.contextURI) {
            loading = true
            switch source {
            case .playlist(let p):
                tracks = await spotify.fetchPlaylistTracks(playlist: p)
            case .album(let a):
                tracks = await spotify.fetchAlbumTracks(album: a)
            }
            loading = false
        }
    }

    private func formatDuration(ms: Int) -> String {
        let totalSec = max(ms / 1000, 0)
        return String(format: "%d:%02d", totalSec / 60, totalSec % 60)
    }
}

private struct NowPlayingPaneView: View {
    @EnvironmentObject private var spotify: Spotify
    @Binding var selectedSource: LibrarySource?

    private var vol: Int {
        spotify.playback?.device?.volume_percent ?? 50
    }

    var body: some View {
        VStack(spacing: 14) {
            AsyncImage(url: spotify.playback?.item?.album?.images?.first?.url) { phase in
                if case .success(let image) = phase {
                    image.resizable().scaledToFill()
                } else {
                    RoundedRectangle(cornerRadius: 14)
                        .fill(.white.opacity(0.08))
                        .overlay {
                            Image(systemName: "car.fill")
                                .font(.largeTitle)
                                .foregroundStyle(.secondary)
                        }
                }
            }
            .frame(width: 150, height: 150)
            .clipShape(RoundedRectangle(cornerRadius: 14))

            VStack(spacing: 4) {
                Text(spotify.playback?.item?.name ?? "Nic nehraje")
                    .font(.headline)
                    .lineLimit(1)
                Text(spotify.playback?.item?.artists?.map(\.name).joined(separator: ", ") ?? "Cruisify")
                    .font(.subheadline)
                    .foregroundStyle(.secondary)
                    .lineLimit(1)
            }

            HStack(spacing: 14) {
                Button {
                    Task { await spotify.toggleShuffle() }
                } label: {
                    Image(systemName: "shuffle")
                        .foregroundStyle(spotify.playback?.shuffle_state == true ? .green : .white)
                }

                Button {
                    Task { await spotify.send("previous", "POST") }
                } label: {
                    Image(systemName: "backward.fill")
                        .font(.title3)
                }

                Button {
                    let playing = spotify.playback?.is_playing == true
                    Task { await spotify.send(playing ? "pause" : "play", "PUT") }
                } label: {
                    Image(systemName: spotify.playback?.is_playing == true ? "pause.circle.fill" : "play.circle.fill")
                        .font(.system(size: 44))
                }

                Button {
                    Task { await spotify.send("next", "POST") }
                } label: {
                    Image(systemName: "forward.fill")
                        .font(.title3)
                }

                Button {
                    Task { await spotify.cycleRepeat() }
                } label: {
                    Image(systemName: spotify.playback?.repeat_state == "track" ? "repeat.1" : "repeat")
                        .foregroundStyle(spotify.playback?.repeat_state != "off" && spotify.playback?.repeat_state != nil ? .green : .white)
                }
            }
            .buttonStyle(.plain)

            HStack(spacing: 12) {
                Button("-10%") {
                    Task { await spotify.setVolume(vol - 10) }
                }
                .buttonStyle(.bordered)

                Text("\(vol)%")
                    .font(.footnote.monospacedDigit())
                    .frame(width: 44)

                Button("+10%") {
                    Task { await spotify.setVolume(vol + 10) }
                }
                .buttonStyle(.bordered)
            }

            if !spotify.message.isEmpty {
                Text(spotify.message)
                    .font(.caption)
                    .foregroundStyle(.red)
                    .multilineTextAlignment(.center)
            }

            Spacer(minLength: 0)

            Button("Odhlásit", role: .destructive) {
                selectedSource = nil
                spotify.logout()
            }
            .font(.caption)
        }
        .padding()
        .background(.white.opacity(0.05), in: RoundedRectangle(cornerRadius: 16))
    }
}
