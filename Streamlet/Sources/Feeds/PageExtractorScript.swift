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

        // Any other page: its JSON-LD, and its content in reading order as lines of text
        // and links to players. The page gets a second after loading to build its content.
        generic: function() {
            // Some pages never finish loading (live streams, endless requests): then the
            // content counts after a few seconds.
            if (document.readyState === 'loading') return null;
            const now = Date.now();
            window.__streamletSeenAt = window.__streamletSeenAt || now;
            if (document.readyState === 'complete') window.__streamletReadyAt = window.__streamletReadyAt || now;
            const ready = window.__streamletReadyAt ? now - window.__streamletReadyAt >= 1000 : now - window.__streamletSeenAt >= 4000;
            if (!ready) return null;

            const structured = Array.from(document.querySelectorAll('script[type="application/ld+json"]'))
                .map(function(s) { return s.textContent || ''; })
                .filter(function(t) { return t.length < 1000000; }).slice(0, 20);

            // Blog posts are articles. Without them, the main part or the whole page counts.
            // Some pages have several main elements: then the whole page.
            const articles = Array.from(document.querySelectorAll('article'));
            const outer = articles.filter(function(a) { return !articles.some(function(o) { return o !== a && o.contains(a); }); });
            const mains = document.querySelectorAll('main');
            const page = mains.length === 1 ? mains[0] : document.body;
            // Articles count when they hold most of the text, not when they are small cards.
            const articleText = outer.reduce(function(sum, a) { return sum + text(a).length; }, 0);
            const roots = outer.length && articleText >= 0.5 * text(page).length ? outer : [page];

            const skip = /^(NAV|HEADER|FOOTER|ASIDE|SCRIPT|STYLE|NOSCRIPT|TEMPLATE|SVG|FORM|BUTTON|SELECT|TEXTAREA|DIALOG)$/;
            const blocks = /^(ADDRESS|ARTICLE|BLOCKQUOTE|DD|DETAILS|DIV|DL|DT|FIELDSET|FIGCAPTION|FIGURE|H1|H2|H3|H4|H5|H6|HR|LI|MAIN|OL|P|PRE|SECTION|SUMMARY|TABLE|TBODY|THEAD|TFOOT|TR|TD|TH|UL|IFRAME|CENTER)$/;
            const services = /^https?:\/\/([^\/]*\.)?(youtube\.com|youtube-nocookie\.com|youtu\.be|spotify\.com|deezer\.com|bandcamp\.com)\//;
            const parts = [];
            let budget = 20000;

            function addLines(textValue) {
                const lines = String(textValue || '').split('\n')
                    .map(function(l) { return l.replace(/\s+/g, ' ').trim(); })
                    .filter(function(l) { return l.length > 0 && l.length < 400; });
                if (!lines.length || budget <= 0) return;
                budget -= lines.length;
                parts.push({ lines: lines });
            }
            function addLink(href, title) {
                if (!href || parts.length > 5000) return;
                try { href = new URL(href, location.href).href; } catch (e) { return; }
                if (services.test(href)) parts.push({ link: href, title: String(title || '').trim().slice(0, 300) });
            }
            function iframeSource(el) {
                return el.getAttribute('src') || el.getAttribute('data-src') || el.getAttribute('data-lazy-src') || '';
            }
            function linksIn(el) {
                if (el.tagName === 'A') addLink(el.href, text(el));
                else if (el.tagName === 'IFRAME') addLink(iframeSource(el), el.title);
                el.querySelectorAll && el.querySelectorAll('a[href], iframe').forEach(function(x) {
                    if (x.tagName === 'A') addLink(x.href, text(x)); else addLink(iframeSource(x), x.title);
                });
            }
            function hidden(el) {
                return el.hidden || el.getAttribute('aria-hidden') === 'true' || el.getAttribute('role') === 'navigation';
            }
            // A table row with two named cells reads as "Artist – Title"; numbers stay in front.
            // Header rows and rows of a label and a value (fact boxes) are no tracks.
            function rowText(tr) {
                const all = Array.from(tr.cells);
                const heads = all.filter(function(c) { return c.tagName === 'TH'; }).length;
                if (heads === all.length || (heads === 1 && all.length === 2 && all[0].tagName === 'TH')) return '';
                const cells = all.map(text).filter(function(c) { return c; });
                const number = cells.length && /^#?\d{1,3}\.?$/.test(cells[0]) ? cells.shift().replace(/[#.]/g, '') + '. ' : '';
                const named = cells.filter(function(c) { return !/^[\d\s:.,#%+-]*$/.test(c); });
                return named.length >= 2 ? number + named[0] + ' - ' + named[1] : named.join(' ');
            }
            // Cards that name their parts in class names: "artist" and "album" or "title".
            const artistClass = /artist/i, titleClass = /album|release|record|title|track|song/i;
            function hasClass(el, re) {
                return String(el.getAttribute('class') || '').split(/\s+/).some(function(c) { return c && re.test(c); });
            }
            function shortLine(el) {
                const t = text(el);
                return t && t.length <= 150 && t.indexOf('\n') < 0 ? t : '';
            }
            const labeled = new Map(), partners = new Set();
            roots.forEach(function(root) {
                Array.from(root.querySelectorAll('[class*="artist" i]')).slice(0, 2000).forEach(function(el) {
                    if (labeled.size >= 500 || !hasClass(el, artistClass) || el.querySelector('[class*="artist" i]')) return;
                    const artist = shortLine(el);
                    if (!artist) return;
                    // The smallest box around the artist with one artist in it is the card.
                    let scope = el.parentElement;
                    for (let i = 0; i < 3 && scope; i++, scope = scope.parentElement) {
                        const named = Array.from(scope.querySelectorAll('[class]'));
                        if (named.filter(function(x) { return hasClass(x, artistClass) && !x.contains(el); }).length) return;
                        const partner = named.find(function(x) {
                            return !x.contains(el) && !el.contains(x) && !hasClass(x, artistClass) && hasClass(x, titleClass) &&
                                !partners.has(x) && shortLine(x);
                        });
                        if (partner) {
                            const kind = hasClass(partner, /album|release|record/i) ? 'album' : 'track';
                            labeled.set(el, { artist: artist, title: shortLine(partner), kind: kind });
                            partners.add(partner);
                            return;
                        }
                    }
                });
            });
            // One card alone can be anything.
            if (labeled.size < 2) { labeled.clear(); partners.clear(); }
            const labeledElements = Array.from(labeled.keys()).concat(Array.from(partners));
            function holdsCard(el) {
                return labeledElements.length > 0 && labeledElements.some(function(x) { return x !== el && el.contains(x); });
            }
            // The footer, header and menu of the whole site, also when they are plain elements:
            // a landmark role, or a class or id such as "GlobalFooter", "site-header" or "navbar".
            // A footer in a card ("MediaCard-footer") stays, and so does a plain "header": blog
            // posts often put their title in one.
            const landmarkRoles = /^(contentinfo|navigation|banner|complementary)$/i;
            const siteParts = /^((global|site|page|main|app|layout|top|bottom)?(footer|nav|navbar|navigation|menu)|(global|site|page|main|app|layout|top)header)$/;
            function siteChrome(el) {
                if (landmarkRoles.test(el.getAttribute('role') || '')) return true;
                const names = ((el.getAttribute('class') || '') + ' ' + (el.id || '')).split(/\s+/);
                return names.some(function(n) { return siteParts.test(n.toLowerCase().replace(/[-_]/g, '')); });
            }
            function walk(el, depth) {
                if (depth > 60 || budget <= 0 || skip.test(el.tagName) || hidden(el) || (depth > 0 && siteChrome(el))) return;
                if (labeled.has(el)) { parts.push(labeled.get(el)); return; }
                if (partners.has(el)) return;
                if (el.tagName === 'IFRAME') { linksIn(el); return; }
                if (el.tagName === 'TR') { addLines(rowText(el)); linksIn(el); return; }
                const hasBlocks = Array.from(el.children).some(function(c) { return blocks.test(c.tagName) || holdsCard(c) || labeled.has(c) || partners.has(c); });
                if (!hasBlocks) {
                    addLines(el.innerText);
                    linksIn(el);
                    return;
                }
                // Text and inline elements between blocks form lines of their own.
                let inline = '', inlineLinks = [];
                const flush = function() {
                    addLines(inline);
                    inlineLinks.forEach(linksIn);
                    inline = ''; inlineLinks = [];
                };
                el.childNodes.forEach(function(node) {
                    if (node.nodeType === Node.TEXT_NODE) { inline += node.textContent; return; }
                    if (node.nodeType !== Node.ELEMENT_NODE) return;
                    if (node.tagName === 'BR') { inline += '\n'; return; }
                    if (blocks.test(node.tagName) || labeled.has(node) || partners.has(node) || holdsCard(node)) {
                        flush(); walk(node, depth + 1); return;
                    }
                    if (skip.test(node.tagName) || hidden(node) || siteChrome(node)) return;
                    inline += node.innerText || '';
                    inlineLinks.push(node);
                });
                flush();
            }
            roots.forEach(function(root) { walk(root, 0); });
            return { generic: { structured: structured, parts: parts } };
        },

        // An NTS episode: the track list from NTS's own API, on the same site
        ntsEpisode: async function() {
            const match = location.pathname.match(/^\/shows\/([\w-]+)\/episodes\/([\w-]+)/);
            if (!match) return null;
            const response = await fetch('/api/v2/shows/' + match[1] + '/episodes/' + match[2] + '/tracklist', { credentials: 'omit' });
            if (!response.ok) return null;
            const answer = await response.json();
            const results = (answer && answer.results) || [];
            if (!results.length) return null;
            return {
                ntsTracks: results.slice(0, 500).map(function(t) {
                    const offset = Number(t.offset != null ? t.offset : t.offset_estimate);
                    return {
                        artist: String(t.artist || ''), title: String(t.title || ''),
                        offset: isFinite(offset) && t.offset != null ? offset : null,
                        deezerID: t.deezer_track_id != null ? String(t.deezer_track_id) : null
                    };
                })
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
