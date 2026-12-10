import Foundation
import StreamletFeeds
import WebKit

/// Spotify's web player in the open page: its search queries and its queue.
enum SpotifyPage {
    /// Runs at the start of every page in the service view, but acts only on open.spotify.com.
    /// It notes the headers of the player's own GraphQL requests, so Streamlet's queries
    /// look like the player's. Nothing leaves the page.
    static let script = #"""
    (function() {
        if (location.hostname !== 'open.spotify.com' || window.__streamletSpotify) return;
        const headers = {};
        const wanted = ['authorization', 'client-token', 'spotify-app-version', 'app-platform', 'accept-language'];
        const originalFetch = window.fetch;
        window.fetch = function(input, init) {
            try {
                const url = typeof input === 'string' ? input : (input && input.url) || '';
                if (url.indexOf('https://api-partner.spotify.com/') === 0) {
                    const h = (init && init.headers) || (input instanceof Request ? input.headers : null);
                    wanted.forEach(function(name) {
                        let value = null;
                        if (h instanceof Headers) value = h.get(name);
                        else if (h) value = h[name] || h[name.replace(/(^|-)([a-z])/g, function(m) { return m.toUpperCase(); })];
                        if (value) headers[name] = String(value);
                    });
                }
            } catch (e) {}
            return originalFetch.apply(this, arguments);
        };

        const hashes = {};

        // Finds the current hash of a query in the player's scripts.
        async function findHash(name) {
            const urls = performance.getEntriesByType('resource').map(function(e) { return e.name; })
                .concat(Array.from(document.scripts).map(function(s) { return s.src; }))
                .filter(function(u) { return /^https:\/\/[^/]*(spotifycdn\.com|spotify\.com)\/.*\.js(\?|$)/.test(u); });
            const pattern = new RegExp('"' + name + '","query","([0-9a-f]{64})"');
            for (const url of Array.from(new Set(urls))) {
                try {
                    const match = pattern.exec(await (await originalFetch(url)).text());
                    if (match) return match[1];
                } catch (e) {}
            }
            return null;
        }

        async function post(name, hash, variables) {
            const response = await originalFetch('https://api-partner.spotify.com/pathfinder/v2/query', {
                method: 'POST',
                headers: Object.assign({}, headers, { 'content-type': 'application/json;charset=UTF-8', accept: 'application/json' }),
                body: JSON.stringify({ variables: variables, operationName: name,
                                       extensions: { persistedQuery: { version: 1, sha256Hash: hash } } })
            });
            if (!response.ok) throw new Error('Spotify answered with HTTP ' + response.status);
            return response.json();
        }

        function playerAPI() {
            const root = document.querySelector('#main') || document.body;
            const holder = [root].concat(Array.from(document.querySelectorAll('body > div')))
                .find(function(el) { return Object.keys(el).some(function(k) { return k.indexOf('__reactContainer') === 0; }); });
            if (!holder) return null;
            const key = Object.keys(holder).find(function(k) { return k.indexOf('__reactContainer') === 0; });
            const stack = [holder[key]], seen = new Set();
            let steps = 0;
            while (stack.length && steps++ < 100000) {
                const fiber = stack.pop();
                if (!fiber || seen.has(fiber)) continue;
                seen.add(fiber);
                const api = fiber.memoizedProps && fiber.memoizedProps.playerAPI;
                if (api && typeof api.addToQueue === 'function' && typeof api.getQueue === 'function') return api;
                if (fiber.child) stack.push(fiber.child);
                if (fiber.sibling) stack.push(fiber.sibling);
            }
            return null;
        }

        let cachedAPI = null;

        // The player's own services (PlayerAPI, ...) are in a
        // registry that a React context gives to the components.
        let registry = null;
        function platformAPI(name) {
            if (!registry) {
                const root = document.querySelector('#main') || document.body;
                const holder = [root].concat(Array.from(document.querySelectorAll('body > div')))
                    .find(function(el) { return Object.keys(el).some(function(k) { return k.indexOf('__reactContainer') === 0; }); });
                if (!holder) return null;
                const key = Object.keys(holder).find(function(k) { return k.indexOf('__reactContainer') === 0; });
                const stack = [holder[key]], seen = new Set();
                let steps = 0;
                while (stack.length && steps++ < 300000 && !registry) {
                    const fiber = stack.pop();
                    if (!fiber || seen.has(fiber)) continue;
                    seen.add(fiber);
                    for (let c = fiber.dependencies && fiber.dependencies.firstContext; c; c = c.next) {
                        const value = c.memoizedValue;
                        if (value && typeof value.getRegistry === 'function') { registry = value.getRegistry(); break; }
                    }
                    if (fiber.child) stack.push(fiber.child);
                    if (fiber.sibling) stack.push(fiber.sibling);
                }
                if (!registry || !registry._map) { registry = null; return null; }
            }
            const symbol = Array.from(registry._map.keys()).find(function(k) { return String(k.description) === name; });
            return symbol ? registry.resolve(symbol) : null;
        }

        window.__streamletSpotify = {
            // True when the player sent its first query: Streamlet's queries can use its headers.
            isReady: function() { return !!headers.authorization; },

            // The URIs of the tracks that the user queued (not the rest of the album or playlist).
            queued: async function() {
                const player = platformAPI('PlayerAPI');
                if (!player || typeof player.getQueue !== 'function') return { error: 'Spotify is not ready. Wait until the page has loaded.' };
                const queue = await player.getQueue();
                return { ids: ((queue && queue.queued) || []).map(function(t) { return t && t.uri; }).filter(Boolean) };
            },

            // Removes the tracks that the user queued. The album or playlist that plays stays.
            clearQueue: async function() {
                const player = platformAPI('PlayerAPI');
                if (!player || typeof player.clearQueue !== 'function') return { error: 'Spotify is not ready. Wait until the page has loaded.' };
                await player.clearQueue();
                return {};
            },

            // Returns the JSON answer as text.
            query: async function(name, hash, variablesJSON) {
                if (!headers.authorization) throw new Error('Spotify is not ready. Wait until the page has loaded.');
                const variables = JSON.parse(variablesJSON);
                let answer = null;
                try {
                    answer = await post(name, hashes[name] || hash, variables);
                } catch (e) {
                    // Spotify refuses an unknown hash also with HTTP 400, 404 or 412.
                    if (!/HTTP 4(00|04|12)$/.test(String(e && e.message))) throw e;
                }
                const refused = !answer || (answer.errors && JSON.stringify(answer.errors).indexOf('PersistedQuery') >= 0);
                if (refused) {
                    const current = await findHash(name);
                    if (!current) throw new Error('Streamlet cannot ask this version of Spotify.');
                    hashes[name] = current;
                    answer = await post(name, current, variables);
                }
                return JSON.stringify(answer);
            },

            // Plays the tracks at once, like Spotify's own "Play next" and a skip: the first
            // plays now, the others come next. The tracks that the user queued stay after them.
            playNow: async function(uris) {
                const api = platformAPI('PlayerAPI') || cachedAPI || playerAPI();
                if (!api || typeof api.playAsNextInQueue !== 'function') return { error: 'The Spotify player is not ready. Wait until the page has loaded.' };
                const state = api.getState && api.getState();
                if (!state || !state.item) return { error: 'Spotify has no player state yet. Play something in Spotify, then try again.' };
                const wait = function(ms) { return new Promise(function(resolve) { setTimeout(resolve, ms); }); };
                // Without an active device the command goes nowhere: then this player takes over.
                const manager = api._queue && api._queue._queueManager;
                const client = manager && manager._connectClient;
                const harmony = api._harmony;
                if (client && !client._lastActiveDevice && harmony && typeof harmony._claimStateAndRun === 'function') {
                    await harmony._claimStateAndRun(function() { return null; });
                    for (let i = 0; i < 50 && !client._lastActiveDevice; i++) await wait(100);
                    if (!client._lastActiveDevice) return { error: 'Spotify has no active device. Play something in Spotify, then try again.' };
                    await wait(1000);
                }
                await api.playAsNextInQueue(uris.map(function(uri) { return { uri: uri }; }));
                // The player state shows the new track within a moment.
                for (let i = 0; i < 40; i++) {
                    const now = api.getState && api.getState();
                    if (now && now.item && now.item.uri === uris[0]) return {};
                    await wait(100);
                }
                return { error: 'Spotify did not start the tracks. Try again.' };
            },

            // Adds the tracks after the tracks that the user queued before.
            addToQueue: async function(uris) {
                cachedAPI = cachedAPI || playerAPI();
                const api = cachedAPI;
                if (!api) return { error: 'The Spotify player is not ready. Wait until the page has loaded.' };
                const state = api.getState && api.getState();
                if (!state || !state.item) return { error: 'Spotify has no player state yet. Play something in Spotify, then try again.' };
                // Without an active device, queue commands go nowhere. Then this player takes
                // over, paused, like Spotify's own "Add to queue" does. A device that plays
                // (for example a phone) keeps playing and gets the tracks.
                const manager = api._queue && api._queue._queueManager;
                const client = manager && manager._connectClient;
                const harmony = api._harmony;
                const wait = function(ms) { return new Promise(function(resolve) { setTimeout(resolve, ms); }); };
                if (client && !client._lastActiveDevice && harmony && typeof harmony._claimStateAndRun === 'function') {
                    await harmony._claimStateAndRun(function() { return null; });
                    for (let i = 0; i < 50 && !client._lastActiveDevice; i++) await wait(100);
                    if (!client._lastActiveDevice) return { error: 'Spotify has no active device. Play something in Spotify, then try again.' };
                    // The answer to the transfer replaces the player state. Tracks that are
                    // added before it arrives get lost.
                    await wait(2000);
                }
                // How often each of the URIs is queued in the player state now. getQueue()
                // can give an old state.
                const counts = async function() {
                    const state = manager && manager._currentPlayerState;
                    const queued = ((state && state.next_tracks) || []).filter(function(t) {
                        return t && t.metadata && t.metadata.is_queued === 'true';
                    });
                    return uris.map(function(uri) { return queued.filter(function(t) { return t.uri === uri; }).length; });
                };
                const addedIDs = function(before, after) {
                    return uris.filter(function(uri, i) { return after[i] > before[i]; });
                };
                const before = await counts();
                // The state shows at most 100 next tracks. In a longer queue the new tracks
                // can be out of sight: then they go once, without a check.
                const state2 = manager && manager._currentPlayerState;
                const queuedBefore = ((state2 && state2.next_tracks) || []).filter(function(t) {
                    return t && t.metadata && t.metadata.is_queued === 'true';
                }).length;
                if (!manager || queuedBefore + uris.length >= 100) {
                    await api.addToQueue(uris.map(function(uri) { return { uri: uri }; }));
                    return { addedIDs: uris };
                }
                let added = [];
                for (let attempt = 0; attempt < 2 && added.length < uris.length; attempt++) {
                    // Only the tracks that did not arrive go again.
                    const now = await counts();
                    const missing = uris.filter(function(uri, i) { return now[i] <= before[i]; });
                    await api.addToQueue(missing.map(function(uri) { return { uri: uri }; }));
                    let after = now;
                    for (let i = 0; i < 30 && addedIDs(before, after).length < uris.length; i++) {
                        await wait(100);
                        after = await counts();
                    }
                    // The player shows new tracks at once. Spotify's answer can take them away again.
                    await wait(1500);
                    added = addedIDs(before, await counts());
                }
                if (!added.length) return { error: 'Spotify did not take the tracks.' };
                return { addedIDs: added };
            }
        };
    })();
    """#

    /// Runs the player's queries in the open Spotify page.
    final class Client: GraphQLClient {
        private let webView: () -> WKWebView?

        init(webView: @escaping () -> WKWebView?) {
            self.webView = webView
        }

        func query(_ operation: SpotifyAdapter.Operation, variables: String) async throws -> Data {
            try await run(operation.name, hash: operation.hash, variables: variables)
        }

        @MainActor
        private func run(_ name: String, hash: String, variables: String) async throws -> Data {
            guard let webView = webView(), webView.url?.host == "open.spotify.com" else {
                throw ServiceQueue.QueueError.noPage
            }
            let value = try await webView.callAsyncJavaScript(
                "if (!window.__streamletSpotify) throw new Error('Reload the Spotify page.');" +
                "return await window.__streamletSpotify.query(name, hash, variables);",
                arguments: ["name": name, "hash": hash, "variables": variables], in: nil, contentWorld: .page)
            guard let text = value as? String, text.utf8.count <= 4_000_000 else {
                throw ServiceQueue.QueueError.page("Spotify did not answer.")
            }
            return Data(text.utf8)
        }
    }
}
