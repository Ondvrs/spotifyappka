import Foundation
import AuthenticationServices
import CryptoKit
import UIKit

struct Playback: Decodable {
    struct Item: Decodable {
        struct Album: Decodable {
            struct Image: Decodable { let url: URL }
            let images: [Image]?
        }
        struct Artist: Decodable { let name: String }
        let name: String
        let duration_ms: Int?
        let album: Album?
        let artists: [Artist]?
    }
    struct Device: Decodable {
        let id: String?
        let volume_percent: Int?
    }
    struct Context: Decodable {
        let uri: String?
    }
    let is_playing: Bool?
    let progress_ms: Int?
    let shuffle_state: Bool?
    let repeat_state: String?
    let device: Device?
    let context: Context?
    let item: Item?
}

struct CoverImage: Decodable {
    let url: URL
}

struct ArtistInfo: Decodable {
    let name: String
}

struct AlbumInfo: Decodable, Identifiable {
    let id: String?
    let name: String
    let uri: String
    let images: [CoverImage]?
    let artists: [ArtistInfo]?

    var identifier: String { id ?? uri }
    var coverURL: URL? { images?.first?.url }
    var artistSummary: String {
        artists?.map(\.name).joined(separator: ", ") ?? ""
    }
}

struct Playlist: Decodable, Identifiable {
    let id: String?
    let name: String
    let uri: String
    let images: [CoverImage]?

    var identifier: String { id ?? uri }
    var coverURL: URL? { images?.first?.url }

    var resolvedID: String? {
        if let id, !id.isEmpty { return id }
        let parts = uri.split(separator: ":")
        if parts.count >= 3, parts[1] == "playlist" {
            return String(parts[2])
        }
        return nil
    }
}

struct SavedAlbum: Decodable, Identifiable {
    let album: AlbumInfo
    var id: String { album.id ?? album.uri }
}

struct TrackItem: Decodable, Identifiable {
    let name: String
    let uri: String
    let duration_ms: Int?
    let artists: [ArtistInfo]?
    let album: AlbumInfo?

    var identifier: String { "\(uri)-\(name)" }
    var id: String { identifier }
    var artistSummary: String {
        artists?.map(\.name).joined(separator: ", ") ?? ""
    }
    var coverURL: URL? { album?.coverURL }
}

private struct RawTrackItem: Decodable {
    let name: String?
    let uri: String?
    let duration_ms: Int?
    let artists: [ArtistInfo]?
    let album: AlbumInfo?

    func toTrackItem() -> TrackItem? {
        guard let uri, !uri.isEmpty else { return nil }
        let cleanName = (name?.trimmingCharacters(in: .whitespacesAndNewlines)).flatMap { $0.isEmpty ? nil : $0 } ?? "Neznámá skladba"
        return TrackItem(name: cleanName, uri: uri, duration_ms: duration_ms, artists: artists, album: album)
    }
}

private struct PlaylistTrackEntry: Decodable {
    let track: TrackItem?

    private enum CodingKeys: String, CodingKey {
        case track, item
    }

    init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        if let rawTrack = try? container.decodeIfPresent(RawTrackItem.self, forKey: .track),
           let converted = rawTrack.toTrackItem() {
            self.track = converted
        } else if let rawItem = try? container.decodeIfPresent(RawTrackItem.self, forKey: .item),
                  let converted = rawItem.toTrackItem() {
            self.track = converted
        } else {
            self.track = nil
        }
    }
}

private struct PlaylistPage: Decodable { let items: [Playlist] }
private struct SavedAlbumPage: Decodable { let items: [SavedAlbum] }
private struct PlaylistTracksPage: Decodable { let items: [PlaylistTrackEntry] }
private struct AlbumTracksPage: Decodable { let items: [TrackItem] }
private struct DevicesResponse: Decodable {
    struct Device: Decodable { let id: String? }
    let devices: [Device]
}
private struct RecentlyPlayedResponse: Decodable {
    struct PlayHistory: Decodable {
        struct Track: Decodable { let uri: String }
        struct Context: Decodable { let uri: String }
        let track: Track
        let context: Context?
    }
    let items: [PlayHistory]
}

@MainActor
final class Spotify: NSObject, ObservableObject, ASWebAuthenticationPresentationContextProviding {
    @Published var loggedIn = false
    @Published var playback: Playback?
    @Published var playlists: [Playlist] = []
    @Published var albums: [AlbumInfo] = []
    @Published var message = ""
    @Published var needsSpotifyWake = false

    private let redirect = "cz.ondra.carplayer://callback"
    private var authSession: ASWebAuthenticationSession?
    private var verifier = ""
    private var didAutoLaunchSpotify = false

    private var token: String? {
        get { UserDefaults.standard.string(forKey: "sp_tok") }
        set { UserDefaults.standard.set(newValue, forKey: "sp_tok") }
    }

    private var refreshTok: String? {
        get { UserDefaults.standard.string(forKey: "sp_ref") }
        set { UserDefaults.standard.set(newValue, forKey: "sp_ref") }
    }

    private var client: String {
        get { UserDefaults.standard.string(forKey: "client") ?? "" }
        set { UserDefaults.standard.set(newValue, forKey: "client") }
    }

    var lastContextURI: String? {
        get { UserDefaults.standard.string(forKey: "cruisify.last_context_uri") }
        set { UserDefaults.standard.set(newValue, forKey: "cruisify.last_context_uri") }
    }

    override init() {
        super.init()
        loggedIn = token != nil || refreshTok != nil
    }

    func openSpotifyApp(onlyOnce: Bool = false) {
        if onlyOnce && didAutoLaunchSpotify { return }
        guard let url = URL(string: "spotify://"),
              UIApplication.shared.canOpenURL(url) else {
            return
        }
        didAutoLaunchSpotify = true
        UIApplication.shared.open(url, options: [:], completionHandler: nil)
    }

    func presentationAnchor(for session: ASWebAuthenticationSession) -> ASPresentationAnchor {
        UIApplication.shared.connectedScenes
            .compactMap { $0 as? UIWindowScene }
            .flatMap(\.windows)
            .first(where: \.isKeyWindow) ?? ASPresentationAnchor()
    }

    func login(clientID: String) {
        let trimmed = clientID.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else {
            message = "Zadej Spotify Client ID."
            return
        }
        client = trimmed
        message = ""
        verifier = Self.randomString(64)
        let challenge = Self.codeChallenge(verifier: verifier)

        var comps = URLComponents(string: "https://accounts.spotify.com/authorize")!
        comps.queryItems = [
            .init(name: "client_id", value: client),
            .init(name: "response_type", value: "code"),
            .init(name: "redirect_uri", value: redirect),
            .init(name: "code_challenge_method", value: "S256"),
            .init(name: "code_challenge", value: challenge),
            .init(name: "scope", value: "user-read-playback-state user-modify-playback-state user-read-recently-played playlist-read-private playlist-read-collaborative user-library-read")
        ]

        guard let authURL = comps.url else { return }
        let scheme = URL(string: redirect)!.scheme!

        let session = ASWebAuthenticationSession(url: authURL, callbackURLScheme: scheme) { [weak self] url, error in
            Task { @MainActor in
                guard let self else { return }
                if let error {
                    self.message = error.localizedDescription
                    return
                }
                guard let url,
                      let code = URLComponents(url: url, resolvingAgainstBaseURL: false)?
                        .queryItems?
                        .first(where: { $0.name == "code" })?
                        .value else {
                    self.message = "Nepodařilo se získat autorizační kód."
                    return
                }
                await self.exchangeCode(code)
            }
        }
        session.presentationContextProvider = self
        session.prefersEphemeralWebBrowserSession = false
        authSession = session
        session.start()
    }

    func logout() {
        token = nil
        refreshTok = nil
        playback = nil
        playlists = []
        albums = []
        loggedIn = false
        needsSpotifyWake = false
    }

    func refresh() async {
        guard loggedIn else { return }
        do {
            let data = try await authedRequest(path: "v1/me/player", method: "GET")
            if data.isEmpty {
                playback = nil
            } else {
                let decoded = try JSONDecoder().decode(Playback.self, from: data)
                playback = decoded
                if let ctx = decoded.context?.uri, !ctx.isEmpty {
                    lastContextURI = ctx
                }
                needsSpotifyWake = false
                message = ""
            }
        } catch let apiError as APIError where apiError.statusCode == 503 || apiError.statusCode == 504 {
            try? await Task.sleep(for: .milliseconds(450))
            if let retryData = try? await authedRequest(path: "v1/me/player", method: "GET"), !retryData.isEmpty {
                if let decoded = try? JSONDecoder().decode(Playback.self, from: retryData) {
                    playback = decoded
                    if let ctx = decoded.context?.uri, !ctx.isEmpty {
                        lastContextURI = ctx
                    }
                }
                needsSpotifyWake = false
                message = ""
            }
        } catch {
            if !loggedIn { return }
            message = error.localizedDescription
        }
    }

    func loadLibrary() async {
        guard loggedIn else { return }
        async let plTask: Void = loadPlaylists()
        async let alTask: Void = loadAlbums()
        _ = await (plTask, alTask)
    }

    func loadPlaylists() async {
        guard loggedIn else { return }
        do {
            let data = try await authedRequest(path: "v1/me/playlists?limit=50", method: "GET")
            let page = try JSONDecoder().decode(PlaylistPage.self, from: data)
            playlists = page.items
        } catch {
            message = error.localizedDescription
        }
    }

    func loadAlbums() async {
        guard loggedIn else { return }
        do {
            let data = try await authedRequest(path: "v1/me/albums?limit=50", method: "GET")
            let page = try JSONDecoder().decode(SavedAlbumPage.self, from: data)
            albums = page.items.map(\.album)
        } catch {
            message = error.localizedDescription
        }
    }

    func fetchPlaylistTracks(playlist: Playlist) async -> [TrackItem] {
        guard loggedIn, let id = playlist.resolvedID else { return [] }
        do {
            let data = try await authedRequest(path: "v1/playlists/\(id)/tracks?limit=100", method: "GET")
            let page = try JSONDecoder().decode(PlaylistTracksPage.self, from: data)
            return page.items.compactMap(\.track)
        } catch {
            message = error.localizedDescription
            return []
        }
    }

    func fetchAlbumTracks(album: AlbumInfo) async -> [TrackItem] {
        guard loggedIn, let id = album.id else { return [] }
        do {
            let data = try await authedRequest(path: "v1/albums/\(id)/tracks?limit=50", method: "GET")
            let page = try JSONDecoder().decode(AlbumTracksPage.self, from: data)
            return page.items.map { item in
                TrackItem(name: item.name, uri: item.uri, duration_ms: item.duration_ms, artists: item.artists, album: album)
            }
        } catch {
            message = error.localizedDescription
            return []
        }
    }

    func fetchLastPlayed() async -> (contextURI: String?, trackURI: String?) {
        guard loggedIn else { return (nil, nil) }
        guard let data = try? await authedRequest(path: "v1/me/player/recently-played?limit=1", method: "GET"),
              let res = try? JSONDecoder().decode(RecentlyPlayedResponse.self, from: data),
              let latest = res.items.first else {
            return (nil, nil)
        }
        return (latest.context?.uri, latest.track.uri)
    }

    func playLastTrackURI(_ uri: String) async {
        guard loggedIn else { return }
        let body = try? JSONSerialization.data(withJSONObject: ["uris": [uri]])
        do {
            _ = try await authedRequest(path: "v1/me/player/play", method: "PUT", body: body)
            needsSpotifyWake = false
            message = ""
            try? await Task.sleep(for: .milliseconds(300))
            await refresh()
        } catch let apiError as APIError where apiError.statusCode == 404 || apiError.statusCode == 503 || apiError.statusCode == 504 {
            try? await Task.sleep(for: .milliseconds(400))
            if let deviceID = await firstDeviceID() {
                if let _ = try? await authedRequest(path: "v1/me/player/play?device_id=\(deviceID)", method: "PUT", body: body) {
                    needsSpotifyWake = false
                    message = ""
                    try? await Task.sleep(for: .milliseconds(300))
                    await refresh()
                    return
                }
            }
            needsSpotifyWake = true
            message = "Spotify nereaguje (503/504/404) – probuď ho tlačítkem."
        } catch {
            message = error.localizedDescription
        }
    }

    func playContext(contextURI: String, trackIndex: Int? = nil, shuffle: Bool = false) async {
        guard loggedIn else { return }
        lastContextURI = contextURI
        var payload: [String: Any] = ["context_uri": contextURI]
        if let trackIndex {
            payload["offset"] = ["position": max(trackIndex, 0)]
        }
        let body = try? JSONSerialization.data(withJSONObject: payload)

        do {
            _ = try await authedRequest(path: "v1/me/player/shuffle?state=\(shuffle ? "true" : "false")", method: "PUT")
            _ = try await authedRequest(path: "v1/me/player/play", method: "PUT", body: body)
            needsSpotifyWake = false
            message = ""
            try? await Task.sleep(for: .milliseconds(300))
            await refresh()
        } catch let apiError as APIError where apiError.statusCode == 404 || apiError.statusCode == 503 || apiError.statusCode == 504 {
            try? await Task.sleep(for: .milliseconds(400))
            if let deviceID = await firstDeviceID() {
                do {
                    _ = try await authedRequest(path: "v1/me/player/shuffle?state=\(shuffle ? "true" : "false")&device_id=\(deviceID)", method: "PUT")
                    _ = try await authedRequest(path: "v1/me/player/play?device_id=\(deviceID)", method: "PUT", body: body)
                    needsSpotifyWake = false
                    message = ""
                    try? await Task.sleep(for: .milliseconds(300))
                    await refresh()
                    return
                } catch {
                    // Pokračuj na další pokus níže
                }
            }
            if let _ = try? await authedRequest(path: "v1/me/player/play", method: "PUT", body: body) {
                needsSpotifyWake = false
                message = ""
                try? await Task.sleep(for: .milliseconds(300))
                await refresh()
            } else {
                needsSpotifyWake = true
                message = "Spotify nereaguje (503/504/404) – probuď ho tlačítkem."
            }
        } catch {
            message = error.localizedDescription
        }
    }

    func send(_ action: String, _ method: String, context: String? = nil) async {
        guard loggedIn else { return }
        if let context, !context.isEmpty {
            lastContextURI = context
        }
        var body: Data?
        if let context {
            body = try? JSONSerialization.data(withJSONObject: ["context_uri": context])
        }

        do {
            _ = try await authedRequest(path: "v1/me/player/\(action)", method: method, body: body)
            needsSpotifyWake = false
            message = ""
            try? await Task.sleep(for: .milliseconds(300))
            await refresh()
        } catch let apiError as APIError where apiError.statusCode == 404 || apiError.statusCode == 503 || apiError.statusCode == 504 {
            try? await Task.sleep(for: .milliseconds(400))
            if let deviceID = await firstDeviceID() {
                let separator = action.contains("?") ? "&" : "?"
                if let _ = try? await authedRequest(path: "v1/me/player/\(action)\(separator)device_id=\(deviceID)", method: method, body: body) {
                    needsSpotifyWake = false
                    message = ""
                    try? await Task.sleep(for: .milliseconds(300))
                    await refresh()
                    return
                }
            }
            if let _ = try? await authedRequest(path: "v1/me/player/\(action)", method: method, body: body) {
                needsSpotifyWake = false
                message = ""
                try? await Task.sleep(for: .milliseconds(300))
                await refresh()
            } else {
                needsSpotifyWake = true
                message = "Spotify nereaguje (503/504/404) – probuď ho tlačítkem."
            }
        } catch {
            message = error.localizedDescription
        }
    }

    private func firstDeviceID() async -> String? {
        guard let data = try? await authedRequest(path: "v1/me/player/devices", method: "GET"),
              let res = try? JSONDecoder().decode(DevicesResponse.self, from: data) else {
            return nil
        }
        return res.devices.first(where: { $0.id != nil })?.id
    }

    private func exchangeCode(_ code: String) async {
        var req = URLRequest(url: URL(string: "https://accounts.spotify.com/api/token")!)
        req.httpMethod = "POST"
        req.setValue("application/x-www-form-urlencoded", forHTTPHeaderField: "Content-Type")
        req.httpBody = formBody([
            "grant_type": "authorization_code",
            "code": code,
            "redirect_uri": redirect,
            "client_id": client,
            "code_verifier": verifier
        ])

        do {
            let (data, resp) = try await URLSession.shared.data(for: req)
            guard let http = resp as? HTTPURLResponse, (200..<300).contains(http.statusCode) else {
                message = "Přihlášení selhalo."
                return
            }
            try applyTokenResponse(data)
            loggedIn = true
            message = ""
            await refresh()
            await loadLibrary()
        } catch {
            message = error.localizedDescription
        }
    }

    private func refreshTokenIfNeeded() async throws {
        guard let refreshTok else {
            logout()
            throw APIError(statusCode: 401, message: "Chybí refresh token.")
        }

        var req = URLRequest(url: URL(string: "https://accounts.spotify.com/api/token")!)
        req.httpMethod = "POST"
        req.setValue("application/x-www-form-urlencoded", forHTTPHeaderField: "Content-Type")
        req.httpBody = formBody([
            "grant_type": "refresh_token",
            "refresh_token": refreshTok,
            "client_id": client
        ])

        let (data, resp) = try await URLSession.shared.data(for: req)
        guard let http = resp as? HTTPURLResponse, (200..<300).contains(http.statusCode) else {
            logout()
            throw APIError(statusCode: 401, message: "Relace vypršela, přihlas se znovu.")
        }
        try applyTokenResponse(data)
    }

    private func applyTokenResponse(_ data: Data) throws {
        guard let json = try JSONSerialization.jsonObject(with: data) as? [String: Any],
              let access = json["access_token"] as? String else {
            throw APIError(statusCode: 500, message: "Neplatná odpověď token endpointu.")
        }
        token = access
        if let newRefresh = json["refresh_token"] as? String, !newRefresh.isEmpty {
            refreshTok = newRefresh
        }
    }

    private func authedRequest(path: String, method: String, body: Data? = nil) async throws -> Data {
        if token == nil {
            try await refreshTokenIfNeeded()
        }

        let first = try await perform(path: path, method: method, body: body)
        if first.status == 401 {
            try await refreshTokenIfNeeded()
            let second = try await perform(path: path, method: method, body: body)
            guard (200..<300).contains(second.status) else {
                throw APIError(statusCode: second.status, message: "Chyba Spotify API (\(second.status)).")
            }
            return second.data
        }

        guard (200..<300).contains(first.status) else {
            throw APIError(statusCode: first.status, message: "Chyba Spotify API (\(first.status)).")
        }
        return first.data
    }

    private func perform(path: String, method: String, body: Data?) async throws -> (data: Data, status: Int) {
        var req = URLRequest(url: URL(string: "https://api.spotify.com/\(path)")!)
        req.httpMethod = method
        if let token {
            req.setValue("Bearer \(token)", forHTTPHeaderField: "Authorization")
        }
        if let body {
            req.httpBody = body
            req.setValue("application/json", forHTTPHeaderField: "Content-Type")
        }

        let (data, resp) = try await URLSession.shared.data(for: req)
        let status = (resp as? HTTPURLResponse)?.statusCode ?? 500
        return (data, status)
    }

    private func formBody(_ params: [String: String]) -> Data? {
        var comps = URLComponents()
        comps.queryItems = params.map { URLQueryItem(name: $0.key, value: $0.value) }
        return comps.percentEncodedQuery?.data(using: .utf8)
    }

    private static func randomString(_ length: Int) -> String {
        let chars = Array("abcdefghijklmnopqrstuvwxyzABCDEFGHIJKLMNOPQRSTUVWXYZ0123456789-._~")
        return String((0..<length).map { _ in chars.randomElement()! })
    }

    private static func codeChallenge(verifier: String) -> String {
        let hash = SHA256.hash(data: Data(verifier.utf8))
        return Data(hash)
            .base64EncodedString()
            .replacingOccurrences(of: "+", with: "-")
            .replacingOccurrences(of: "/", with: "_")
            .replacingOccurrences(of: "=", with: "")
    }

    private struct APIError: LocalizedError {
        let statusCode: Int
        let message: String
        var errorDescription: String? { message }
    }
}
