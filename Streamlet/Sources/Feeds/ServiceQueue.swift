import Foundation
import StreamletFeeds
import WebKit

/// Puts tracks into the queue of the service's own player, in the open page.
/// The service then plays them like tracks that the user added there.
@MainActor
enum ServiceQueue {
    enum QueueError: LocalizedError {
        case unsupported(ServiceID)
        case noPage
        case page(String)

        var errorDescription: String? {
            switch self {
            case .unsupported(let service): return "Streamlet cannot add tracks to the \(service.name) queue yet."
            case .noPage: return "Open the service in the web player first."
            case .page(let message): return message
            }
        }
    }

    static func supports(_ service: ServiceID) -> Bool {
        true
    }

    /// The ids that the service needs for a search result, in playing order.
    static func trackIDs(for result: ResolverCache.Result, service: ServiceID, albums: AlbumSelection = .all) -> [String] {
        let id: (URL) -> String?
        switch service {
        case .deezer: id = DeezerAdapter.trackID
        case .spotify: id = SpotifyAdapter.trackURI
        case .youtubeMusic, .youtube: id = YouTubeMusicAdapter.videoID
        }
        switch result {
        case .track(let hit): return id(hit.url).map { [$0] } ?? []
        case .album(_, let tracks): return albums.tracks(of: tracks).compactMap { id($0.url) }
        case .notFound: return []
        }
    }

    /// The ids in the form that the service uses: Deezer song ids, Spotify track URIs,
    /// YouTube video ids. Others come from no page of Streamlet's and are dropped.
    static func validIDs(_ trackIDs: [String], service: ServiceID) -> [String] {
        switch service {
        case .deezer:
            return trackIDs.filter { !$0.isEmpty && $0.count <= 20 && $0.allSatisfy(\.isNumber) }
        case .spotify:
            return trackIDs.filter { $0.hasPrefix("spotify:track:") && $0.count <= 40 }
        case .youtubeMusic, .youtube:
            return trackIDs.filter { $0.count == 11 && $0.allSatisfy { $0.isASCII && ($0.isLetter || $0.isNumber || $0 == "-" || $0 == "_") } }
        }
    }

    /// Adds the tracks after the current track and the tracks added before.
    /// Returns the ids of the tracks that the service took.
    static func add(_ trackIDs: [String], service: ServiceID, in webView: WKWebView?) async throws -> Set<String> {
        let ids = validIDs(trackIDs, service: service)
        guard !ids.isEmpty else { return [] }
        let script: String
        switch service {
        case .deezer:
            script = deezerScript
        case .spotify:
            script = "if (!window.__streamletSpotify) return { error: 'Reload the Spotify page.' };" +
                "return await window.__streamletSpotify.addToQueue(ids);"
        case .youtubeMusic, .youtube:
            script = service == .youtube ? YouTubePage.queueScript : YouTubeMusicPage.queueScript
        }
        let result = try await run(script, service: service, ids: ids, in: webView)
        // Only ids that Streamlet asked for count.
        return Set((result["addedIDs"] as? [String] ?? []).filter(ids.contains))
    }

    /// The ids of the tracks in the queue of the service's player now. For Spotify only the
    /// tracks that the user queued, not the rest of the album or playlist that plays.
    static func contents(service: ServiceID, in webView: WKWebView?) async throws -> Set<String> {
        let script: String
        switch service {
        case .deezer: script = deezerContentsScript
        case .spotify:
            script = "if (!window.__streamletSpotify) return { error: 'Reload the Spotify page.' };" +
                "return await window.__streamletSpotify.queued();"
        case .youtubeMusic: script = YouTubeMusicPage.queueContentsScript
        case .youtube: script = YouTubePage.queueContentsScript
        }
        let result = try await run(script, service: service, ids: [], in: webView)
        return Set(validIDs((result["ids"] as? [String] ?? []).prefix(5000).map { $0 }, service: service))
    }

    private static func run(_ script: String, service: ServiceID, ids: [String], in webView: WKWebView?) async throws -> [String: Any] {
        guard let webView, let host = webView.url?.host, ServiceID.forHost(host) == service else {
            throw QueueError.noPage
        }
        let value = try await webView.callAsyncJavaScript(script, arguments: ["ids": ids], in: nil, contentWorld: .page)
        guard let result = value as? [String: Any] else { throw QueueError.page("\(service.name) did not answer.") }
        if let message = PlayerState.validText(result["error"]) { throw QueueError.page(message) }
        return result
    }

    private static let deezerContentsScript = #"""
    const player = window.dzPlayer;
    if (!player || typeof player.getTrackList !== 'function') {
        return { error: 'The Deezer player is not ready. Wait until the page has loaded.' };
    }
    return { ids: (player.getTrackList() || []).map(function(t) { return String(t && t.SNG_ID); }) };
    """#

    /// Opens the queue in the service's own player. The page must be on screen: a hidden
    /// page does not run its animations.
    static func show(service: ServiceID, in webView: WKWebView?) async throws {
        guard let webView, let host = webView.url?.host, ServiceID.forHost(host) == service else {
            throw QueueError.noPage
        }
        let script: String
        switch service {
        case .deezer: script = deezerShowScript
        case .spotify: script = spotifyShowScript
        case .youtubeMusic: script = YouTubeMusicPage.showQueueScript
        case .youtube: script = YouTubePage.showQueueScript
        }
        _ = try await webView.callAsyncJavaScript(waitUntilVisible + script, arguments: [:], in: nil, contentWorld: .page)
    }

    private static let waitUntilVisible = """
    for (let i = 0; i < 30 && document.hidden; i++) await new Promise(function(r) { setTimeout(r, 100); });
    await new Promise(function(r) { setTimeout(r, 150); });

    """

    /// The button toggles the panel. The panel is open when it is in the window.
    private static let deezerShowScript = #"""
    const button = document.querySelector('[data-testid="queue_list_button"]');
    const panel = document.querySelector('.player-queuelist');
    const open = panel && panel.getBoundingClientRect().top < window.innerHeight / 2;
    if (button && !open) button.click();
    """#

    /// The queue button shows the queue in the side bar. Without it, the queue page opens.
    private static let spotifyShowScript = #"""
    const button = document.querySelector('[data-testid="control-button-queue"]');
    if (button) {
        if (button.getAttribute('aria-pressed') !== 'true' && button.getAttribute('data-active') !== 'true') button.click();
    } else if (location.pathname !== '/queue') {
        history.pushState(null, '', '/queue');
        window.dispatchEvent(new PopStateEvent('popstate', { state: null }));
    }
    """#

    /// Deezer's web player has its queue in `window.dzPlayer`. `enqueueTracks` does the
    /// same as "Add to queue" in Deezer's menus. It needs the full track data, which the
    /// page's own gateway gives for the track ids.
    private static let deezerScript = #"""
    const player = window.dzPlayer;
    if (!player || typeof player.enqueueTracks !== 'function' || typeof player.getTrackList !== 'function') {
        return { error: 'The Deezer player is not ready. Wait until the page has loaded.' };
    }
    async function gateway(method, body, token) {
        const response = await fetch('/ajax/gw-light.php?method=' + method + '&input=3&api_version=1.0&api_token=' +
            encodeURIComponent(token), { method: 'POST', credentials: 'include', body: JSON.stringify(body) });
        if (!response.ok) throw new Error('Deezer answered with HTTP ' + response.status);
        return response.json();
    }
    try {
        const user = (await gateway('deezer.getUserData', {}, '')).results || {};
        if (!user.checkForm || !(Number(user.USER && user.USER.USER_ID) > 0)) {
            return { error: 'Sign in to Deezer first.' };
        }
        let tracks = [];
        for (let i = 0; i < ids.length; i += 100) {
            const answer = await gateway('song.getListData', { sng_ids: ids.slice(i, i + 100) }, user.checkForm);
            tracks = tracks.concat((answer.results && answer.results.data) || []);
        }
        if (!tracks.length) return { addedIDs: [] };
        // How often each id is in the queue: the ids whose count grows went in.
        const counts = function() {
            const list = (player.getTrackList() || []).map(function(t) { return String(t && t.SNG_ID); });
            return ids.map(function(id) { return list.filter(function(v) { return v === id; }).length; });
        };
        const addedIDs = function(before, after) { return ids.filter(function(id, i) { return after[i] > before[i]; }); };
        const before = counts();
        player.enqueueTracks(tracks, { TYPE: 'track_page', ID: String(tracks[0].SNG_ID), CONTEXT_ID: '' });
        let after = before;
        for (let i = 0; i < 20 && addedIDs(before, after).length < tracks.length; i++) {
            await new Promise(function(resolve) { setTimeout(resolve, 100); });
            after = counts();
        }
        const added = addedIDs(before, after);
        if (!added.length) {
            return { error: 'Deezer did not take the tracks. Play something in Deezer, then try again.' };
        }
        return { addedIDs: added };
    } catch (e) {
        return { error: String(e && e.message || e) };
    }
    """#
}
