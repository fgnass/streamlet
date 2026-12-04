import Foundation
import StreamletFeeds
import WebKit

/// Adds tracks to a playlist named "Streamlet" in the user's account. The queue changes
/// when the user plays an album or a playlist: the playlist keeps the tracks. Streamlet makes the
/// playlist (private) when it is not there, and adds only tracks that are not in it yet.
@MainActor
enum ServicePlaylist {
    static let title = "Streamlet"

    static func supports(_ service: ServiceID) -> Bool {
        service == .deezer
    }

    /// The playlist that Streamlet used last time. When the user deletes or renames it, or
    /// makes it public, Streamlet looks for a private one with the title, and else makes a new one.
    private static func savedID(for service: ServiceID) -> String? {
        UserDefaults.standard.string(forKey: "streamletPlaylist." + service.rawValue)
    }

    private static func save(_ id: String, for service: ServiceID) {
        UserDefaults.standard.set(id, forKey: "streamletPlaylist." + service.rawValue)
    }

    /// Returns the ids of the tracks that are in the playlist now.
    @discardableResult
    static func add(_ trackIDs: [String], service: ServiceID, in webView: WKWebView?) async throws -> Set<String> {
        guard supports(service) else { throw ServiceQueue.QueueError.unsupported(service) }
        guard let webView, let host = webView.url?.host, ServiceID.forHost(host) == service else {
            throw ServiceQueue.QueueError.noPage
        }
        let ids = trackIDs.filter { !$0.isEmpty && $0.count <= 20 && $0.allSatisfy(\.isNumber) }
        guard !ids.isEmpty else { return [] }
        let value = try await webView.callAsyncJavaScript(
            deezerScript,
            arguments: ["ids": ids, "savedID": savedID(for: service) ?? "", "title": title],
            in: nil, contentWorld: .page)
        guard let result = value as? [String: Any] else { throw ServiceQueue.QueueError.page("\(service.name) did not answer.") }
        if let message = PlayerState.validText(result["error"]) { throw ServiceQueue.QueueError.page(message) }
        if let id = result["playlist"] as? String, !id.isEmpty, id.count <= 30 { save(id, for: service) }
        return Set((result["addedIDs"] as? [String] ?? []).filter(ids.contains))
    }

    /// True when Streamlet knows the playlist from an earlier add
    static func isKnown(for service: ServiceID) -> Bool {
        supports(service) && savedID(for: service) != nil
    }

    /// Opens the playlist in the web player, without a reload: the playback goes on.
    static func show(service: ServiceID, in webView: WKWebView?) async throws {
        guard let id = savedID(for: service), id.allSatisfy(\.isNumber) else { return }
        guard let webView, let host = webView.url?.host, ServiceID.forHost(host) == service else {
            throw ServiceQueue.QueueError.noPage
        }
        // Deezer's paths start with the language, for example /en/.
        _ = try await webView.callAsyncJavaScript(#"""
            const language = (location.pathname.match(/^\/[a-z]{2}(?=\/)/) || [''])[0];
            history.pushState({}, '', language + '/playlist/' + id);
            window.dispatchEvent(new PopStateEvent('popstate', { state: {} }));
            """#, arguments: ["id": id], in: nil, contentWorld: .page)
    }

    /// Deezer's own gateway, as its web player uses it: the user's playlists, a new
    /// playlist, its songs, and new songs at its end.
    private static let deezerScript = #"""
    async function gateway(method, body, token) {
        const response = await fetch('/ajax/gw-light.php?method=' + method + '&input=3&api_version=1.0&api_token=' +
            encodeURIComponent(token), { method: 'POST', credentials: 'include', body: JSON.stringify(body) });
        if (!response.ok) throw new Error('Deezer answered with HTTP ' + response.status);
        const answer = await response.json();
        const error = answer && answer.error && Object.values(answer.error)[0];
        if (error) throw new Error(String(error));
        return answer.results;
    }
    try {
        const user = (await gateway('deezer.getUserData', {}, '')) || {};
        const userID = String(user.USER && user.USER.USER_ID || '');
        if (!user.checkForm || !(Number(userID) > 0)) return { error: 'Sign in to Deezer first.' };
        const token = user.checkForm;

        // The playlist from last time, else one of the user's own with the title. Only a
        // private playlist with the title counts: status 1 is private on Deezer.
        const profile = await gateway('deezer.pageProfile', { USER_ID: userID, tab: 'playlists', nb: 2000 }, token);
        const own = ((profile && profile.TAB && profile.TAB.playlists && profile.TAB.playlists.data) || [])
            .filter(function(p) { return String(p.PARENT_USER_ID) === userID && p.TITLE === title && String(p.STATUS) === '1'; });
        let playlist = own.find(function(p) { return savedID && String(p.PLAYLIST_ID) === savedID; }) || own[0];
        let playlistID = playlist ? String(playlist.PLAYLIST_ID) : '';
        if (!playlistID) {
            playlistID = String(await gateway('playlist.create', {
                title: title, description: 'Tracks that Streamlet imported from web pages', status: 1, songs: []
            }, token));
        }

        // Deezer refuses a song that is in the playlist already, so those are left out.
        const present = new Set();
        for (let start = 0; start < 10000; start += 2000) {
            const page = await gateway('playlist.getSongs', { playlist_id: playlistID, start: start, nb: 2000 }, token);
            const data = (page && page.data) || [];
            data.forEach(function(s) { present.add(String(s.SNG_ID)); });
            if (data.length < 2000) break;
        }
        const missing = Array.from(new Set(ids)).filter(function(id) { return !present.has(id); });
        for (let i = 0; i < missing.length; i += 100) {
            await gateway('playlist.addSongs', {
                playlist_id: playlistID, songs: missing.slice(i, i + 100).map(function(id) { return [id, 0]; }), offset: -1
            }, token);
        }
        return { playlist: playlistID, addedIDs: Array.from(new Set(ids)) };
    } catch (e) {
        return { error: 'The Streamlet playlist: ' + String(e && e.message || e) };
    }
    """#
}
