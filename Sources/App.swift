import SwiftUI
import MapKit
import CoreLocation
import AVFoundation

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
        case .album(let a): return a.artistSummary.isEmpty ? "Playlist" : pTitle(a)
        }
    }

    private func pTitle(_ a: AlbumInfo) -> String { a.name }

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
    case widget
    case fullMap
    case settings
    case menu
    case detail(LibraryEntry)
}

private enum PlaybackControlMode: String, CaseIterable {
    case apiOnly = "api"
    case wakeThenAPI = "wake_api"

    var title: String {
        switch self {
        case .apiOnly: return "Pouze Spotify API"
        case .wakeThenAPI: return "Probudit Spotify + API"
        }
    }

    var description: String {
        switch self {
        case .apiOnly:
            return "Posílá příkazy přímo přes Web API a Spotify otevírá až při výpadku."
        case .wakeThenAPI:
            return "Před příkazem zkusí otevřít Spotify aplikaci, aby se předešlo uspání."
        }
    }
}

private enum SplitRatioPreset: String, CaseIterable {
    case mapLarger = "60 / 40"
    case balanced = "50 / 50"
    case playerLarger = "40 / 60"

    var firstFraction: CGFloat {
        switch self {
        case .mapLarger: return 0.60
        case .balanced: return 0.50
        case .playerLarger: return 0.40
        }
    }

    var next: SplitRatioPreset {
        switch self {
        case .mapLarger: return .balanced
        case .balanced: return .playerLarger
        case .playerLarger: return .mapLarger
        }
    }
}

private enum SpotifyGreen {
    static let highlight = Color(red: 0.11, green: 0.73, blue: 0.33)
}

private struct WeatherSnapshot {
    let temperatureText: String
    let symbolName: String
    let conditionText: String
}

private struct OpenMeteoResponse: Decodable {
    struct Current: Decodable {
        let temperature_2m: Double
        let weather_code: Int
    }
    let current: Current
}

@MainActor
private final class CarVoiceGuide {
    private let synthesizer = AVSpeechSynthesizer()
    private var lastSpokenText = ""
    private var lastSpokenDate: Date?

    func speak(_ text: String, muted: Bool, force: Bool = false) {
        guard !muted else { return }
        let cleaned = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !cleaned.isEmpty else { return }

        if !force, cleaned == lastSpokenText,
           let lastDate = lastSpokenDate,
           Date.now.timeIntervalSince(lastDate) < 8 {
            return
        }

        lastSpokenText = cleaned
        lastSpokenDate = .now

        if synthesizer.isSpeaking {
            synthesizer.stopSpeaking(at: .word)
        }

        let utterance = AVSpeechUtterance(string: cleaned)
        utterance.voice = AVSpeechSynthesisVoice(language: "cs-CZ")
        utterance.rate = AVSpeechUtteranceDefaultSpeechRate * 1.03
        synthesizer.speak(utterance)
    }

    func stop() {
        if synthesizer.isSpeaking {
            synthesizer.stopSpeaking(at: .immediate)
        }
    }
}

@MainActor
private final class CarWeatherTracker: ObservableObject {
    @Published var snapshot: WeatherSnapshot?
    @Published var statusText: String = "Čekám na polohu…"

    private var lastFetchedCoordinate: CLLocationCoordinate2D?
    private var lastFetchDate: Date?

    func updateWeather(for coordinate: CLLocationCoordinate2D?, force: Bool = false) async {
        guard let coordinate else {
            statusText = "Poloha zatím není k dispozici"
            return
        }

        if !force, let lastDate = lastFetchDate, let lastCoord = lastFetchedCoordinate {
            let elapsed = Date.now.timeIntervalSince(lastDate)
            let movedMeters = CLLocation(latitude: lastCoord.latitude, longitude: lastCoord.longitude)
                .distance(from: CLLocation(latitude: coordinate.latitude, longitude: coordinate.longitude))
            if elapsed < 300 && movedMeters < 1500 {
                return
            }
        }

        statusText = "Načítám počasí…"

        var comps = URLComponents(string: "https://api.open-meteo.com/v1/forecast")!
        comps.queryItems = [
            .init(name: "latitude", value: String(format: "%.4f", coordinate.latitude)),
            .init(name: "longitude", value: String(format: "%.4f", coordinate.longitude)),
            .init(name: "current", value: "temperature_2m,weather_code"),
            .init(name: "timezone", value: "auto")
        ]

        guard let url = comps.url else {
            statusText = "Chybná adresa API počasí"
            return
        }

        do {
            let (data, response) = try await URLSession.shared.data(from: url)
            guard let http = response as? HTTPURLResponse, (200..<300).contains(http.statusCode) else {
                let code = (response as? HTTPURLResponse)?.statusCode ?? 0
                statusText = "Chyba serveru počasí (\(code))"
                return
            }

            let decoded = try JSONDecoder().decode(OpenMeteoResponse.self, from: data)
            let tempC = Int(round(decoded.current.temperature_2m))
            let mapped = Self.mapWeatherCode(decoded.current.weather_code)

            snapshot = WeatherSnapshot(
                temperatureText: "\(tempC)°C",
                symbolName: mapped.symbol,
                conditionText: mapped.description
            )
            statusText = ""
            lastFetchedCoordinate = coordinate
            lastFetchDate = .now
        } catch {
            let detail = error.localizedDescription.trimmingCharacters(in: .whitespacesAndNewlines)
            statusText = detail.isEmpty ? "Chyba načítání počasí" : detail
        }
    }

    private static func mapWeatherCode(_ code: Int) -> (symbol: String, description: String) {
        switch code {
        case 0:
            return ("sun.max.fill", "Jasno")
        case 1, 2:
            return ("cloud.sun.fill", "Polojasno")
        case 3:
            return ("cloud.fill", "Zataženo")
        case 45, 48:
            return ("cloud.fog.fill", "Mlha")
        case 51, 53, 55, 56, 57:
            return ("cloud.drizzle.fill", "Mrholení")
        case 61, 63, 65, 66, 67, 80, 81, 82:
            return ("cloud.rain.fill", "Déšť")
        case 71, 73, 75, 77, 85, 86:
            return ("cloud.snow.fill", "Sněžení")
        case 95, 96, 99:
            return ("cloud.bolt.rain.fill", "Bouřka")
        default:
            return ("cloud.sun.fill", "Proměnlivo")
        }
    }
}

@MainActor
private final class CarLocationTracker: NSObject, ObservableObject, CLLocationManagerDelegate {
    @Published var userCoordinate: CLLocationCoordinate2D?
    @Published var statusMessage: String?

    private let manager = CLLocationManager()

    private var hasLocationBackgroundMode: Bool {
        guard let modes = Bundle.main.object(forInfoDictionaryKey: "UIBackgroundModes") as? [String] else {
            return false
        }
        return modes.contains("location")
    }

    override init() {
        super.init()
        manager.delegate = self
        manager.desiredAccuracy = kCLLocationAccuracyBestForNavigation
        manager.distanceFilter = 5
        applyBackgroundConfigurationIfAuthorized()
    }

    private func applyBackgroundConfigurationIfAuthorized() {
        guard hasLocationBackgroundMode else { return }
        switch manager.authorizationStatus {
        case .authorizedWhenInUse, .authorizedAlways:
            manager.allowsBackgroundLocationUpdates = true
            manager.pausesLocationUpdatesAutomatically = false
        default:
            manager.allowsBackgroundLocationUpdates = false
        }
    }

    func requestOrRefreshLocation() {
        switch manager.authorizationStatus {
        case .notDetermined:
            statusMessage = "Potvrď přístup k poloze…"
            manager.requestWhenInUseAuthorization()
        case .authorizedWhenInUse, .authorizedAlways:
            applyBackgroundConfigurationIfAuthorized()
            if userCoordinate == nil {
                statusMessage = "Hledám polohu…"
            }
            manager.startUpdatingLocation()
            manager.requestLocation()
        case .denied, .restricted:
            statusMessage = "Poloha je vypnutá v Nastavení"
        @unknown default:
            break
        }
    }

    nonisolated func locationManagerDidChangeAuthorization(_ manager: CLLocationManager) {
        let status = manager.authorizationStatus
        Task { @MainActor in
            switch status {
            case .authorizedWhenInUse, .authorizedAlways:
                self.applyBackgroundConfigurationIfAuthorized()
                if self.userCoordinate == nil {
                    self.statusMessage = "Hledám polohu…"
                }
                self.manager.startUpdatingLocation()
                self.manager.requestLocation()
            case .denied, .restricted:
                self.statusMessage = "Poloha je vypnutá v Nastavení"
            default:
                break
            }
        }
    }

    nonisolated func locationManager(_ manager: CLLocationManager, didUpdateLocations locations: [CLLocation]) {
        guard let latest = locations.last else { return }
        let coord = latest.coordinate
        Task { @MainActor in
            self.userCoordinate = coord
            self.statusMessage = nil
        }
    }

    nonisolated func locationManager(_ manager: CLLocationManager, didFailWithError error: Error) {
        Task { @MainActor in
            if self.userCoordinate == nil {
                self.statusMessage = "GPS signál se zatím nenačetl"
            }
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
        VStack(spacing: 20) {
            RoundedRectangle(cornerRadius: 28, style: .continuous)
                .fill(Color.white.opacity(0.08))
                .frame(width: 84, height: 84)
                .overlay {
                    Image(systemName: "car.fill")
                        .font(.system(size: 34, weight: .medium))
                        .foregroundStyle(.white)
                }

            Text("Cruisify")
                .font(.system(size: 28, weight: .semibold, design: .rounded))
                .foregroundStyle(.white)

            TextField("Spotify Client ID", text: $clientID)
                .textInputAutocapitalization(.never)
                .autocorrectionDisabled()
                .padding(.horizontal, 16)
                .padding(.vertical, 14)
                .foregroundStyle(.white)
                .background(RoundedRectangle(cornerRadius: 16, style: .continuous).fill(Color.white.opacity(0.08)))
                .frame(maxWidth: 400)

            Button {
                spotify.login(clientID: clientID)
            } label: {
                Text("Přihlásit přes Spotify")
                    .font(.body.weight(.semibold))
                    .foregroundStyle(.black)
                    .padding(.horizontal, 24)
                    .padding(.vertical, 12)
                    .background(Capsule().fill(Color.white))
            }
            .buttonStyle(.plain)

            if !spotify.message.isEmpty {
                Text(spotify.message)
                    .font(.footnote)
                    .foregroundStyle(.white.opacity(0.75))
                    .multilineTextAlignment(.center)
                    .padding(.horizontal)
            }
        }
        .padding(24)
    }
}

private struct AppleBackdropView: View {
    let coverURL: URL?

    var body: some View {
        GeometryReader { proxy in
            ZStack {
                Color.black

                if let coverURL {
                    AsyncImage(url: coverURL) { phase in
                        if case .success(let image) = phase {
                            image
                                .resizable()
                                .scaledToFill()
                                .frame(width: proxy.size.width, height: proxy.size.height)
                                .scaleEffect(1.2)
                                .blur(radius: 70)
                                .opacity(0.32)
                        }
                    }
                    .id(coverURL)
                }

                LinearGradient(
                    colors: [Color.black.opacity(0.35), Color.black.opacity(0.72)],
                    startPoint: .top,
                    endPoint: .bottom
                )
            }
            .frame(width: proxy.size.width, height: proxy.size.height)
            .clipped()
        }
        .ignoresSafeArea()
        .allowsHitTesting(false)
    }
}

private struct MainShellView: View {
    @EnvironmentObject private var spotify: Spotify
    @Environment(\.scenePhase) private var scenePhase
    @StateObject private var locationTracker = CarLocationTracker()
    @StateObject private var weatherTracker = CarWeatherTracker()

    @AppStorage("cruisify.playback_control_mode") private var controlModeRaw: String = PlaybackControlMode.apiOnly.rawValue

    @State private var screen: ActiveScreen = .player
    @State private var isLoadingInitial = true
    @State private var displayProgressMs: Double = 0
    @State private var lastSyncDate: Date = .now

    @State private var splitEnabled = true
    @State private var mapOnLeft = true
    @State private var splitRatio: SplitRatioPreset = .mapLarger

    private var controlMode: PlaybackControlMode {
        PlaybackControlMode(rawValue: controlModeRaw) ?? .apiOnly
    }

    private func triggerPlaybackAction(_ action: String, _ method: String, context: String? = nil) async {
        if controlMode == .wakeThenAPI {
            spotify.openSpotifyApp()
            try? await Task.sleep(for: .milliseconds(350))
        }

        if action == "play" && method == "PUT" {
            await spotify.send("play", "PUT", context: context)
            try? await Task.sleep(for: .milliseconds(500))
            await spotify.refresh()

            if spotify.playback?.is_playing == true {
                return
            }

            let recent = await spotify.fetchLastPlayed()
            if let recentContext = recent.contextURI, !recentContext.isEmpty {
                await spotify.playContext(contextURI: recentContext, shuffle: false)
                try? await Task.sleep(for: .milliseconds(500))
                await spotify.refresh()
                if spotify.playback?.is_playing == true { return }
            }
            if let recentTrack = recent.trackURI, !recentTrack.isEmpty {
                await spotify.playLastTrackURI(recentTrack)
                try? await Task.sleep(for: .milliseconds(500))
                await spotify.refresh()
                if spotify.playback?.is_playing == true { return }
            }

            if let savedContext = spotify.lastContextURI, !savedContext.isEmpty {
                await spotify.playContext(contextURI: savedContext, shuffle: false)
                try? await Task.sleep(for: .milliseconds(500))
                await spotify.refresh()
                if spotify.playback?.is_playing == true { return }
            }

            if spotify.playlists.isEmpty && spotify.albums.isEmpty {
                await spotify.loadLibrary()
            }
            if let firstPlaylist = spotify.playlists.first {
                await spotify.playContext(contextURI: firstPlaylist.uri, shuffle: true)
            } else if let firstAlbum = spotify.albums.first {
                await spotify.playContext(contextURI: firstAlbum.uri, shuffle: true)
            }
            try? await Task.sleep(for: .milliseconds(450))
            await spotify.refresh()
            return
        }

        await spotify.send(action, method, context: context)
    }

    var body: some View {
        ZStack {
            AppleBackdropView(coverURL: spotify.playback?.item?.album?.images?.first?.url)

            Group {
                switch screen {
                case .player:
                    PlayerWorkspaceView(
                        isLoading: isLoadingInitial,
                        progressMs: currentInterpolatedProgressMs(),
                        splitEnabled: splitEnabled,
                        mapOnLeft: mapOnLeft,
                        splitRatio: splitRatio,
                        userCoordinate: locationTracker.userCoordinate,
                        locationStatusMessage: locationTracker.statusMessage,
                        onRequestLocation: { locationTracker.requestOrRefreshLocation() },
                        onSeekCompleted: { targetMs in
                            displayProgressMs = targetMs
                            lastSyncDate = .now
                        },
                        onPlaybackAction: { action, method in
                            await triggerPlaybackAction(action, method)
                        }
                    )
                case .widget:
                    WidgetDashboardView(
                        userCoordinate: locationTracker.userCoordinate,
                        weatherSnapshot: weatherTracker.snapshot,
                        weatherStatus: weatherTracker.statusText,
                        onBack: { screen = .player },
                        onRefreshWeather: {
                            locationTracker.requestOrRefreshLocation()
                            await weatherTracker.updateWeather(for: locationTracker.userCoordinate, force: true)
                        },
                        onTogglePlayPause: { isPlaying in
                            await triggerPlaybackAction(isPlaying ? "pause" : "play", "PUT")
                        }
                    )
                case .fullMap:
                    FullMapModeView(
                        userCoordinate: locationTracker.userCoordinate,
                        locationStatusMessage: locationTracker.statusMessage,
                        onRequestLocation: { locationTracker.requestOrRefreshLocation() },
                        onBack: { screen = .player },
                        onPlaybackAction: { action, method in
                            await triggerPlaybackAction(action, method)
                        }
                    )
                case .settings:
                    SettingsModeView(
                        selectedModeRaw: $controlModeRaw,
                        onBack: { screen = .player }
                    )
                case .menu:
                    CombinedLibraryMenuView(
                        onBack: { screen = .player },
                        onSelectEntry: { entry in screen = .detail(entry) }
                    )
                case .detail(let entry):
                    EntryDetailView(entry: entry, onBack: { screen = .menu })
                }
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
        }
        .overlay(alignment: .topTrailing) {
            if case .player = screen {
                HStack(spacing: 8) {
                    Button {
                        screen = .settings
                    } label: {
                        Image(systemName: "gearshape.fill")
                            .font(.system(size: 15, weight: .semibold))
                            .foregroundStyle(.white)
                            .frame(width: 40, height: 40)
                            .background(Circle().fill(Color.black.opacity(0.5)))
                            .overlay(Circle().stroke(Color.white.opacity(0.16), lineWidth: 1))
                    }
                    .buttonStyle(.plain)

                    Button {
                        screen = .fullMap
                    } label: {
                        Image(systemName: "map.fill")
                            .font(.system(size: 15, weight: .semibold))
                            .foregroundStyle(.white)
                            .frame(width: 40, height: 40)
                            .background(Circle().fill(Color.black.opacity(0.5)))
                            .overlay(Circle().stroke(Color.white.opacity(0.16), lineWidth: 1))
                    }
                    .buttonStyle(.plain)

                    Button {
                        screen = .widget
                        Task {
                            await weatherTracker.updateWeather(for: locationTracker.userCoordinate)
                        }
                    } label: {
                        Image(systemName: "square.grid.2x2.fill")
                            .font(.system(size: 15, weight: .semibold))
                            .foregroundStyle(.white)
                            .frame(width: 40, height: 40)
                            .background(Circle().fill(Color.black.opacity(0.5)))
                            .overlay(Circle().stroke(Color.white.opacity(0.16), lineWidth: 1))
                    }
                    .buttonStyle(.plain)

                    if splitEnabled {
                        Button {
                            mapOnLeft.toggle()
                        } label: {
                            Image(systemName: "arrow.left.arrow.right")
                                .font(.system(size: 14, weight: .semibold))
                                .foregroundStyle(.white)
                                .frame(width: 40, height: 40)
                                .background(Circle().fill(Color.black.opacity(0.5)))
                                .overlay(Circle().stroke(Color.white.opacity(0.16), lineWidth: 1))
                        }
                        .buttonStyle(.plain)

                        Button {
                            splitRatio = splitRatio.next
                        } label: {
                            Text(displayedRatioLabel)
                                .font(.caption.weight(.semibold).monospacedDigit())
                                .foregroundStyle(.white)
                                .padding(.horizontal, 12)
                                .frame(height: 40)
                                .background(Capsule().fill(Color.black.opacity(0.5)))
                                .overlay(Capsule().stroke(Color.white.opacity(0.16), lineWidth: 1))
                        }
                        .buttonStyle(.plain)
                    }

                    Button {
                        splitEnabled.toggle()
                    } label: {
                        let iconName = splitEnabled ? "rectangle.split.2x1.fill" : "rectangle.split.2x1"
                        let tintColor: Color = splitEnabled ? SpotifyGreen.highlight : .white
                        Image(systemName: iconName)
                            .font(.system(size: 15, weight: .semibold))
                            .foregroundStyle(tintColor)
                            .frame(width: 40, height: 40)
                            .background(Circle().fill(Color.black.opacity(0.5)))
                            .overlay(Circle().stroke(Color.white.opacity(0.16), lineWidth: 1))
                    }
                    .buttonStyle(.plain)

                    Button {
                        screen = .menu
                    } label: {
                        Image(systemName: "list.bullet")
                            .font(.system(size: 16, weight: .semibold))
                            .foregroundStyle(.white)
                            .frame(width: 42, height: 42)
                            .background(Circle().fill(Color.black.opacity(0.5)))
                            .overlay(Circle().stroke(Color.white.opacity(0.18), lineWidth: 1))
                    }
                    .buttonStyle(.plain)
                }
                .padding(.top, 10)
                .padding(.trailing, 20)
                .zIndex(10)
            }
        }
        .onAppear {
            locationTracker.requestOrRefreshLocation()
        }
        .task(id: locationTracker.userCoordinate.map { "\($0.latitude),\($0.longitude)" }) {
            await weatherTracker.updateWeather(for: locationTracker.userCoordinate)
        }
        .task {
            isLoadingInitial = true
            spotify.openSpotifyApp(onlyOnce: true)
            await spotify.refresh()
            syncProgressFromPlayback()
            await spotify.loadLibrary()
            isLoadingInitial = false
        }
        .onChange(of: scenePhase) { _, newPhase in
            if newPhase == .active, spotify.loggedIn {
                Task {
                    await spotify.refresh()
                    syncProgressFromPlayback()
                    await weatherTracker.updateWeather(for: locationTracker.userCoordinate)
                }
            }
        }
        .onChange(of: spotify.playback?.progress_ms) { _, _ in syncProgressFromPlayback() }
        .onChange(of: spotify.playback?.is_playing) { _, _ in syncProgressFromPlayback() }
        .onChange(of: spotify.playback?.item?.name) { _, _ in syncProgressFromPlayback() }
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

    private var displayedRatioLabel: String {
        let first = mapOnLeft ? splitRatio.firstFraction : (1.0 - splitRatio.firstFraction)
        let second = 1.0 - first
        return "\(Int(round(first * 100)))/\(Int(round(second * 100)))"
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

private struct SettingsModeView: View {
    @EnvironmentObject private var spotify: Spotify
    @Binding var selectedModeRaw: String
    let onBack: () -> Void

    var body: some View {
        ScrollView {
            VStack(spacing: 14) {
                VStack(alignment: .leading, spacing: 10) {
                    Text("Ovládání skladeb")
                        .font(.headline.weight(.bold))
                        .foregroundStyle(.white)

                    Text("Na iOS nelze poslat systémové multimediální tlačítko do cizí aplikace; ovládání jde přes Spotify Web API. Můžeš ale zvolit, zda se má před příkazem zkusit probudit Spotify.")
                        .font(.caption)
                        .foregroundStyle(.white.opacity(0.68))

                    ForEach(PlaybackControlMode.allCases, id: \.rawValue) { mode in
                        let isSelected = selectedModeRaw == mode.rawValue
                        Button {
                            selectedModeRaw = mode.rawValue
                        } label: {
                            HStack(spacing: 12) {
                                VStack(alignment: .leading, spacing: 2) {
                                    Text(mode.title)
                                        .font(.subheadline.weight(.semibold))
                                        .foregroundStyle(.white)
                                    Text(mode.description)
                                        .font(.caption2)
                                        .foregroundStyle(.white.opacity(0.65))
                                        .multilineTextAlignment(.leading)
                                }

                                Spacer()

                                Image(systemName: isSelected ? "checkmark.circle.fill" : "circle")
                                    .font(.system(size: 20, weight: .semibold))
                                    .foregroundStyle(isSelected ? SpotifyGreen.highlight : .white.opacity(0.45))
                            }
                            .padding(14)
                            .background(
                                RoundedRectangle(cornerRadius: 18, style: .continuous)
                                    .fill(Color.white.opacity(isSelected ? 0.14 : 0.08))
                                    .overlay(
                                        RoundedRectangle(cornerRadius: 18, style: .continuous)
                                            .stroke(isSelected ? SpotifyGreen.highlight.opacity(0.55) : Color.white.opacity(0.12), lineWidth: 1)
                                    )
                            )
                        }
                        .buttonStyle(.plain)
                    }
                }
                .padding(18)
                .background(
                    RoundedRectangle(cornerRadius: 24, style: .continuous)
                        .fill(Color.white.opacity(0.08))
                        .overlay(RoundedRectangle(cornerRadius: 24, style: .continuous).stroke(Color.white.opacity(0.12), lineWidth: 1))
                )

                HStack(spacing: 12) {
                    Button {
                        spotify.openSpotifyApp()
                    } label: {
                        HStack(spacing: 8) {
                            Image(systemName: "arrow.up.forward.app.fill")
                            Text("Otevřít Spotify")
                                .font(.subheadline.weight(.semibold))
                        }
                        .foregroundStyle(.black)
                        .frame(maxWidth: .infinity)
                        .padding(.vertical, 12)
                        .background(Capsule().fill(Color.white))
                    }
                    .buttonStyle(.plain)

                    Button(role: .destructive) {
                        spotify.logout()
                    } label: {
                        Text("Odhlásit")
                            .font(.subheadline.weight(.semibold))
                            .foregroundStyle(.white)
                            .frame(maxWidth: .infinity)
                            .padding(.vertical, 12)
                            .background(Capsule().fill(Color.red.opacity(0.35)))
                            .overlay(Capsule().stroke(Color.red.opacity(0.6), lineWidth: 1))
                    }
                    .buttonStyle(.plain)
                }
            }
            .padding(.horizontal, 20)
            .padding(.bottom, 16)
        }
        .safeAreaInset(edge: .top, spacing: 0) {
            TopBarView(
                title: "Nastavení",
                showBack: true,
                onBack: onBack,
                trailingSystemImage: nil,
                onTrailing: nil
            )
        }
    }
}

private struct FullMapModeView: View {
    @EnvironmentObject private var spotify: Spotify
    let userCoordinate: CLLocationCoordinate2D?
    let locationStatusMessage: String?
    let onRequestLocation: () -> Void
    let onBack: () -> Void
    let onPlaybackAction: (String, String) async -> Void

    var body: some View {
        ZStack {
            CarNavigationMapPane(
                userCoordinate: userCoordinate,
                locationStatusMessage: locationStatusMessage,
                onRequestLocation: onRequestLocation,
                fullScreenLayout: true,
                fullBleedBackground: true
            )
            .ignoresSafeArea()

            VStack(spacing: 8) {
                TopBarView(
                    title: "Full map mode",
                    showBack: true,
                    onBack: onBack,
                    trailingSystemImage: nil,
                    onTrailing: nil
                )

                Spacer(minLength: 0)

                HStack(spacing: 14) {
                    SquircleCoverView(
                        url: spotify.playback?.item?.album?.images?.first?.url,
                        size: 44,
                        cornerRadius: 11,
                        fallbackSymbol: "music.note"
                    )

                    VStack(alignment: .leading, spacing: 2) {
                        Text(spotify.playback?.item?.name ?? "Nic nehraje")
                            .font(.subheadline.weight(.bold))
                            .foregroundStyle(.white)
                            .lineLimit(1)

                        Text(spotify.playback?.item?.artists?.map(\.name).joined(separator: ", ") ?? "Cruisify")
                            .font(.caption)
                            .foregroundStyle(.white.opacity(0.65))
                            .lineLimit(1)
                    }

                    Spacer(minLength: 8)

                    Button {
                        Task { await onPlaybackAction("previous", "POST") }
                    } label: {
                        Image(systemName: "backward.fill")
                            .font(.system(size: 16, weight: .semibold))
                            .foregroundStyle(.white)
                            .frame(width: 40, height: 40)
                            .background(Circle().fill(Color.white.opacity(0.14)))
                    }
                    .buttonStyle(.plain)

                    let isPlaying = spotify.playback?.is_playing == true
                    Button {
                        Task { await onPlaybackAction(isPlaying ? "pause" : "play", "PUT") }
                    } label: {
                        Image(systemName: isPlaying ? "pause.fill" : "play.fill")
                            .font(.system(size: 18, weight: .bold))
                            .foregroundStyle(.black)
                            .frame(width: 44, height: 44)
                            .background(Circle().fill(Color.white))
                    }
                    .buttonStyle(.plain)

                    Button {
                        Task { await onPlaybackAction("next", "POST") }
                    } label: {
                        Image(systemName: "forward.fill")
                            .font(.system(size: 16, weight: .semibold))
                            .foregroundStyle(.white)
                            .frame(width: 40, height: 40)
                            .background(Circle().fill(Color.white.opacity(0.14)))
                    }
                    .buttonStyle(.plain)
                }
                .padding(.horizontal, 16)
                .padding(.vertical, 8)
                .background(
                    RoundedRectangle(cornerRadius: 20, style: .continuous)
                        .fill(Color.black.opacity(0.84))
                        .overlay(RoundedRectangle(cornerRadius: 20, style: .continuous).stroke(Color.white.opacity(0.14), lineWidth: 1))
                )
                .padding(.horizontal, 14)
                .padding(.bottom, 10)
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }
}

private struct WidgetDashboardView: View {
    @EnvironmentObject private var spotify: Spotify
    let userCoordinate: CLLocationCoordinate2D?
    let weatherSnapshot: WeatherSnapshot?
    let weatherStatus: String
    let onBack: () -> Void
    let onRefreshWeather: () async -> Void
    let onTogglePlayPause: (Bool) async -> Void

    @State private var now: Date = .now

    private static let timeFormatter: DateFormatter = {
        let df = DateFormatter()
        df.locale = Locale(identifier: "cs_CZ")
        df.dateFormat = "HH:mm"
        return df
    }()

    private static let weekdayFormatter: DateFormatter = {
        let df = DateFormatter()
        df.locale = Locale(identifier: "cs_CZ")
        df.dateFormat = "EEEE"
        return df
    }()

    private static let dateFormatter: DateFormatter = {
        let df = DateFormatter()
        df.locale = Locale(identifier: "cs_CZ")
        df.dateFormat = "d. MMMM yyyy"
        return df
    }()

    private var weekdayText: String {
        let raw = Self.weekdayFormatter.string(from: now)
        return raw.prefix(1).uppercased() + raw.dropFirst()
    }

    var body: some View {
        HStack(spacing: 16) {
            VStack(alignment: .leading, spacing: 8) {
                Text(weekdayText)
                    .font(.title3.weight(.semibold))
                    .foregroundStyle(SpotifyGreen.highlight)

                Text(Self.timeFormatter.string(from: now))
                    .font(.system(size: 64, weight: .bold, design: .rounded).monospacedDigit())
                    .foregroundStyle(.white)
                    .minimumScaleFactor(0.7)
                    .lineLimit(1)

                Text(Self.dateFormatter.string(from: now))
                    .font(.headline.weight(.medium))
                    .foregroundStyle(.white.opacity(0.72))

                Spacer(minLength: 0)
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
            .padding(22)
            .background(
                RoundedRectangle(cornerRadius: 24, style: .continuous)
                    .fill(Color.white.opacity(0.08))
                    .overlay(RoundedRectangle(cornerRadius: 24, style: .continuous).stroke(Color.white.opacity(0.12), lineWidth: 1))
            )

            VStack(spacing: 16) {
                HStack(alignment: .center, spacing: 16) {
                    if let weatherSnapshot {
                        Image(systemName: weatherSnapshot.symbolName)
                            .symbolRenderingMode(.multicolor)
                            .font(.system(size: 40, weight: .medium))
                            .frame(width: 52, height: 52)

                        VStack(alignment: .leading, spacing: 3) {
                            Text(weatherSnapshot.temperatureText)
                                .font(.system(size: 32, weight: .bold, design: .rounded).monospacedDigit())
                                .foregroundStyle(.white)

                            Text(weatherSnapshot.conditionText)
                                .font(.subheadline)
                                .foregroundStyle(.white.opacity(0.7))
                                .lineLimit(1)
                        }
                    } else {
                        Image(systemName: "cloud.sun.fill")
                            .symbolRenderingMode(.multicolor)
                            .font(.system(size: 36, weight: .medium))
                            .frame(width: 48, height: 48)

                        VStack(alignment: .leading, spacing: 3) {
                            Text("--°C")
                                .font(.system(size: 30, weight: .bold, design: .rounded).monospacedDigit())
                                .foregroundStyle(.white)

                            Text(weatherStatus)
                                .font(.caption)
                                .foregroundStyle(.white.opacity(0.72))
                                .lineLimit(3)
                        }
                    }

                    Spacer(minLength: 0)
                }
                .frame(maxWidth: .infinity, maxHeight: .infinity)
                .padding(20)
                .background(
                    RoundedRectangle(cornerRadius: 24, style: .continuous)
                        .fill(Color.white.opacity(0.08))
                        .overlay(RoundedRectangle(cornerRadius: 24, style: .continuous).stroke(Color.white.opacity(0.12), lineWidth: 1))
                )

                HStack(spacing: 14) {
                    SquircleCoverView(
                        url: spotify.playback?.item?.album?.images?.first?.url,
                        size: 58,
                        cornerRadius: 15,
                        fallbackSymbol: "music.note"
                    )

                    VStack(alignment: .leading, spacing: 2) {
                        Text(spotify.playback?.item?.name ?? "Nic nehraje")
                            .font(.headline.weight(.bold))
                            .foregroundStyle(.white)
                            .lineLimit(1)

                        Text(spotify.playback?.item?.artists?.map(\.name).joined(separator: ", ") ?? "Cruisify")
                            .font(.subheadline)
                            .foregroundStyle(.white.opacity(0.65))
                            .lineLimit(1)
                    }

                    Spacer(minLength: 4)

                    let isPlaying = spotify.playback?.is_playing == true
                    Button {
                        Task {
                            await onTogglePlayPause(isPlaying)
                        }
                    } label: {
                        Image(systemName: isPlaying ? "pause.fill" : "play.fill")
                            .font(.system(size: 20, weight: .bold))
                            .foregroundStyle(.black)
                            .frame(width: 48, height: 48)
                            .background(Circle().fill(Color.white))
                    }
                    .buttonStyle(.plain)
                }
                .frame(maxWidth: .infinity)
                .padding(18)
                .background(
                    RoundedRectangle(cornerRadius: 24, style: .continuous)
                        .fill(Color.white.opacity(0.08))
                        .overlay(RoundedRectangle(cornerRadius: 24, style: .continuous).stroke(Color.white.opacity(0.12), lineWidth: 1))
                )
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
        }
        .padding(.horizontal, 20)
        .padding(.bottom, 16)
        .safeAreaInset(edge: .top, spacing: 0) {
            TopBarView(
                title: "Widget mode",
                showBack: true,
                onBack: onBack,
                trailingSystemImage: "arrow.clockwise",
                onTrailing: {
                    Task {
                        await onRefreshWeather()
                    }
                }
            )
        }
        .task {
            while !Task.isCancelled {
                now = .now
                try? await Task.sleep(for: .seconds(1))
            }
        }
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
                    HStack(spacing: 5) {
                        Image(systemName: "chevron.left")
                            .font(.system(size: 15, weight: .semibold))
                        Text("Zpět")
                            .font(.subheadline.weight(.medium))
                    }
                    .foregroundStyle(.white)
                    .padding(.horizontal, 12)
                    .padding(.vertical, 8)
                    .background(Capsule().fill(Color.black.opacity(0.55)))
                    .overlay(Capsule().stroke(Color.white.opacity(0.16), lineWidth: 1))
                }
                .buttonStyle(.plain)
            } else {
                Color.clear.frame(width: 44, height: 34)
            }

            Spacer(minLength: 8)

            if !title.isEmpty {
                Text(title)
                    .font(.subheadline.weight(.semibold))
                    .foregroundStyle(.white.opacity(0.92))
                    .lineLimit(1)
                    .padding(.horizontal, 12)
                    .padding(.vertical, 6)
                    .background(Capsule().fill(Color.black.opacity(0.45)))
            }

            Spacer(minLength: 8)

            if let trailingSystemImage, let onTrailing {
                Button(action: onTrailing) {
                    Image(systemName: trailingSystemImage)
                        .font(.system(size: 16, weight: .semibold))
                        .foregroundStyle(.white)
                        .frame(width: 38, height: 38)
                        .background(Circle().fill(Color.black.opacity(0.55)))
                        .overlay(Circle().stroke(Color.white.opacity(0.16), lineWidth: 1))
                }
                .buttonStyle(.plain)
            } else {
                Color.clear.frame(width: 38, height: 38)
            }
        }
        .padding(.horizontal, 20)
        .padding(.top, 6)
        .padding(.bottom, 6)
    }
}

private struct CarNavigationMapPane: View {
    let userCoordinate: CLLocationCoordinate2D?
    let locationStatusMessage: String?
    let onRequestLocation: () -> Void
    var fullScreenLayout: Bool = false
    var fullBleedBackground: Bool = false

    @State private var cameraPosition: MapCameraPosition = .userLocation(followsHeading: true, fallback: .automatic)
    @State private var destinationQuery = ""
    @State private var routeStatus: String?
    @State private var routePolyline: MKPolyline?
    @State private var routeDestinationCoordinate: CLLocationCoordinate2D?
    @State private var routeSummary: String?
    @State private var activeSteps: [MKRoute.Step] = []
    @State private var currentStepIndex: Int = 0
    @State private var isNavigating: Bool = false
    @State private var voiceMuted: Bool = false
    @State private var lastRerouteDate: Date?

    private let voiceGuide = CarVoiceGuide()

    private var paneShape: RoundedRectangle {
        RoundedRectangle(cornerRadius: fullBleedBackground ? 0 : 24, style: .continuous)
    }

    private var currentStep: MKRoute.Step? {
        guard isNavigating, activeSteps.indices.contains(currentStepIndex) else { return nil }
        return activeSteps[currentStepIndex]
    }

    private var distanceToCurrentStepMeters: Double? {
        guard let coord = userCoordinate, let step = currentStep else { return nil }
        let stepCoord = step.polyline.coordinate
        return CLLocation(latitude: coord.latitude, longitude: coord.longitude)
            .distance(from: CLLocation(latitude: stepCoord.latitude, longitude: stepCoord.longitude))
    }

    var body: some View {
        ZStack(alignment: .bottom) {
            Map(position: $cameraPosition) {
                UserAnnotation()
                if let dest = routeDestinationCoordinate {
                    Marker(destinationQuery.isEmpty ? "Cíl" : destinationQuery, coordinate: dest)
                        .tint(.blue)
                }
                if let polyline = routePolyline {
                    MapPolyline(polyline)
                        .stroke(Color.blue, lineWidth: 5)
                }
            }
            .mapStyle(.standard(elevation: .realistic, pointsOfInterest: .including([.gasStation, .parking, .restaurant])))
            .mapControls {
                MapCompass()
            }
            .overlay(alignment: .top) {
                if let step = currentStep {
                    HStack(spacing: 12) {
                        Image(systemName: stepSymbol(for: step.instructions))
                            .font(.system(size: 22, weight: .bold))
                            .foregroundStyle(SpotifyGreen.highlight)
                            .frame(width: 40, height: 40)
                            .background(Circle().fill(Color.white.opacity(0.12)))

                        VStack(alignment: .leading, spacing: 2) {
                            if let dist = distanceToCurrentStepMeters {
                                Text(formatDistance(meters: dist))
                                    .font(.headline.weight(.bold).monospacedDigit())
                                    .foregroundStyle(SpotifyGreen.highlight)
                            }
                            Text(step.instructions.isEmpty ? "Pokračuj po trase" : step.instructions)
                                .font(.subheadline.weight(.semibold))
                                .foregroundStyle(.white)
                                .lineLimit(2)
                        }

                        Spacer(minLength: 6)

                        Button {
                            voiceMuted.toggle()
                            if voiceMuted {
                                voiceGuide.stop()
                            } else {
                                voiceGuide.speak(step.instructions, muted: false, force: true)
                            }
                        } label: {
                            Image(systemName: voiceMuted ? "speaker.slash.fill" : "speaker.wave.2.fill")
                                .font(.system(size: 15, weight: .semibold))
                                .foregroundStyle(voiceMuted ? .white.opacity(0.6) : .white)
                                .frame(width: 36, height: 36)
                                .background(Circle().fill(Color.white.opacity(0.14)))
                        }
                        .buttonStyle(.plain)

                        Button {
                            stopNavigation()
                        } label: {
                            Image(systemName: "xmark")
                                .font(.system(size: 14, weight: .bold))
                                .foregroundStyle(.white)
                                .frame(width: 36, height: 36)
                                .background(Circle().fill(Color.red.opacity(0.55)))
                        }
                        .buttonStyle(.plain)
                    }
                    .padding(.horizontal, 14)
                    .padding(.vertical, 10)
                    .background(
                        RoundedRectangle(cornerRadius: 20, style: .continuous)
                            .fill(Color.black.opacity(0.86))
                            .overlay(RoundedRectangle(cornerRadius: 20, style: .continuous).stroke(Color.white.opacity(0.15), lineWidth: 1))
                    )
                    .padding(.horizontal, 14)
                    .padding(.top, fullBleedBackground ? 58 : 10)
                }
            }
            .overlay(alignment: fullScreenLayout ? .bottomTrailing : .topTrailing) {
                Button {
                    onRequestLocation()
                    cameraPosition = .userLocation(followsHeading: true, fallback: .automatic)
                } label: {
                    Image(systemName: "location.fill")
                        .font(.system(size: 15, weight: .semibold))
                        .foregroundStyle(.white)
                        .frame(width: 42, height: 42)
                        .background(Circle().fill(Color.black.opacity(0.75)))
                        .overlay(Circle().stroke(Color.white.opacity(0.18), lineWidth: 1))
                }
                .buttonStyle(.plain)
                .padding(.horizontal, 14)
                .padding(.bottom, fullScreenLayout ? 156 : 10)
                .padding(.top, fullScreenLayout ? 0 : 10)
            }

            VStack(spacing: 6) {
                if let summary = routeSummary {
                    HStack(spacing: 10) {
                        Text(summary)
                            .font(.caption.weight(.semibold))
                            .foregroundStyle(.white)

                        if !activeSteps.isEmpty {
                            Button {
                                if isNavigating {
                                    stopNavigation()
                                } else {
                                    startNavigation()
                                }
                            } label: {
                                HStack(spacing: 4) {
                                    Image(systemName: isNavigating ? "stop.fill" : "location.north.fill")
                                        .font(.caption2.weight(.bold))
                                    Text(isNavigating ? "Ukončit" : "Start")
                                        .font(.caption.weight(.bold))
                                }
                                .foregroundStyle(.black)
                                .padding(.horizontal, 10)
                                .padding(.vertical, 4)
                                .background(Capsule().fill(isNavigating ? Color.white.opacity(0.85) : SpotifyGreen.highlight))
                            }
                            .buttonStyle(.plain)
                        }

                        Button {
                            clearRoute()
                        } label: {
                            Image(systemName: "xmark.circle.fill")
                                .font(.caption)
                                .foregroundStyle(.white.opacity(0.75))
                        }
                        .buttonStyle(.plain)
                    }
                    .padding(.horizontal, 12)
                    .padding(.vertical, 5)
                    .background(Capsule().fill(Color.black.opacity(0.82)))
                }

                HStack(spacing: 8) {
                    Image(systemName: "magnifyingglass")
                        .font(.system(size: 14, weight: .semibold))
                        .foregroundStyle(.white.opacity(0.75))

                    TextField("Kam navigovat…", text: $destinationQuery)
                        .textInputAutocapitalization(.words)
                        .autocorrectionDisabled()
                        .font(.subheadline)
                        .foregroundStyle(.white)
                        .onSubmit {
                            calculateAndShowRoute()
                        }

                    Button {
                        calculateAndShowRoute()
                    } label: {
                        Text("Trasa")
                            .font(.subheadline.weight(.bold))
                            .foregroundStyle(.black)
                            .padding(.horizontal, 14)
                            .padding(.vertical, 8)
                            .background(Capsule().fill(Color.white))
                    }
                    .buttonStyle(.plain)
                }
                .padding(.horizontal, 12)
                .padding(.vertical, 8)
                .background(RoundedRectangle(cornerRadius: 16, style: .continuous).fill(Color.black.opacity(0.84)))

                if let info = routeStatus ?? (userCoordinate == nil ? locationStatusMessage : nil) {
                    Button {
                        onRequestLocation()
                        cameraPosition = .userLocation(followsHeading: true, fallback: .automatic)
                    } label: {
                        Text(info)
                            .font(.caption2)
                            .foregroundStyle(.white.opacity(0.9))
                            .padding(.horizontal, 10)
                            .padding(.vertical, 4)
                            .background(Capsule().fill(Color.black.opacity(0.72)))
                    }
                    .buttonStyle(.plain)
                }
            }
            .frame(maxWidth: fullScreenLayout ? 460 : .infinity)
            .padding(.horizontal, 14)
            .padding(.bottom, fullBleedBackground ? 102 : 10)
        }
        .clipShape(paneShape)
        .overlay {
            if !fullBleedBackground {
                paneShape.stroke(Color.white.opacity(0.12), lineWidth: 1)
            }
        }
        .clipped()
        .onAppear {
            onRequestLocation()
            cameraPosition = .userLocation(followsHeading: true, fallback: .automatic)
        }
        .onDisappear {
            voiceGuide.stop()
        }
        .onChange(of: userCoordinate.map { "\($0.latitude),\($0.longitude)" }) { _, _ in
            handleLocationUpdateDuringNavigation()
        }
    }

    private func startNavigation() {
        guard !activeSteps.isEmpty else { return }
        onRequestLocation()
        isNavigating = true
        currentStepIndex = min(currentStepIndex, activeSteps.count - 1)
        cameraPosition = .userLocation(followsHeading: true, fallback: .automatic)
        let instruction = activeSteps[currentStepIndex].instructions
        if !instruction.isEmpty {
            voiceGuide.speak(instruction, muted: voiceMuted, force: true)
        }
    }

    private func stopNavigation() {
        isNavigating = false
        voiceGuide.stop()
    }

    private func clearRoute() {
        stopNavigation()
        routePolyline = nil
        routeDestinationCoordinate = nil
        routeSummary = nil
        routeStatus = nil
        activeSteps = []
        currentStepIndex = 0
    }

    private func handleLocationUpdateDuringNavigation() {
        guard isNavigating, let coord = userCoordinate else { return }
        cameraPosition = .userLocation(followsHeading: true, fallback: .automatic)

        if let dest = routeDestinationCoordinate {
            let remainingDestMeters = CLLocation(latitude: coord.latitude, longitude: coord.longitude)
                .distance(from: CLLocation(latitude: dest.latitude, longitude: dest.longitude))
            if remainingDestMeters < 35 {
                voiceGuide.speak("Dorazil jsi do cíle", muted: voiceMuted, force: true)
                stopNavigation()
                return
            }
        }

        guard activeSteps.indices.contains(currentStepIndex) else { return }
        let stepCoord = activeSteps[currentStepIndex].polyline.coordinate
        let dist = CLLocation(latitude: coord.latitude, longitude: coord.longitude)
            .distance(from: CLLocation(latitude: stepCoord.latitude, longitude: stepCoord.longitude))

        if dist < 35 {
            if currentStepIndex + 1 < activeSteps.count {
                currentStepIndex += 1
                let nextInstruction = activeSteps[currentStepIndex].instructions
                if !nextInstruction.isEmpty {
                    voiceGuide.speak(nextInstruction, muted: voiceMuted, force: true)
                }
            }
            return
        }

        // Pokud se uživatel vzdálil od aktuálního kroku i trasy, zkusit přepočet (max jednou za 12 s)
        if let polyline = routePolyline, !isPointNearPolyline(coord: coord, polyline: polyline, thresholdMeters: 120) {
            if let last = lastRerouteDate, Date.now.timeIntervalSince(last) < 12 {
                return
            }
            lastRerouteDate = .now
            routeStatus = "Přepočítávám trasu…"
            calculateAndShowRoute(autoStartNavigation: true)
        }
    }

    private func isPointNearPolyline(coord: CLLocationCoordinate2D, polyline: MKPolyline, thresholdMeters: Double) -> Bool {
        let userLoc = CLLocation(latitude: coord.latitude, longitude: coord.longitude)
        let count = polyline.pointCount
        guard count > 0 else { return true }
        let points = polyline.points()
        let step = max(count / 80, 1)
        var i = 0
        while i < count {
            let ptCoord = points[i].coordinate
            let d = userLoc.distance(from: CLLocation(latitude: ptCoord.latitude, longitude: ptCoord.longitude))
            if d <= thresholdMeters {
                return true
            }
            i += step
        }
        return false
    }

    private func calculateAndShowRoute(autoStartNavigation: Bool = false) {
        let trimmed = destinationQuery.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else {
            clearRoute()
            routeStatus = "Zadej cíl cesty"
            return
        }

        onRequestLocation()
        routePolyline = nil
        routeSummary = nil
        activeSteps = []
        currentStepIndex = 0
        if !autoStartNavigation {
            isNavigating = false
        }
        routeStatus = "Hledám trasu…"

        let searchRequest = MKLocalSearch.Request()
        searchRequest.naturalLanguageQuery = trimmed
        if let coord = userCoordinate {
            searchRequest.region = MKCoordinateRegion(
                center: coord,
                span: MKCoordinateSpan(latitudeDelta: 0.35, longitudeDelta: 0.35)
            )
        }

        MKLocalSearch(request: searchRequest).start { response, _ in
            guard let destinationItem = response?.mapItems.first else {
                routeDestinationCoordinate = nil
                routeStatus = "Cíl nenalezen"
                return
            }

            let sourceItem: MKMapItem
            if let coord = userCoordinate {
                sourceItem = MKMapItem(placemark: MKPlacemark(coordinate: coord))
            } else {
                sourceItem = MKMapItem.forCurrentLocation()
            }

            let directionsRequest = MKDirections.Request()
            directionsRequest.source = sourceItem
            directionsRequest.destination = destinationItem
            directionsRequest.transportType = .automobile

            MKDirections(request: directionsRequest).calculate { dirResponse, _ in
                guard let route = dirResponse?.routes.first else {
                    routeDestinationCoordinate = destinationItem.placemark.coordinate
                    routeStatus = "Trasa nenalezena, označen cíl"
                    return
                }

                routeDestinationCoordinate = destinationItem.placemark.coordinate
                routePolyline = route.polyline
                activeSteps = route.steps.filter { !$0.instructions.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty }
                currentStepIndex = 0
                routeStatus = nil

                let km = route.distance / 1000.0
                let mins = Int(round(route.expectedTravelTime / 60.0))
                routeSummary = String(format: "%.1f km • %d min", km, mins)

                if autoStartNavigation {
                    startNavigation()
                } else {
                    let rect = route.polyline.boundingMapRect
                    let paddedRect = rect.insetBy(dx: -rect.size.width * 0.18, dy: -rect.size.height * 0.18)
                    cameraPosition = .rect(paddedRect)
                }
            }
        }
    }

    private func formatDistance(meters: Double) -> String {
        if meters >= 1000 {
            return String(format: "%.1f km", meters / 1000.0)
        } else {
            let rounded = Int((meters / 10).rounded() * 10)
            return "\(max(rounded, 10)) m"
        }
    }

    private func stepSymbol(for instruction: String) -> String {
        let lower = instruction.lowercased()
        if lower.contains("vlevo") || lower.contains("left") {
            return "arrow.turn.up.left"
        } else if lower.contains("vpravo") || lower.contains("right") {
            return "arrow.turn.up.right"
        } else if lower.contains("cíl") || lower.contains("destination") || lower.contains("doraz") {
            return "flag.checkered"
        } else if lower.contains("kruhov") || lower.contains("roundabout") {
            return "arrow.triangle.2.circlepath"
        }
        return "arrow.up"
    }
}

private struct PlayerWorkspaceView: View {
    @EnvironmentObject private var spotify: Spotify
    let isLoading: Bool
    let progressMs: Double
    let splitEnabled: Bool
    let mapOnLeft: Bool
    let splitRatio: SplitRatioPreset
    let userCoordinate: CLLocationCoordinate2D?
    let locationStatusMessage: String?
    let onRequestLocation: () -> Void
    let onSeekCompleted: (Double) -> Void
    let onPlaybackAction: (String, String) async -> Void

    var body: some View {
        Group {
            if isLoading && spotify.playback?.item == nil {
                VStack(spacing: 10) {
                    ProgressView().tint(.white)
                    Text("Načítám přehrávání…")
                        .font(.subheadline)
                        .foregroundStyle(.white.opacity(0.65))
                }
            } else if splitEnabled {
                GeometryReader { proxy in
                    let spacing: CGFloat = 14
                    let usableWidth = max(proxy.size.width - 36 - spacing, 200)
                    let firstWidth = usableWidth * splitRatio.firstFraction
                    let secondWidth = max(usableWidth - firstWidth, 120)

                    HStack(spacing: spacing) {
                        if mapOnLeft {
                            CarNavigationMapPane(
                                userCoordinate: userCoordinate,
                                locationStatusMessage: locationStatusMessage,
                                onRequestLocation: onRequestLocation
                            )
                            .frame(width: firstWidth)
                            .clipped()

                            PlayerControlsPane(
                                progressMs: progressMs,
                                availableWidth: secondWidth,
                                compact: true,
                                onSeekCompleted: onSeekCompleted,
                                onPlaybackAction: onPlaybackAction
                            )
                            .frame(width: secondWidth)
                            .clipped()
                        } else {
                            PlayerControlsPane(
                                progressMs: progressMs,
                                availableWidth: firstWidth,
                                compact: true,
                                onSeekCompleted: onSeekCompleted,
                                onPlaybackAction: onPlaybackAction
                            )
                            .frame(width: firstWidth)
                            .clipped()

                            CarNavigationMapPane(
                                userCoordinate: userCoordinate,
                                locationStatusMessage: locationStatusMessage,
                                onRequestLocation: onRequestLocation
                            )
                            .frame(width: secondWidth)
                            .clipped()
                        }
                    }
                    .padding(.horizontal, 18)
                    .padding(.top, 56)
                    .padding(.bottom, 12)
                }
            } else {
                GeometryReader { proxy in
                    PlayerControlsPane(
                        progressMs: progressMs,
                        availableWidth: max(proxy.size.width - 48, 240),
                        compact: false,
                        onSeekCompleted: onSeekCompleted,
                        onPlaybackAction: onPlaybackAction
                    )
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
                    .padding(.horizontal, 24)
                }
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .safeAreaInset(edge: .bottom, spacing: 0) {
            if !spotify.message.isEmpty || spotify.needsSpotifyWake {
                HStack(spacing: 10) {
                    if !spotify.message.isEmpty {
                        Text(spotify.message)
                            .font(.caption)
                            .foregroundStyle(.white.opacity(0.75))
                            .lineLimit(1)
                    }
                    if spotify.needsSpotifyWake {
                        Button {
                            spotify.openSpotifyApp()
                        } label: {
                            Text("Otevřít Spotify")
                                .font(.caption.weight(.bold))
                                .foregroundStyle(.black)
                                .padding(.horizontal, 12)
                                .padding(.vertical, 5)
                                .background(Capsule().fill(Color.white))
                        }
                        .buttonStyle(.plain)
                    }
                }
                .padding(.bottom, 6)
            }
        }
    }
}

private struct PlayerControlsPane: View {
    @EnvironmentObject private var spotify: Spotify
    let progressMs: Double
    let availableWidth: CGFloat
    let compact: Bool
    let onSeekCompleted: (Double) -> Void
    let onPlaybackAction: (String, String) async -> Void

    @State private var optimisticPlaying: Bool?
    @State private var isDraggingProgress = false
    @State private var dragProgressMs: Double = 0
    @State private var optimisticShuffle: Bool?
    @State private var optimisticRepeatMode: String?

    private var effectivePlaying: Bool {
        optimisticPlaying ?? (spotify.playback?.is_playing == true)
    }

    private var durationMs: Double {
        Double(spotify.playback?.item?.duration_ms ?? 0)
    }

    private var activeProgressMs: Double {
        isDraggingProgress ? dragProgressMs : progressMs
    }

    private var progressFraction: Double {
        guard durationMs > 0 else { return 0 }
        return min(max(activeProgressMs / durationMs, 0), 1)
    }

    private var shuffleEnabled: Bool {
        optimisticShuffle ?? (spotify.playback?.shuffle_state == true)
    }

    private var repeatMode: String {
        optimisticRepeatMode ?? (spotify.playback?.repeat_state ?? "off")
    }

    var body: some View {
        let coverSize: CGFloat = compact ? min(max(availableWidth * 0.24, 68), 92) : 184
        let coverRadius: CGFloat = compact ? 18 : 32
        let titleSize: CGFloat = compact ? 19 : 28
        let artistSize: CGFloat = compact ? 13 : 17
        let navBtnSize: CGFloat = compact ? 52 : 64
        let playBtnSize: CGFloat = compact ? 64 : 78
        let modeBtnSize: CGFloat = compact ? 42 : 48

        HStack(alignment: .center, spacing: compact ? 12 : 28) {
            SquircleCoverView(
                url: spotify.playback?.item?.album?.images?.first?.url,
                size: coverSize,
                cornerRadius: coverRadius,
                fallbackSymbol: "music.note"
            )

            VStack(alignment: .leading, spacing: compact ? 8 : 14) {
                HStack(alignment: .top, spacing: 8) {
                    VStack(alignment: .leading, spacing: 2) {
                        Text(spotify.playback?.item?.name ?? "Nic nehraje")
                            .font(.system(size: titleSize, weight: .bold))
                            .foregroundStyle(.white)
                            .lineLimit(1)

                        Text(spotify.playback?.item?.artists?.map(\.name).joined(separator: ", ") ?? "Cruisify")
                            .font(.system(size: artistSize, weight: .medium))
                            .foregroundStyle(.white.opacity(0.65))
                            .lineLimit(1)
                    }

                    Spacer(minLength: 4)

                    HStack(spacing: 6) {
                        Button {
                            let nextState = !shuffleEnabled
                            optimisticShuffle = nextState
                            Task {
                                await spotify.send("shuffle?state=\(nextState ? "true" : "false")", "PUT")
                            }
                        } label: {
                            Image(systemName: "shuffle")
                                .font(.system(size: 14, weight: .semibold))
                                .foregroundStyle(shuffleEnabled ? SpotifyGreen.highlight : .white.opacity(0.75))
                                .frame(width: modeBtnSize, height: modeBtnSize)
                                .background(Circle().fill(shuffleEnabled ? SpotifyGreen.highlight.opacity(0.18) : Color.white.opacity(0.12)))
                        }
                        .buttonStyle(.plain)

                        Button {
                            let nextMode: String
                            switch repeatMode {
                            case "off": nextMode = "context"
                            case "context": nextMode = "track"
                            default: nextMode = "off"
                            }
                            optimisticRepeatMode = nextMode
                            Task {
                                await spotify.send("repeat?state=\(nextMode)", "PUT")
                            }
                        } label: {
                            Image(systemName: repeatMode == "track" ? "repeat.1" : "repeat")
                                .font(.system(size: 14, weight: .semibold))
                                .foregroundStyle(repeatMode == "off" ? .white.opacity(0.75) : SpotifyGreen.highlight)
                                .frame(width: modeBtnSize, height: modeBtnSize)
                                .background(Circle().fill(repeatMode == "off" ? Color.white.opacity(0.12) : SpotifyGreen.highlight.opacity(0.18)))
                        }
                        .buttonStyle(.plain)
                    }
                }

                VStack(spacing: 4) {
                    GeometryReader { proxy in
                        let width = max(proxy.size.width, 1)
                        ZStack(alignment: .leading) {
                            Capsule()
                                .fill(Color.white.opacity(0.22))
                                .frame(height: isDraggingProgress ? 6 : 4)

                            Capsule()
                                .fill(Color.white)
                                .frame(width: max(width * progressFraction, 0), height: isDraggingProgress ? 6 : 4)

                            Circle()
                                .fill(Color.white)
                                .frame(width: isDraggingProgress ? 14 : 10, height: isDraggingProgress ? 14 : 10)
                                .offset(
                                    x: max(
                                        min(
                                            width * progressFraction - (isDraggingProgress ? 7 : 5),
                                            width - (isDraggingProgress ? 14 : 10)
                                        ),
                                        0
                                    )
                                )
                        }
                        .frame(maxWidth: .infinity, maxHeight: .infinity)
                        .contentShape(Rectangle())
                        .gesture(
                            DragGesture(minimumDistance: 0)
                                .onChanged { value in
                                    guard durationMs > 0 else { return }
                                    let fraction = min(max(value.location.x / width, 0), 1)
                                    isDraggingProgress = true
                                    dragProgressMs = fraction * durationMs
                                }
                                .onEnded { value in
                                    guard durationMs > 0 else {
                                        isDraggingProgress = false
                                        return
                                    }
                                    let fraction = min(max(value.location.x / width, 0), 1)
                                    let targetMs = (fraction * durationMs).rounded()
                                    dragProgressMs = targetMs
                                    isDraggingProgress = false
                                    onSeekCompleted(targetMs)
                                    Task {
                                        await spotify.send("seek?position_ms=\(Int(targetMs))", "PUT")
                                    }
                                }
                        )
                    }
                    .frame(height: 22)

                    HStack {
                        Text(formatTime(ms: Int(activeProgressMs)))
                        Spacer()
                        Text(formatTime(ms: Int(durationMs)))
                    }
                    .font(.system(size: compact ? 11 : 14, weight: .medium).monospacedDigit())
                    .foregroundStyle(.white.opacity(0.62))
                }

                HStack(spacing: compact ? 14 : 22) {
                    Button {
                        Task { await onPlaybackAction("previous", "POST") }
                    } label: {
                        Image(systemName: "backward.fill")
                            .font(.system(size: compact ? 18 : 22, weight: .semibold))
                            .foregroundStyle(.white)
                            .frame(width: navBtnSize, height: navBtnSize)
                            .background(Circle().fill(Color.white.opacity(0.14)))
                    }
                    .buttonStyle(.plain)

                    Button {
                        let targetPlaying = !effectivePlaying
                        optimisticPlaying = targetPlaying
                        Task { await onPlaybackAction(targetPlaying ? "play" : "pause", "PUT") }
                    } label: {
                        Image(systemName: effectivePlaying ? "pause.fill" : "play.fill")
                            .font(.system(size: compact ? 22 : 27, weight: .bold))
                            .foregroundStyle(.black)
                            .frame(width: playBtnSize, height: playBtnSize)
                            .background(Circle().fill(Color.white))
                    }
                    .buttonStyle(.plain)

                    Button {
                        Task { await onPlaybackAction("next", "POST") }
                    } label: {
                        Image(systemName: "forward.fill")
                            .font(.system(size: compact ? 18 : 22, weight: .semibold))
                            .foregroundStyle(.white)
                            .frame(width: navBtnSize, height: navBtnSize)
                            .background(Circle().fill(Color.white.opacity(0.14)))
                    }
                    .buttonStyle(.plain)
                }
            }
            .frame(maxWidth: .infinity, alignment: .leading)
        }
        .onChange(of: spotify.playback?.is_playing) { _, newValue in
            if newValue == optimisticPlaying { optimisticPlaying = nil }
        }
        .onChange(of: spotify.playback?.shuffle_state) { _, newValue in
            if newValue == optimisticShuffle { optimisticShuffle = nil }
        }
        .onChange(of: spotify.playback?.repeat_state) { _, newValue in
            if newValue == optimisticRepeatMode { optimisticRepeatMode = nil }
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

    private var activeItemCoverURL: URL? {
        spotify.playback?.item?.album?.images?.first?.url
    }

    private var combinedItems: [LibraryEntry] {
        let all = spotify.playlists.map(LibraryEntry.playlist) + spotify.albums.map(LibraryEntry.album)
        let query = searchText.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        guard !query.isEmpty else { return all }
        return all.filter { $0.searchableText.contains(query) }
    }

    var body: some View {
        VStack(spacing: 10) {
            HStack(spacing: 10) {
                Image(systemName: "magnifyingglass")
                    .font(.system(size: 14, weight: .medium))
                    .foregroundStyle(.white.opacity(0.6))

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
            .padding(.horizontal, 14)
            .padding(.vertical, 10)
            .background(RoundedRectangle(cornerRadius: 16, style: .continuous).fill(Color.white.opacity(0.10)))

            ScrollView {
                LazyVStack(spacing: 8) {
                    ForEach(combinedItems) { item in
                        let isPlayingContext = activeItemCoverURL != nil && activeItemCoverURL == item.coverURL
                        Button {
                            onSelectEntry(item)
                        } label: {
                            HStack(spacing: 14) {
                                SquircleCoverView(
                                    url: item.coverURL,
                                    size: 54,
                                    cornerRadius: 14,
                                    fallbackSymbol: "music.note.list"
                                )

                                VStack(alignment: .leading, spacing: 2) {
                                    Text(item.title)
                                        .font(.body.weight(.semibold))
                                        .foregroundStyle(isPlayingContext ? SpotifyGreen.highlight : .white)
                                        .lineLimit(1)

                                    Text(item.subtitle)
                                        .font(.caption)
                                        .foregroundStyle(isPlayingContext ? SpotifyGreen.highlight.opacity(0.85) : .white.opacity(0.62))
                                        .lineLimit(1)
                                }

                                Spacer()

                                if isPlayingContext {
                                    Image(systemName: "speaker.wave.2.fill")
                                        .font(.caption.weight(.semibold))
                                        .foregroundStyle(SpotifyGreen.highlight)
                                }

                                Image(systemName: "chevron.right")
                                    .font(.caption.weight(.semibold))
                                    .foregroundStyle(.white.opacity(0.45))
                            }
                            .padding(.horizontal, 14)
                            .padding(.vertical, 9)
                            .background(RoundedRectangle(cornerRadius: 18, style: .continuous).fill(Color.white.opacity(0.08)))
                        }
                        .buttonStyle(.plain)
                    }
                }
            }
        }
        .padding(.horizontal, 20)
        .safeAreaInset(edge: .top, spacing: 0) {
            TopBarView(
                title: "Playlisty & Alba",
                showBack: true,
                onBack: onBack,
                trailingSystemImage: "arrow.clockwise",
                onTrailing: { Task { await spotify.loadLibrary() } }
            )
        }
    }
}

private struct EntryDetailView: View {
    @EnvironmentObject private var spotify: Spotify
    let entry: LibraryEntry
    let onBack: () -> Void

    @State private var tracks: [TrackItem] = []
    @State private var loading = true

    private func isCurrentTrack(_ track: TrackItem) -> Bool {
        guard let currentItem = spotify.playback?.item else { return false }
        let currentName = currentItem.name.trimmingCharacters(in: .whitespacesAndNewlines)
        let trackName = track.name.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !currentName.isEmpty, currentName == trackName else { return false }

        let trackArtists = track.artistSummary.trimmingCharacters(in: .whitespacesAndNewlines)
        let currentArtists = currentItem.artists?.map(\.name).joined(separator: ", ").trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        if !trackArtists.isEmpty && !currentArtists.isEmpty {
            return trackArtists == currentArtists
        }
        return true
    }

    var body: some View {
        VStack(spacing: 10) {
            HStack(spacing: 14) {
                SquircleCoverView(
                    url: entry.coverURL,
                    size: 62,
                    cornerRadius: 16,
                    fallbackSymbol: "music.note"
                )

                VStack(alignment: .leading, spacing: 3) {
                    Text(entry.title)
                        .font(.headline.weight(.bold))
                        .foregroundStyle(.white)
                        .lineLimit(1)

                    Text(entry.subtitle)
                        .font(.caption)
                        .foregroundStyle(.white.opacity(0.65))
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
                            .font(.subheadline.weight(.semibold))
                        Text("Shuffle")
                            .font(.subheadline.weight(.semibold))
                    }
                    .foregroundStyle(.black)
                    .padding(.horizontal, 16)
                    .padding(.vertical, 10)
                    .background(Capsule().fill(Color.white))
                }
                .buttonStyle(.plain)
            }
            .padding(12)
            .background(RoundedRectangle(cornerRadius: 20, style: .continuous).fill(Color.white.opacity(0.10)))

            if loading {
                Spacer()
                ProgressView().tint(.white)
                Text("Načítám skladby…")
                    .font(.caption)
                    .foregroundStyle(.white.opacity(0.60))
                Spacer()
            } else if tracks.isEmpty {
                Spacer()
                Text("Žádné skladby k zobrazení")
                    .font(.subheadline)
                    .foregroundStyle(.white.opacity(0.60))
                Spacer()
            } else {
                ScrollView {
                    LazyVStack(spacing: 6) {
                        ForEach(Array(tracks.enumerated()), id: \.element.id) { index, track in
                            let playingThisTrack = isCurrentTrack(track)
                            Button {
                                Task {
                                    await spotify.playContext(contextURI: entry.contextURI, trackIndex: index, shuffle: false)
                                }
                            } label: {
                                HStack(spacing: 12) {
                                    Text("\(index + 1)")
                                        .font(.caption.monospacedDigit())
                                        .foregroundStyle(playingThisTrack ? SpotifyGreen.highlight : .white.opacity(0.48))
                                        .frame(width: 24, alignment: .leading)

                                    VStack(alignment: .leading, spacing: 2) {
                                        Text(track.name)
                                            .font(.subheadline.weight(.semibold))
                                            .foregroundStyle(playingThisTrack ? SpotifyGreen.highlight : .white)
                                            .lineLimit(1)

                                        if !track.artistSummary.isEmpty {
                                            Text(track.artistSummary)
                                                .font(.caption2)
                                                .foregroundStyle(playingThisTrack ? SpotifyGreen.highlight.opacity(0.85) : .white.opacity(0.60))
                                                .lineLimit(1)
                                        }
                                    }

                                    Spacer()

                                    if let ms = track.duration_ms {
                                        Text(formatDuration(ms: ms))
                                            .font(.caption.monospacedDigit())
                                            .foregroundStyle(playingThisTrack ? SpotifyGreen.highlight : .white.opacity(0.55))
                                    }
                                }
                                .padding(.horizontal, 14)
                                .padding(.vertical, 10)
                                .background(RoundedRectangle(cornerRadius: 14, style: .continuous).fill(Color.white.opacity(0.07)))
                            }
                            .buttonStyle(.plain)
                        }
                    }
                }
            }
        }
        .padding(.horizontal, 20)
        .safeAreaInset(edge: .top, spacing: 0) {
            TopBarView(
                title: entry.title,
                showBack: true,
                onBack: onBack,
                trailingSystemImage: nil,
                onTrailing: nil
            )
        }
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
                    ProgressView().tint(.white.opacity(0.75))
                }
            }
        }
        .frame(width: size, height: size)
        .clipShape(RoundedRectangle(cornerRadius: cornerRadius, style: .continuous))
        .shadow(color: .black.opacity(0.35), radius: 16, x: 0, y: 8)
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
