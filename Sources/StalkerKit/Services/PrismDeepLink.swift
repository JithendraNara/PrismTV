import Foundation

/// Canonical `prismtv://` deep-link routes for Spotlight, Shortcuts, Raycast, and external launchers.
public enum PrismDeepLink: Equatable, Sendable {
    case section(String)
    case channel(query: String, portalHint: String?)
    case movie(id: String, title: String?, portalHint: String?)
    case series(id: String, title: String?, portalHint: String?)
    case multiViewPreset(query: String, portalHint: String?)
    case search(query: String)

    public static func parse(_ url: URL) -> PrismDeepLink? {
        guard let scheme = url.scheme?.lowercased(), scheme == "prismtv" else {
            return nil
        }

        let components = URLComponents(url: url, resolvingAgainstBaseURL: false)
        let queryItems = components?.queryItems ?? []
        func queryValue(_ name: String) -> String? {
            queryItems.first(where: { $0.name.lowercased() == name.lowercased() })?.value?.nilIfBlank
        }

        let portalHint = queryValue("portal")
        let route = (url.host ?? "").lowercased()
        let pathParts = url.pathComponents
            .filter { $0 != "/" }
            .map { $0.removingPercentEncoding ?? $0 }
            .filter { !$0.isEmpty }
        let primaryArg = pathParts.joined(separator: "/").nilIfBlank

        switch route {
        case "section", "open", "tab":
            let target = primaryArg ?? queryValue("name") ?? queryValue("section")
            guard let clean = target?.nilIfBlank else { return nil }
            return .section(clean.lowercased())

        case "channel", "tune":
            let target = primaryArg ?? queryValue("id") ?? queryValue("q") ?? queryValue("name")
            guard let clean = target?.nilIfBlank else { return nil }
            return .channel(query: clean, portalHint: portalHint)

        case "play":
            if let ch = queryValue("channel") ?? queryValue("q") ?? primaryArg {
                return .channel(query: ch, portalHint: portalHint)
            }
            if let mv = queryValue("movie") {
                return .movie(id: mv, title: queryValue("title"), portalHint: portalHint)
            }
            if let sr = queryValue("series") {
                return .series(id: sr, title: queryValue("title"), portalHint: portalHint)
            }
            return nil

        case "movie", "vod":
            let target = primaryArg ?? queryValue("id")
            guard let clean = target?.nilIfBlank else { return nil }
            return .movie(id: clean, title: queryValue("title"), portalHint: portalHint)

        case "series", "show":
            let target = primaryArg ?? queryValue("id")
            guard let clean = target?.nilIfBlank else { return nil }
            return .series(id: clean, title: queryValue("title"), portalHint: portalHint)

        case "multiview", "multi":
            let target = primaryArg ?? queryValue("preset") ?? queryValue("name")
            guard let clean = target?.nilIfBlank else { return .section("multiview") }
            return .multiViewPreset(query: clean, portalHint: portalHint)

        case "search", "find":
            let q = queryValue("q") ?? primaryArg ?? ""
            return .search(query: q)

        case "watchlist", "mylist", "guide", "epg", "live", "livetv", "home", "onnow", "movies", "favorites", "history", "radio":
            return .section(route)

        default:
            return nil
        }
    }

    public static func url(for link: PrismDeepLink) -> URL {
        var components = URLComponents()
        components.scheme = "prismtv"
        var queryItems: [URLQueryItem] = []

        switch link {
        case .section(let name):
            components.host = "section"
            let clean = name.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
            components.path = clean.isEmpty ? "" : "/\(clean)"

        case .channel(let query, let portalHint):
            components.host = "channel"
            components.path = "/\(query)"
            if let portalHint = portalHint?.nilIfBlank {
                queryItems.append(URLQueryItem(name: "portal", value: portalHint))
            }

        case .movie(let id, let title, let portalHint):
            components.host = "movie"
            components.path = "/\(id)"
            if let title = title?.nilIfBlank {
                queryItems.append(URLQueryItem(name: "title", value: title))
            }
            if let portalHint = portalHint?.nilIfBlank {
                queryItems.append(URLQueryItem(name: "portal", value: portalHint))
            }

        case .series(let id, let title, let portalHint):
            components.host = "series"
            components.path = "/\(id)"
            if let title = title?.nilIfBlank {
                queryItems.append(URLQueryItem(name: "title", value: title))
            }
            if let portalHint = portalHint?.nilIfBlank {
                queryItems.append(URLQueryItem(name: "portal", value: portalHint))
            }

        case .multiViewPreset(let query, let portalHint):
            components.host = "multiview"
            components.path = "/\(query)"
            if let portalHint = portalHint?.nilIfBlank {
                queryItems.append(URLQueryItem(name: "portal", value: portalHint))
            }

        case .search(let query):
            components.host = "search"
            if let q = query.nilIfBlank {
                queryItems.append(URLQueryItem(name: "q", value: q))
            }
        }

        if !queryItems.isEmpty {
            components.queryItems = queryItems
        }
        return components.url ?? URL(string: "prismtv://section/home")!
    }
}
