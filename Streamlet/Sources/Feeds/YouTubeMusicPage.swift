import Foundation
import StreamletFeeds
import WebKit

/// YouTube Music's web player in the open page: its API requests and its queue.
enum YouTubeMusicPage {
    /// Opens the player page, with "Up next" on its side. Without a track there is no page.
    static let showQueueScript = #"""
    const layout = document.querySelector('ytmusic-app-layout');
    const state = layout && layout.getAttribute('player-ui-state');
    if (!state || state === 'INACTIVE') return;
    if (state !== 'PLAYER_PAGE_OPEN') {
        const toggle = document.querySelector('ytmusic-player-bar .toggle-player-page-button');
        if (!toggle) return;
        toggle.click();
        await new Promise(function(r) { setTimeout(r, 600); });
    }
    const tab = document.querySelector('ytmusic-player-page tp-yt-paper-tab');
    if (tab && tab.getAttribute('aria-selected') !== 'true') tab.click();
    """#

    /// The video ids in the queue of the player
    static let queueContentsScript = #"""
    const app = document.querySelector('ytmusic-app');
    const queue = app && app.queue;
    if (!queue || !queue.store || typeof queue.store.getState !== 'function') {
        return { error: 'The YouTube Music player is not ready. Wait until the page has loaded.' };
    }
    return { ids: (queue.store.getState().queue.items || []).map(function(item) {
        const match = JSON.stringify(item).match(/"videoId":"([^"]+)"/);
        return match ? match[1] : null;
    }).filter(Boolean) };
    """#

    /// Adds videos at the end of the queue, like "Add to queue" in the player's menus. The
    /// player keeps its queue in the page only. With an empty queue, the first video starts
    /// to play, as with the player's own menu.
    static let queueScript = #"""
    const app = document.querySelector('ytmusic-app');
    const queue = app && app.queue;
    if (!queue || !queue.store || typeof queue.store.getState !== 'function') {
        return { error: 'The YouTube Music player is not ready. Wait until the page has loaded.' };
    }
    const queued = function() {
        return (queue.store.getState().queue.items || []).map(function(item) {
            const match = JSON.stringify(item).match(/"videoId":"([^"]+)"/);
            return match ? match[1] : null;
        });
    };
    const counts = function() {
        const now = queued();
        return ids.map(function(id) { return now.filter(function(v) { return v === id; }).length; });
    };
    const addedIDs = function(before, after) { return ids.filter(function(id, i) { return after[i] > before[i]; }); };
    // The menu items of the player do the work. One that nobody sees does it the same way.
    const item = document.createElement('ytmusic-menu-service-item-renderer');
    item.hidden = true;
    app.appendChild(item);
    try {
        const controller = item.inst || item;
        if (typeof controller.handleQueueAddEndpoint !== 'function') {
            return { error: 'Streamlet cannot add tracks to this version of YouTube Music.' };
        }
        const before = counts();
        const result = controller.handleQueueAddEndpoint({ queueAddEndpoint: {
            queueTargets: ids.map(function(id) { return { videoId: id, onEmptyQueue: { watchEndpoint: { videoId: id } } }; }),
            queueInsertPosition: 'INSERT_AT_END'
        } });
        if (result && typeof result.then === 'function') await result;
        let after = before;
        for (let i = 0; i < 50 && addedIDs(before, after).length < ids.length; i++) {
            await new Promise(function(resolve) { setTimeout(resolve, 100); });
            after = counts();
        }
        const added = addedIDs(before, after);
        if (!added.length) return { error: 'YouTube Music did not take the tracks.' };
        return { addedIDs: added };
    } finally {
        item.remove();
    }
    """#

    /// Sends InnerTube requests from the open YouTube Music page.
    final class Client: InnerTubeClient {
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
            guard let webView = webView(), webView.url?.host == "music.youtube.com" else {
                throw ServiceQueue.QueueError.noPage
            }
            let value = try await webView.callAsyncJavaScript(#"""
                const config = window.ytcfg;
                if (!config || typeof config.get !== 'function') throw new Error('YouTube Music is not ready.');
                // Streamlet reads the answers in English: type words like "Album", "5.7K plays".
                const context = JSON.parse(JSON.stringify(config.get('INNERTUBE_CONTEXT') || {}));
                context.client = Object.assign({}, context.client, { hl: 'en' });
                const request = Object.assign({ context: context }, JSON.parse(body));
                const response = await fetch('/youtubei/v1/' + endpoint + '?prettyPrint=false', {
                    method: 'POST', credentials: 'include',
                    headers: { 'content-type': 'application/json',
                               'x-youtube-client-name': String(config.get('INNERTUBE_CONTEXT_CLIENT_NAME')),
                               'x-youtube-client-version': String(config.get('INNERTUBE_CLIENT_VERSION')) },
                    body: JSON.stringify(request)
                });
                if (!response.ok) throw new Error('YouTube Music answered with HTTP ' + response.status);
                return await response.text();
                """#, arguments: ["endpoint": endpoint, "body": body], in: nil, contentWorld: .page)
            guard let text = value as? String, text.utf8.count <= 8_000_000 else {
                throw ServiceQueue.QueueError.page("YouTube Music did not answer.")
            }
            return Data(text.utf8)
        }
    }
}
