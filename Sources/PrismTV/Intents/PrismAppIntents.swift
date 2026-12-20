import AppIntents
import Foundation
import StalkerKit

/// Main-actor bridge connecting macOS `AppIntents` actions to the live `AppModel` instance.
@MainActor
final class PrismIntentBridge {
    static let shared = PrismIntentBridge()
    weak var appModel: AppModel?
    private var pendingURLs: [URL] = []

    func attach(_ model: AppModel) {
        appModel = model
        guard !pendingURLs.isEmpty else { return }
        let queued = pendingURLs
        pendingURLs.removeAll()
        for url in queued {
            model.handleDeepLink(url)
        }
    }

    func routeDeepLink(_ url: URL) {
        if let appModel {
            appModel.handleDeepLink(url)
        } else {
            pendingURLs.append(url)
        }
    }
}

struct PrismChannelEntity: AppEntity, Sendable {
    static let typeDisplayRepresentation = TypeDisplayRepresentation(name: "Live Channel")
    static let defaultQuery = PrismChannelEntityQuery()

    let id: String
    let name: String
    let number: Int

    var displayRepresentation: DisplayRepresentation {
        DisplayRepresentation(
            title: "\(name)",
            subtitle: "Channel \(number)"
        )
    }
}

struct PrismChannelEntityQuery: EntityStringQuery {
    func entities(for identifiers: [PrismChannelEntity.ID]) async throws -> [PrismChannelEntity] {
        await MainActor.run {
            guard let app = PrismIntentBridge.shared.appModel else { return [] }
            let idSet = Set(identifiers)
            return app.allLiveChannels
                .filter { idSet.contains($0.id) }
                .prefix(25)
                .map { PrismChannelEntity(id: $0.id, name: app.displayName(for: $0), number: $0.number) }
        }
    }

    func entities(matching string: String) async throws -> [PrismChannelEntity] {
        let q = string.trimmingCharacters(in: .whitespacesAndNewlines)
        return await MainActor.run {
            guard let app = PrismIntentBridge.shared.appModel else { return [] }
            let source = q.isEmpty
                ? Array(app.allLiveChannels.prefix(20))
                : app.allLiveChannels.filter {
                    $0.name.localizedCaseInsensitiveContains(q) || String($0.number) == q
                }
            return source.prefix(20).map {
                PrismChannelEntity(id: $0.id, name: app.displayName(for: $0), number: $0.number)
            }
        }
    }

    func suggestedEntities() async throws -> [PrismChannelEntity] {
        await MainActor.run {
            guard let app = PrismIntentBridge.shared.appModel else { return [] }
            var picked: [StalkerChannel] = []
            for fav in app.favorites where fav.kind == .liveTV {
                if let ch = fav.channel {
                    picked.append(ch)
                }
            }
            for ch in app.allLiveChannels where picked.count < 16 {
                if !picked.contains(where: { $0.id == ch.id }) {
                    picked.append(ch)
                }
            }
            return picked.prefix(16).map {
                PrismChannelEntity(id: $0.id, name: app.displayName(for: $0), number: $0.number)
            }
        }
    }
}

enum PrismNavigationTarget: String, AppEnum, Sendable {
    case onNow
    case liveTV
    case guide
    case multiView
    case movies
    case series
    case watchlist
    case favorites

    static let typeDisplayRepresentation = TypeDisplayRepresentation(name: "Section")

    static let caseDisplayRepresentations: [PrismNavigationTarget: DisplayRepresentation] = [
        .onNow: "On Now",
        .liveTV: "Live TV",
        .guide: "TV Guide",
        .multiView: "Multi-View",
        .movies: "Movies",
        .series: "Series",
        .watchlist: "My List",
        .favorites: "Favorites",
    ]
}

struct PlayChannelIntent: AppIntent {
    static let title: LocalizedStringResource = "Watch Live Channel"
    static let description = IntentDescription("Tune a live TV channel directly inside PrismTV.")
    static let supportedModes: IntentModes = .foreground

    @Parameter(title: "Channel")
    var channel: PrismChannelEntity

    @MainActor
    func perform() async throws -> some IntentResult {
        if let app = PrismIntentBridge.shared.appModel,
           let target = app.allLiveChannels.first(where: { $0.id == channel.id }) {
            app.selectedSection = .liveTV
            app.playChannel(target)
        } else {
            let deepURL = PrismDeepLink.url(for: .channel(query: channel.id, portalHint: nil))
            PrismIntentBridge.shared.appModel?.handleDeepLink(deepURL)
        }
        return .result()
    }
}

struct OpenPrismSectionIntent: AppIntent {
    static let title: LocalizedStringResource = "Open PrismTV Section"
    static let description = IntentDescription("Jump straight to On Now, Live TV, TV Guide, Multi-View, Movies, Series, or My List.")
    static let supportedModes: IntentModes = .foreground

    @Parameter(title: "Section")
    var section: PrismNavigationTarget

    @MainActor
    func perform() async throws -> some IntentResult {
        PrismIntentBridge.shared.appModel?.handleDeepLink(
            PrismDeepLink.url(for: .section(section.rawValue))
        )
        return .result()
    }
}

struct LaunchMultiViewPresetIntent: AppIntent {
    static let title: LocalizedStringResource = "Launch Multi-View Layout"
    static let description = IntentDescription("Open a saved multi-screen broadcast wall in PrismTV.")
    static let supportedModes: IntentModes = .foreground

    @Parameter(title: "Preset Name")
    var presetName: String

    @MainActor
    func perform() async throws -> some IntentResult {
        PrismIntentBridge.shared.appModel?.handleDeepLink(
            PrismDeepLink.url(for: .multiViewPreset(query: presetName, portalHint: nil))
        )
        return .result()
    }
}

struct PrismShortcutsProvider: AppShortcutsProvider {
    static var appShortcuts: [AppShortcut] {
        AppShortcut(
            intent: OpenPrismSectionIntent(),
            phrases: [
                "Open \(\.$section) in \(.applicationName)",
                "Show \(\.$section) in \(.applicationName)",
            ],
            shortTitle: "Open Section",
            systemImageName: "tv"
        )
        AppShortcut(
            intent: PlayChannelIntent(),
            phrases: [
                "Watch \(\.$channel) in \(.applicationName)",
                "Tune \(\.$channel) on \(.applicationName)",
            ],
            shortTitle: "Watch Channel",
            systemImageName: "play.tv"
        )
        AppShortcut(
            intent: LaunchMultiViewPresetIntent(),
            phrases: [
                "Launch Multi-View in \(.applicationName)",
            ],
            shortTitle: "Launch Multi-View",
            systemImageName: "rectangle.split.2x2"
        )
    }
}
