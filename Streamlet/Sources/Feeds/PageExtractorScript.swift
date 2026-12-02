/// Reads raw track data from the pages that `PageRoute` knows. The app parses it
/// (`PageInterpreter`), so the script only collects text and stays small.
enum PageExtractorScript {
    static let source = #"""
(function() {
    // Collects raw track data from known pages. Parsing happens in the app,
    // so this script only reads the page and stays small.

    function text(el) {
        try { return el ? String(el.innerText || el.textContent || '').trim() : ''; } catch (e) { return ''; }
    }

    // Calls visit for each object in a tree that has the given key. The depth limit
    // keeps a strange page from blocking the script.
    function eachWithKey(root, key, visit) {
        const stack = [[root, 0]];
        let steps = 0;
        while (stack.length && steps++ < 500000) {
            const item = stack.pop();
            const node = item[0], depth = item[1];
            if (!node || typeof node !== 'object' || depth > 60) continue;
            if (Object.prototype.hasOwnProperty.call(node, key)) {
                try { visit(node[key]); } catch (e) {}
            }
            for (const k in node) {
                const v = node[k];
                if (v && typeof v === 'object') stack.push([v, depth + 1]);
            }
        }
    }

    // YouTube gives text as a string, as { simpleText }, as { content } or as { runs: [...] }.
    function ytText(v) {
        if (!v) return '';
        if (typeof v === 'string') return v;
        if (typeof v.simpleText === 'string') return v.simpleText;
        if (typeof v.content === 'string') return v.content;
        if (Array.isArray(v.runs)) return v.runs.map(function(r) { return r.text || ''; }).join('');
        return '';
    }

    const extractors = {
        // Blog lists of byte.fm (Tracks des Tages, Alben der Woche)
        bytefmPosts: function() {
            const posts = [];
            document.querySelectorAll('article').forEach(function(article) {
                const link = article.querySelector('.post-title a');
                if (!link) return;
                posts.push({
                    title: text(link),
                    teaser: text(article.querySelector('.post-content p')),
                    url: link.href
                });
            });
            return posts.length ? { bytefmPosts: posts } : null;
        },

        // Playlist of a byte.fm show: "Artist / <b>Title</b><br>Album / Label"
        bytefmPlaylist: function() {
            const rows = [];
            document.querySelectorAll('.show-playlist .show-playlist__song').forEach(function(cell) {
                rows.push({ text: text(cell), bold: text(cell.querySelector('b')) });
            });
            return rows.length ? { bytefmPlaylist: rows } : null;
        },

        // A YouTube video: description, chapters and the songs that YouTube recognized
        youtube: function() {
            const player = window.ytInitialPlayerResponse;
            const details = player && player.videoDetails;
            if (!details) return null;
            const data = window.ytInitialData;
            const chapters = [], seen = {};
            eachWithKey(data, 'chapterRenderer', function(c) {
                const start = Number(c.timeRangeStartMillis) / 1000;
                const title = ytText(c.title);
                if (!isFinite(start) || !title || seen[start]) return;
                seen[start] = true;
                chapters.push({ title: title, start: start });
            });
            chapters.sort(function(a, b) { return a.start - b.start; });
            const music = [], seenMusic = {};
            eachWithKey(data, 'videoAttributeViewModel', function(v) {
                const title = ytText(v.title), artist = ytText(v.subtitle);
                if (!title || !artist || seenMusic[title + '\n' + artist]) return;
                seenMusic[title + '\n' + artist] = true;
                music.push({ title: title, artist: artist });
            });
            return {
                youtube: {
                    videoID: String(details.videoId || ''),
                    title: String(details.title || ''),
                    author: String(details.author || ''),
                    description: String(details.shortDescription || ''),
                    chapters: chapters,
                    music: music
                }
            };
        },

        // The embed page of a Spotify playlist or album has the track list as JSON
        spotifyEmbed: function() {
            const el = document.getElementById('__NEXT_DATA__');
            if (!el) return null;
            let list = null;
            eachWithKey(JSON.parse(el.textContent), 'trackList', function(v) {
                if (!list && Array.isArray(v)) list = v;
            });
            if (!list || !list.length) return null;
            return {
                spotifyTracks: list.map(function(t) {
                    return { title: String(t.title || ''), artists: String(t.subtitle || ''), uri: String(t.uri || '') };
                })
            };
        }
    };

    window.__streamletExtract = function(name) {
        try {
            const extract = extractors[name];
            return extract ? extract() : null;
        } catch (e) {
            return null;
        }
    };
})();
"""#
}
