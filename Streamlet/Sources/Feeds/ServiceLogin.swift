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
    /// The page that opens the web player
    var homeURL: String {
        switch self {
        case .deezer: return "https://www.deezer.com/"
        case .spotify: return "https://open.spotify.com/"
        case .youtubeMusic: return "https://music.youtube.com/"
        }
    }
}
