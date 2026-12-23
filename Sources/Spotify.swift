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
    let is_playing: Bool?
    let progress_ms: Int?
    let shuffle_state: Bool?
    let repeat_state: String?
    let device: Device?
    let item: Item?
}

struct Playlist: Decodable {
    let name: String
    let uri: String
}

private struct PlaylistPage: Decodable {
    let items: [Playlist]
}

private struct DevicesResponse: Decodable {
    struct Device: Decodable { let id: String? }
    let devices: [Device]
}

@MainActor
final class Spotify: NSObject, ObservableObject, ASWebAuthenticationPresentationContextProviding {
    @Published var loggedIn = false
    @Published var playback: Playback?
    @Published var playlists: [Playlist] = []
    @Published var message = ""

    private let redirect = "cz.ondra.carplayer://callback"
    private var authSession: ASWebAuthenticationSession?
    private var verifier = ""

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

    override init() {
        super.init()
        loggedIn = token != nil || refreshTok != nil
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
            .init(name: "scope", value: "user-read-playback-state user-modify-playback-state playlist-read-private playlist-read-collaborative")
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
        loggedIn = false
    }

    func refresh() async {
        guard loggedIn else { return }
        do {
            let data = try await authedRequest(path: "v1/me/player", method: "GET")
            if data.isEmpty {
                playback = nil
            } else {
                playback = try JSONDecoder().decode(Playback.self, from: data)
            }
            message = ""
        } catch {
            if !loggedIn { return }
            message = error.localizedDescription
        }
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

    func send(_ action: String, _ method: String, context: String? = nil) async {
        guard loggedIn else { return }
        var body: Data?
        if let context {
            body = try? JSONSerialization.data(withJSONObject: ["context_uri": context])
        }

        do {
            _ = try await authedRequest(path: "v1/me/player/\(action)", method: method, body: body)
            message = ""
            try? await Task.sleep(for: .milliseconds(300))
            await refresh()
        } catch let apiError as APIError where apiError.statusCode == 404 {
            if let deviceID = await firstDeviceID() {
                do {
                    _ = try await authedRequest(
                        path: "v1/me/player/\(action)?device_id=\(deviceID)",
                        method: method,
                        body: body
                    )
                    message = ""
                    try? await Task.sleep(for: .milliseconds(300))
                    await refresh()
                    return
                } catch {
                    message = error.localizedDescription
                }
            } else {
                message = "Otevři Spotify na některém zařízení."
            }
        } catch {
            message = error.localizedDescription
        }
    }

    func setVolume(_ percent: Int) async {
        guard loggedIn else { return }
        let clamped = min(max(percent, 0), 100)
        do {
            _ = try await authedRequest(path: "v1/me/player/volume?volume_percent=\(clamped)", method: "PUT")
            message = ""
            try? await Task.sleep(for: .milliseconds(250))
            await refresh()
        } catch {
            message = error.localizedDescription
        }
    }

    func toggleShuffle() async {
        guard loggedIn else { return }
        let nextState = !(playback?.shuffle_state ?? false)
        do {
            _ = try await authedRequest(
                path: "v1/me/player/shuffle?state=\(nextState ? "true" : "false")",
                method: "PUT"
            )
            message = ""
            try? await Task.sleep(for: .milliseconds(300))
            await refresh()
        } catch {
            message = error.localizedDescription
        }
    }

    func cycleRepeat() async {
        guard loggedIn else { return }
        let current = playback?.repeat_state ?? "off"
        let nextMode: String
        switch current {
        case "off":
            nextMode = "context"
        case "context":
            nextMode = "track"
        default:
            nextMode = "off"
        }
        do {
            _ = try await authedRequest(path: "v1/me/player/repeat?state=\(nextMode)", method: "PUT")
            message = ""
            try? await Task.sleep(for: .milliseconds(300))
            await refresh()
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
