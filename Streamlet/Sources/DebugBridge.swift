#if STREAMLET_BRIDGE
import AppKit
import Network
import StreamletFeeds
import WebKit

/// Lets a development tool look into the service page and act on it, for example
/// to find the selectors of a new service. Only in builds with STREAMLET_BRIDGE=1
/// (see build.sh), never in a release.
///
/// HTTP on 127.0.0.1:47823. Every request needs the header `X-Token` with the token
/// from `~/Library/Application Support/Streamlet/debug-bridge.json`.
///
///   GET  /state                 track, playing state and URL of the page
///   GET  /frames                the frames that the page scripts reported
///   POST /eval?frame=<key>      body: the body of an async JS function. `return` gives the result.
///                               frame: main (default), or a part of a frame URL from /frames
///   GET  /screenshot            PNG of the page
///   POST /navigate              body: URL. Loads the page (playback stops).
///   POST /click?x=<x>&y=<y>     a real mouse click, in points from the top left of the page
///   POST /import?send=1         body: URL of a page. Reads its tracks; with send, they go to the queue
///   POST /service               body: URL of a service. Opens it in the web player
///   GET  /feeds                 the list of imported tracks and their state
///   POST /show                  Shows the queue in the player
///   POST /clear-queue           Empties the queue, like "Clear Queue" without the question
///   POST /open                  body: URL of a track or an album. Opens it in the player
///   POST /concerts              body: a city, or empty. Opens the concerts window
///   GET  /concerts              the city, the number of concerts and the concerts of the artist that plays now
@MainActor
final class DebugBridge {
    static let shared = DebugBridge()
    static let port: NWEndpoint.Port = 47823

    private weak var app: AppDelegate?
    private var listener: NWListener?
    private let token = UUID().uuidString
    /// The last frame info per frame URL.
    private var frames: [String: WKFrameInfo] = [:]

    private var webView: WKWebView? { app?.webViewController?.webView }

    func start(_ app: AppDelegate) {
        self.app = app
        let parameters = NWParameters.tcp
        parameters.requiredLocalEndpoint = .hostPort(host: .ipv4(.loopback), port: Self.port)
        parameters.allowLocalEndpointReuse = true
        do {
            let listener = try NWListener(using: parameters)
            listener.newConnectionHandler = { connection in
                Task { @MainActor in DebugBridge.shared.accept(connection) }
            }
            listener.start(queue: .main)
            self.listener = listener
            try writeInfo()
            print("Streamlet: debug bridge on 127.0.0.1:\(Self.port)")
        } catch {
            print("Streamlet: debug bridge failed: \(error)")
        }
    }

    func noteFrame(_ frame: WKFrameInfo) {
        let url = frame.request.url?.absoluteString ?? ""
        frames[frame.isMainFrame ? "main" : url] = frame
    }

    private func writeInfo() throws {
        let folder = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
            .appendingPathComponent("Streamlet", isDirectory: true)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        let file = folder.appendingPathComponent("debug-bridge.json")
        let info = ["url": "http://127.0.0.1:\(Self.port)", "token": token]
        try JSONSerialization.data(withJSONObject: info).write(to: file, options: .atomic)
        try FileManager.default.setAttributes([.posixPermissions: 0o600], ofItemAtPath: file.path)
    }

    // MARK: HTTP

    private struct Request {
        var method: String
        var path: String
        var query: [String: String]
        var headers: [String: String]
        var body: Data
    }

    private struct Response {
        var status = 200
        var type = "application/json"
        var body = Data()

        static func json(_ value: Any, status: Int = 200) -> Response {
            let object: Any = JSONSerialization.isValidJSONObject(value) ? value : ["result": value]
            let data = (try? JSONSerialization.data(withJSONObject: object, options: [.prettyPrinted, .sortedKeys]))
                ?? Data("{\"result\":\"\(value)\"}".utf8)
            return Response(status: status, body: data)
        }

        static func error(_ message: String, status: Int = 400) -> Response {
            json(["error": message], status: status)
        }
    }

    private static let maxRequest = 4_000_000

    private func accept(_ connection: NWConnection) {
        connection.start(queue: .main)
        receive(on: connection, buffer: Data())
    }

    private func receive(on connection: NWConnection, buffer: Data) {
        connection.receive(minimumIncompleteLength: 1, maximumLength: 65536) { data, _, isComplete, error in
            Task { @MainActor in
                var buffer = buffer
                if let data { buffer.append(data) }
                if let request = Self.parse(buffer) {
                    let response = await self.handle(request)
                    self.send(response, on: connection)
                } else if error != nil || isComplete || buffer.count > Self.maxRequest {
                    connection.cancel()
                } else {
                    self.receive(on: connection, buffer: buffer)
                }
            }
        }
    }

    /// The request when it is complete, otherwise nil.
    private static func parse(_ data: Data) -> Request? {
        guard let end = data.range(of: Data("\r\n\r\n".utf8)),
              let head = String(data: data[..<end.lowerBound], encoding: .utf8) else { return nil }
        var lines = head.components(separatedBy: "\r\n")
        let start = lines.removeFirst().split(separator: " ")
        guard start.count >= 2 else { return nil }
        var headers: [String: String] = [:]
        for line in lines {
            guard let colon = line.firstIndex(of: ":") else { continue }
            headers[line[..<colon].lowercased()] = line[line.index(after: colon)...].trimmingCharacters(in: .whitespaces)
        }
        let length = Int(headers["content-length"] ?? "") ?? 0
        let body = data[end.upperBound...]
        guard body.count >= length else { return nil }
        let components = URLComponents(string: String(start[1]))
        var query: [String: String] = [:]
        components?.queryItems?.forEach { query[$0.name] = $0.value ?? "" }
        return Request(method: String(start[0]), path: components?.path ?? "/", query: query,
                       headers: headers, body: Data(body.prefix(length)))
    }

    private func send(_ response: Response, on connection: NWConnection) {
        var head = "HTTP/1.1 \(response.status) OK\r\n"
        head += "Content-Type: \(response.type)\r\nContent-Length: \(response.body.count)\r\nConnection: close\r\n\r\n"
        connection.send(content: Data(head.utf8) + response.body, completion: .contentProcessed { _ in
            connection.cancel()
        })
    }

    private func handle(_ request: Request) async -> Response {
        guard request.headers["x-token"] == token else { return .error("wrong token", status: 403) }
        switch (request.method, request.path) {
        case ("GET", "/state"): return state()
        case ("GET", "/frames"): return .json(frames.keys.sorted())
        case ("POST", "/eval"): return await eval(String(decoding: request.body, as: UTF8.self), frame: request.query["frame"])
        case ("GET", "/screenshot"): return await screenshot()
        case ("POST", "/navigate"): return navigate(String(decoding: request.body, as: UTF8.self))
        case ("POST", "/click"): return click(request.query)
        case ("POST", "/import"):
            return await importTracks(String(decoding: request.body, as: UTF8.self), send: request.query["send"] != nil)
        case ("GET", "/feeds"): return feeds()
        case ("POST", "/service"): return openService(String(decoding: request.body, as: UTF8.self))
        case ("GET", "/menubar"): return menuBar()
        case ("GET", "/logins"): return .json(await ServiceLogin.signedIn().map(\.rawValue).sorted())
        case ("GET", "/sources"): return sourcesState()
        case ("POST", "/source"): return addSource(String(decoding: request.body, as: UTF8.self))
        case ("POST", "/chooser"): return showChooser()
        case ("POST", "/queue"): return openQueue(String(decoding: request.body, as: UTF8.self))
        case ("POST", "/concerts"):
            let city = String(decoding: request.body, as: UTF8.self).trimmingCharacters(in: .whitespacesAndNewlines)
            if !city.isEmpty { ConcertStore.shared.city = city }
            app?.openConcerts()
            return concertsState()
        case ("GET", "/concerts"): return concertsState()
        case ("POST", "/concerts/refresh"):
            ConcertStore.shared.refresh()
            return concertsState()
        case ("POST", "/concerts/sources/show"):
            ConcertStore.shared.showsSources = String(decoding: request.body, as: UTF8.self) != "hide"
            return .json(["ok": true])
        case ("POST", "/concerts/sources"):
            // body: "address|city"
            let parts = String(decoding: request.body, as: UTF8.self).split(separator: "|", omittingEmptySubsequences: false).map(String.init)
            guard parts.count == 2 else { return .error("need address|city") }
            if let error = ConcertStore.shared.addSource(parts[0], city: parts[1]) { return .error(error) }
            return concertsState()
        case ("POST", "/concerts/play"):
            // body: a part of the name of a concert in the city
            let name = String(decoding: request.body, as: UTF8.self).trimmingCharacters(in: .whitespacesAndNewlines)
            guard let concert = ConcertStore.shared.visibleInCity.first(where: { $0.name.localizedCaseInsensitiveContains(name) }) else {
                return .error("no such concert")
            }
            let start = Date()
            if request.query["all"] != nil {
                ConcertStore.shared.play(ConcertStore.shared.ranked, perArtist: 2, request: "all")
            } else {
                ConcertStore.shared.play([concert], perArtist: 5, request: concert.id)
            }
            // Until the tracks started, or at most 30 seconds
            if request.query["nowait"] == nil {
                while ConcertStore.shared.startingPlay != nil, Date().timeIntervalSince(start) < 30 {
                    try? await Task.sleep(nanoseconds: 100_000_000)
                }
            }
            return .json(["concert": request.query["all"] != nil ? "all" : concert.name,
                          "seconds": Date().timeIntervalSince(start),
                          "error": ConcertStore.shared.playError ?? NSNull()] as [String: Any])
        case ("POST", "/show"):
            // Like "Show Queue" in the service menu of the import window
            FeedStore.shared.showQueue()
            return .json(["ok": true])
        case ("POST", "/clear-queue"):
            // Like "Clear Queue" in the service menu, without the question
            FeedStore.shared.clearQueue()
            return .json(["ok": true])
        case ("POST", "/open"):
            // body: a URL of a track or an album in the open service, like "Open Track"
            guard let url = URL(string: String(decoding: request.body, as: UTF8.self).trimmingCharacters(in: .whitespacesAndNewlines)),
                  let service = FeedStore.shared.service else { return .error("need a URL and an open service") }
            try? await ServiceQueue.open(url, service: service, in: FeedStore.shared.serviceWebView?())
            return .json(["ok": true])
        default: return .error("unknown request", status: 404)
        }
    }

    // MARK: Concerts

    private func concertsState() -> Response {
        let store = ConcertStore.shared
        return .json([
            "city": store.city ?? NSNull(),
            "concerts": store.concerts.count,
            "inCity": store.upcomingInCity.count,
            "activity": store.activity.map { "\($0)" } ?? NSNull(),
            "tasteArtists": store.taste?.artists.count ?? NSNull(),
            "tasteNamed": store.taste?.named?.count ?? NSNull(),
            "hidden": store.upcomingInCity.filter { store.hidden.contains($0.id) }.map(\.name),
            "genres": Dictionary(store.genres.values.map { ($0, 1) }, uniquingKeysWith: +),
            "matches": store.upcomingInCity.compactMap { concert in
                store.matches[concert.id].map { "\(concert.day) \(concert.name): \($0)" }
            },
            "error": store.error ?? NSNull(),
            "playing": store.playingConcerts.map { "\($0.day) \($0.name) · \($0.venue)" },
            "sources": store.sources.map { source in
                let reading = store.readings[source.id]
                return "\(source.name) (\(source.city)) on: \(source.isEnabled) concerts: \(reading?.concerts.count ?? 0) method: \(reading?.method ?? "-") cut: \(reading?.isCut ?? false) error: \(reading?.error ?? "-")"
            },
        ] as [String: Any])
    }

    // MARK: Feeds

    private func importTracks(_ text: String, send: Bool) async -> Response {
        guard let url = URL(string: text.trimmingCharacters(in: .whitespacesAndNewlines)) else { return .error("need a URL") }
        do {
            let result = try await PageLoader().load(url)
            let names = result.candidates.map(\.item.displayName)
            guard send else { return .json(["read": names]) }
            let added = FeedStore.shared.add(result.candidates, from: Origin(pageURL: url, pageTitle: result.pageTitle))
            return .json(["read": names, "added": added.count])
        } catch {
            return .error(error.localizedDescription)
        }
    }

    private func openService(_ text: String) -> Response {
        guard let url = URL(string: text.trimmingCharacters(in: .whitespacesAndNewlines)), url.scheme == "https",
              let player = app?.playerState else { return .error("need an https URL") }
        player.connectToService(url: url.absoluteString)
        return .json(["ok": true])
    }

    private func sourcesState() -> Response {
        let store = SourceStore.shared
        return .json(store.sources.map { source -> [String: Any] in
            ["id": source.id.uuidString, "url": source.url.absoluteString, "title": source.title ?? "",
             "items": source.items.count, "new": source.newItems.count,
             "loading": store.loadingID == source.id, "error": store.errors[source.id] ?? ""]
        })
    }

    /// Saves a page as a source and shows it in the import window.
    private func addSource(_ text: String) -> Response {
        guard let url = URL(string: text.trimmingCharacters(in: .whitespacesAndNewlines)), url.scheme == "https",
              let app else { return .error("need an https URL") }
        let id = SourceStore.shared.add(url, title: nil)
        app.openQueue()
        app.importModel.pane = .source(id)
        return .json(["id": id.uuidString, "window": app.queueWindow?.windowNumber ?? 0])
    }

    /// Shows the service chooser. Returns the window number for `screencapture -l`.
    private func showChooser() -> Response {
        guard let app else { return .error("no app") }
        app.changeService()
        return .json(["window": app.streamingWindow?.windowNumber ?? 0])
    }

    /// Opens the import window, with a link in the field when one is given. Returns the
    /// window number for `screencapture -l`.
    private func openQueue(_ text: String) -> Response {
        guard let app else { return .error("no app") }
        app.openQueue()
        let link = text.trimmingCharacters(in: .whitespacesAndNewlines)
        if link == "pane:allNew" {
            app.importModel.pane = .allNew
        } else if !link.isEmpty {
            app.importModel.urlText = link
            app.importModel.load()
        }
        return .json(["window": app.queueWindow?.windowNumber ?? 0])
    }

    /// The frames of the status item, to check the layout of its content
    private func menuBar() -> Response {
        guard let button = app?.statusItem?.button, let window = button.window else { return .error("no status item") }
        func text(_ rect: NSRect) -> String { NSStringFromRect(rect) }
        return .json([
            "button": text(button.frame), "window": text(window.frame),
            "screen": text(window.screen?.frame ?? .zero), "visible": text(window.screen?.visibleFrame ?? .zero),
            "content": button.subviews.map { text($0.frame) },
            "contentOnScreen": button.subviews.map { text(window.convertToScreen($0.convert($0.bounds, to: nil))) },
            "buttonOnScreen": text(window.convertToScreen(button.convert(button.bounds, to: nil))),
            "buttonFlipped": button.isFlipped,
            "superview": String(describing: type(of: button.superview!)) + " " + text(button.superview!.frame),
        ])
    }

    private func feeds() -> Response {
        let store = FeedStore.shared
        return .json([
            "service": store.service?.rawValue as Any? ?? NSNull(),
            "sendError": store.sendError as Any? ?? NSNull(),
            "entries": store.entries.map { entry -> [String: Any] in
                ["name": entry.item.displayName, "sendWhenFound": store.isWaiting(entry),
                 "state": String(describing: store.state(of: entry))]
            },
            "queue": store.contents?.queue.map { Array($0).sorted() } as Any? ?? NSNull(),
        ])
    }

    // MARK: Actions

    private func state() -> Response {
        guard let app, let player = app.playerState else { return .error("no app") }
        return .json([
            "url": webView?.url?.absoluteString ?? NSNull(),
            "windowVisible": webView?.window?.isVisible ?? false,
            "windowKey": webView?.window?.isKeyWindow ?? false,
            "title": player.currentTrack.title,
            "artist": player.currentTrack.artist,
            "isPlaying": player.isPlaying,
            "currentTime": player.currentTime,
            "duration": player.duration,
            "trackChangeCount": player.trackChangeCount,
        ])
    }

    private func eval(_ script: String, frame key: String?) async -> Response {
        guard let webView else { return .error("no web view") }
        var frame: WKFrameInfo?
        if let key, key != "main" {
            guard let match = frames.first(where: { $0.key.contains(key) })?.value else {
                return .error("no frame matches \(key)")
            }
            frame = match
        }
        do {
            let value = try await webView.callAsyncJavaScript(script, arguments: [:], in: frame, contentWorld: .page)
            return .json(["result": Self.plain(value)])
        } catch {
            return .error(String(describing: error))
        }
    }

    /// A value that JSONSerialization can write.
    private static func plain(_ value: Any?) -> Any {
        guard let value, !(value is NSNull) else { return NSNull() }
        if JSONSerialization.isValidJSONObject([value]) { return value }
        return String(describing: value)
    }

    private func screenshot() async -> Response {
        guard let webView else { return .error("no web view") }
        do {
            let image = try await webView.takeSnapshot(configuration: nil)
            guard let tiff = image.tiffRepresentation, let bitmap = NSBitmapImageRep(data: tiff),
                  let png = bitmap.representation(using: .png, properties: [:]) else { return .error("no image") }
            return Response(type: "image/png", body: png)
        } catch {
            return .error(String(describing: error))
        }
    }

    private func navigate(_ text: String) -> Response {
        guard let webView, let url = URL(string: text.trimmingCharacters(in: .whitespacesAndNewlines)),
              url.scheme == "https" else { return .error("need a web view and an https URL") }
        webView.load(URLRequest(url: url))
        return .json(["ok": true])
    }

    /// Real mouse events: pages can tell script clicks from user clicks.
    private func click(_ query: [String: String]) -> Response {
        guard let webView, let window = webView.window,
              let x = Double(query["x"] ?? ""), let y = Double(query["y"] ?? "") else {
            return .error("need a visible web view, x and y")
        }
        let inView = NSPoint(x: x, y: webView.isFlipped ? y : webView.bounds.height - y)
        let location = webView.convert(inView, to: nil)
        // The events go to the view under the point directly: the window drops them
        // while it is hidden or not the key window.
        let target = webView.superview.flatMap { webView.hitTest(webView.convert(inView, to: $0)) } ?? webView
        for type in [NSEvent.EventType.mouseMoved, .leftMouseDown, .leftMouseUp] {
            guard let event = NSEvent.mouseEvent(
                with: type, location: location, modifierFlags: [], timestamp: ProcessInfo.processInfo.systemUptime,
                windowNumber: window.windowNumber, context: nil, eventNumber: 0,
                clickCount: type == .mouseMoved ? 0 : 1, pressure: type == .leftMouseDown ? 1 : 0)
            else { continue }
            switch type {
            case .mouseMoved: target.mouseMoved(with: event)
            case .leftMouseDown: target.mouseDown(with: event)
            default: target.mouseUp(with: event)
            }
        }
        return .json(["ok": true, "target": String(describing: type(of: target))])
    }
}
#endif
