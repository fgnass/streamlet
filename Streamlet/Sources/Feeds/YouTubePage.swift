import Foundation
import StreamletFeeds
import WebKit

/// youtube.com in the open page: the search of YouTube Music, and the queue of youtube.com.
enum YouTubePage {
    /// Opens the list of the queue: on a video page beside the video, else in the miniplayer.
    static let showQueueScript = #"""
    const panel = document.querySelector('ytd-watch-flexy ytd-playlist-panel-renderer#playlist');
    if (location.pathname === '/watch' && panel) {
        if (panel.hasAttribute('collapsed')) {
            const header = panel.querySelector('#header-contents, #header');
            if (header) header.click();
        }
    } else {
        const button = document.querySelector('ytd-miniplayer ytd-miniplayer-info-bar button[aria-expanded]');
        if (button && button.getAttribute('aria-expanded') !== 'true') button.click();
    }
    """#

    /// The video ids in the queue of the player
    static let queueContentsScript = #"""
    const player = document.getElementById('movie_player');
    const list = player && typeof player.getPlaylist === 'function' && player.getPlaylist();
    return { ids: Array.isArray(list) ? list.map(String) : [] };
    """#

    /// Adds videos at the end of the queue, like "Add to queue" in the menus of youtube.com.
    /// On a video page, the queue starts with the open video. On other pages, the first
    /// video plays in the miniplayer. The queue is in the page only.
    static let queueScript = #"""
    const app = document.querySelector('ytd-app');
    if (!app || typeof app.handleCommandWithCommandHandler !== 'function') {
        return { error: 'YouTube is not ready. Wait until the page has loaded.' };
    }
    // The player has the queue on all pages, also in the miniplayer.
    const queued = function() {
        const player = document.getElementById('movie_player');
        const list = player && typeof player.getPlaylist === 'function' && player.getPlaylist();
        return Array.isArray(list) ? list : [];
    };
    const counts = function() {
        const now = queued();
        return ids.map(function(id) { return now.filter(function(v) { return v === id; }).length; });
    };
    const addedIDs = function(before, after) { return ids.filter(function(id, i) { return after[i] > before[i]; }); };
    const before = counts();
    // The command of youtube.com's own "Add to queue" button, for all videos at once.
    app.handleCommandWithCommandHandler({ signalServiceEndpoint: { signal: 'CLIENT_SIGNAL', actions: [{ addToPlaylistCommand: {
        openMiniplayer: true, videoId: ids[0], videoIds: ids, listType: 'PLAYLIST_EDIT_LIST_TYPE_QUEUE',
        videoCommand: {
            commandMetadata: { webCommandMetadata: { url: '/watch?v=' + ids[0], webPageType: 'WEB_PAGE_TYPE_WATCH', rootVe: 3832 } },
            watchEndpoint: { videoId: ids[0] }
        },
        onCreateListCommand: {
            commandMetadata: { webCommandMetadata: { sendPost: true, apiUrl: '/youtubei/v1/playlist/create' } },
            createPlaylistServiceEndpoint: { videoIds: ids, params: 'CAQ%3D' }
        }
    } }] } }, app);
    let after = before;
    for (let i = 0; i < 50 && addedIDs(before, after).length < ids.length; i++) {
        await new Promise(function(resolve) { setTimeout(resolve, 100); });
        after = counts();
    }
    const added = addedIDs(before, after);
    if (!added.length) return { error: 'YouTube did not take the videos.' };
    return { addedIDs: added };
    """#

    /// Sends InnerTube requests to YouTube Music from the open youtube.com page. Both use
    /// the same Google sign-in, and YouTube Music lets youtube.com read its answers.
    final class Client: InnerTubeClient {
        /// The version of the YouTube Music web client that Streamlet says it is
        static let musicClientVersion = "1.20241127.01.00"

        private let webView: () -> WKWebView?

        init(webView: @escaping () -> WKWebView?) {
            self.webView = webView
        }

        func post(_ endpoint: String, body: String) async throws -> Data {
            guard ["search", "browse"].contains(endpoint) else { throw ServiceQueue.QueueError.page("Unknown request") }
            return try await run(endpoint, body: body)
        }

        @MainActor
        private func run(_ endpoint: String, body: String) async throws -> Data {
            guard let webView = webView(), let host = webView.url?.host, ServiceID.forHost(host) == .youtube else {
                throw ServiceQueue.QueueError.noPage
            }
            let value = try await webView.callAsyncJavaScript(#"""
                const config = window.ytcfg;
                const page = (config && typeof config.get === 'function' && config.get('INNERTUBE_CONTEXT')) || {};
                // Streamlet reads the answers in English: type words like "Album", "5.7K plays".
                const client = { clientName: 'WEB_REMIX', clientVersion: version, hl: 'en' };
                if (page.client && page.client.gl) client.gl = page.client.gl;
                const request = Object.assign({ context: { client: client } }, JSON.parse(body));
                const response = await fetch('https://music.youtube.com/youtubei/v1/' + endpoint + '?prettyPrint=false', {
                    method: 'POST', credentials: 'include',
                    headers: { 'content-type': 'application/json' },
                    body: JSON.stringify(request)
                });
                if (!response.ok) throw new Error('YouTube Music answered with HTTP ' + response.status);
                return await response.text();
                """#, arguments: ["endpoint": endpoint, "body": body, "version": Self.musicClientVersion],
                in: nil, contentWorld: .page)
            guard let text = value as? String, text.utf8.count <= 8_000_000 else {
                throw ServiceQueue.QueueError.page("YouTube Music did not answer.")
            }
            return Data(text.utf8)
        }
    }
}
