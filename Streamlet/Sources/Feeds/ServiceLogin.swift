import AppKit
import Foundation
import StreamletFeeds
import WebKit

/// Finds the services that the user is signed in to. A service sets a cookie at sign-in:
/// Streamlet looks only at the names and dates of the cookies, never at their values.
@MainActor
enum ServiceLogin {
    /// The sign-in cookies per service, and the domain they belong to
    static let cookies: [ServiceID: (domain: String, names: Set<String>)] = [
        .deezer: ("deezer.com", ["arl"]),
        .spotify: ("spotify.com", ["sp_dc"]),
        // YouTube Music uses the Google sign-in of youtube.com.
        .youtubeMusic: ("youtube.com", ["SAPISID", "__Secure-3PAPISID"]),
        .youtube: ("youtube.com", ["SAPISID", "__Secure-3PAPISID"]),
    ]

    static func signedIn(now: Date = Date()) async -> Set<ServiceID> {
        let all = await WKWebsiteDataStore.default().httpCookieStore.allCookies()
        var result = Set<ServiceID>()
        for (service, rule) in cookies {
            let found = all.contains { cookie in
                let domain = cookie.domain.lowercased().trimmingCharacters(in: CharacterSet(charactersIn: "."))
                return (domain == rule.domain || domain.hasSuffix("." + rule.domain)) && rule.names.contains(cookie.name)
                    && (cookie.expiresDate.map { $0 > now } ?? true)
            }
            if found { result.insert(service) }
        }
        return result
    }
}

extension ServiceID {
    /// The icon that the service chooser loaded for this service, 16 points for menus.
    /// A service that the chooser does not show (youtube.com) gets its icon from
    /// `loadMissingIcons()`.
    @MainActor var menuIcon: NSImage? {
        if let icon = Self.menuIcons[self] { return icon }
        guard let data = ServiceSuggestionsManager.cachedFavicons()[iconKey], let image = NSImage(data: data) else { return nil }
        let icon = NSImage(size: NSSize(width: 16, height: 16), flipped: false) { rect in
            image.draw(in: rect)
            return true
        }
        Self.menuIcons[self] = icon
        return icon
    }

    @MainActor private static var menuIcons: [ServiceID: NSImage] = [:]

    /// The key of the icon in the cache of the service chooser
    private var iconKey: String {
        KnownService.all.first(where: { $0.name == name })?.url ?? homeURL
    }

    /// Loads the icons that are not in the cache yet. Returns true when one arrived.
    @MainActor static func loadMissingIcons() async -> Bool {
        let missing = allCases.filter { $0.menuIcon == nil }
        var loaded = false
        for service in missing {
            guard let url = URL(string: service.homeURL),
                  let data = await ServiceSuggestionsManager.fetchFavicon(url: url, name: service.name),
                  NSImage(data: data) != nil else { continue }
            ServiceSuggestionsManager.cacheFavicon(data, for: service.iconKey)
            loaded = true
        }
        return loaded
    }

    /// The page that opens the web player
    var homeURL: String {
        switch self {
        case .deezer: return "https://www.deezer.com/"
        case .spotify: return "https://open.spotify.com/"
        case .youtubeMusic: return "https://music.youtube.com/"
        case .youtube: return "https://www.youtube.com/"
        }
    }
}
