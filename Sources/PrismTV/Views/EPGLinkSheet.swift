import StalkerKit
import SwiftUI

/// Manual guide mapping (TiviMate: Channel settings -> EPG source -> pick a listing).
/// Lets the user show any channel's schedule using another channel's EPG data.
struct EPGLinkSheet: View {
    let app: AppModel
    let channel: StalkerChannel

    @Environment(\.dismiss) private var dismiss
    @State private var query: String = ""

    private var candidates: [StalkerChannel] { app.channelsWithOwnEPG }

    private var suggestions: [StalkerChannel] {
        EPGDonorResolver.rankedSuggestions(for: channel, candidates: candidates, limit: 8)
    }

    private var filtered: [StalkerChannel] {
        let q = query.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !q.isEmpty else { return Array(candidates.prefix(400)) }
        return Array(candidates.filter { ch in
            app.displayName(for: ch).localizedCaseInsensitiveContains(q)
                || ch.name.localizedCaseInsensitiveContains(q)
                || String(ch.number) == q
                || (app.epgByChannel[ch.id]?.first(where: { $0.isLive(at: Date()) })?.title
                    .localizedCaseInsensitiveContains(q) ?? false)
        }.prefix(400))
    }

    private var sourceDescription: (text: String, tint: Color) {
        switch app.epgSource(for: channel) {
        case .manual(let src):
            return ("Linked manually to \(src.map { app.displayName(for: $0) } ?? "a removed channel")", .cyan)
        case .own:
            return ("Using this channel's own guide data", .green)
        case .autoMatched(let src):
            return ("Auto-matched from \(src.map { app.displayName(for: $0) } ?? "a sibling feed")", .orange)
        case .none:
            return ("No guide data found for this channel", .white.opacity(0.55))
        }
    }

    private var isManuallyLinked: Bool {
        if case .manual = app.epgSource(for: channel) { return true }
        return false
    }

    var body: some View {
        VStack(spacing: 0) {
            header
            Rectangle().fill(Color.white.opacity(0.08)).frame(height: 1)

            ScrollView {
                LazyVStack(alignment: .leading, spacing: 4) {
                    if query.isEmpty, !suggestions.isEmpty {
                        sectionTitle("Suggested Matches")
                        ForEach(suggestions) { cand in row(cand) }
                        sectionTitle("All Channels With Guide Data (\(candidates.count))")
                            .padding(.top, 8)
                    }
                    if filtered.isEmpty {
                        Text(candidates.isEmpty
                             ? "The guide has not loaded any listings yet. Refresh the TV Guide and try again."
                             : "No channels with guide data match \"\(query)\".")
                            .font(.callout)
                            .foregroundStyle(.white.opacity(0.55))
                            .frame(maxWidth: .infinity, alignment: .center)
                            .padding(.vertical, 30)
                    } else {
                        ForEach(filtered) { cand in row(cand) }
                    }
                }
                .padding(12)
            }
            .scrollEdgeEffectStyle(.soft, for: .top)

            Rectangle().fill(Color.white.opacity(0.08)).frame(height: 1)
            footer
        }
        .frame(width: 560, height: 620)
        .background(Color(red: 0.05, green: 0.06, blue: 0.09))
        .environment(\.colorScheme, .dark)
    }

    private var header: some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack(spacing: 12) {
                CachedArtworkView(urlString: channel.logo, fallbackText: channel.name, fallbackSymbol: "tv")
                    .frame(width: 46, height: 32)
                    .clipShape(RoundedRectangle(cornerRadius: 7, style: .continuous))
                VStack(alignment: .leading, spacing: 2) {
                    Text("Link Guide")
                        .font(.caption.weight(.bold))
                        .foregroundStyle(.white.opacity(0.5))
                    Text(app.displayName(for: channel))
                        .font(.headline)
                        .foregroundStyle(.white)
                        .lineLimit(1)
                }
                Spacer()
            }
            HStack(spacing: 6) {
                Circle().fill(sourceDescription.tint).frame(width: 6, height: 6)
                Text(sourceDescription.text)
                    .font(.caption)
                    .foregroundStyle(.white.opacity(0.72))
                    .lineLimit(1)
            }
            HStack(spacing: 7) {
                Image(systemName: "magnifyingglass")
                    .font(.caption)
                    .foregroundStyle(.white.opacity(0.5))
                TextField(
                    "",
                    text: $query,
                    prompt: Text("Search channels with guide data...").foregroundStyle(.white.opacity(0.45))
                )
                .textFieldStyle(.plain)
                .foregroundStyle(.white)
            }
            .padding(.horizontal, 10)
            .padding(.vertical, 7)
            .background(Color.white.opacity(0.08), in: .rect(cornerRadius: 8, style: .continuous))
        }
        .padding(16)
    }

    private var footer: some View {
        HStack {
            if isManuallyLinked {
                Button("Remove Link", role: .destructive) {
                    app.linkEPG(for: channel, to: nil)
                    dismiss()
                }
            }
            Spacer()
            Button("Done") { dismiss() }
                .keyboardShortcut(.cancelAction)
        }
        .padding(14)
    }

    private func sectionTitle(_ text: String) -> some View {
        Text(text.uppercased())
            .font(.system(size: 9.5, weight: .bold, design: .rounded))
            .tracking(0.7)
            .foregroundStyle(.white.opacity(0.45))
            .padding(.horizontal, 6)
            .padding(.bottom, 2)
    }

    private func row(_ cand: StalkerChannel) -> some View {
        let now = app.epgByChannel[cand.id]?.first(where: { $0.isLive(at: Date()) })
        let isCurrent: Bool = {
            if case .manual(let src) = app.epgSource(for: channel) { return src?.id == cand.id }
            return false
        }()
        return Button {
            app.linkEPG(for: channel, to: cand)
            dismiss()
        } label: {
            HStack(spacing: 10) {
                CachedArtworkView(urlString: cand.logo, fallbackText: cand.name, fallbackSymbol: "tv")
                    .frame(width: 38, height: 26)
                    .clipShape(RoundedRectangle(cornerRadius: 5, style: .continuous))
                VStack(alignment: .leading, spacing: 2) {
                    HStack(spacing: 6) {
                        Text(app.displayName(for: cand))
                            .font(.callout.weight(.semibold))
                            .foregroundStyle(.white)
                            .lineLimit(1)
                        Text("#\(cand.number)")
                            .font(.caption2.monospacedDigit())
                            .foregroundStyle(.white.opacity(0.42))
                    }
                    Text(now?.title ?? "Guide data available")
                        .font(.caption)
                        .foregroundStyle(.white.opacity(0.55))
                        .lineLimit(1)
                }
                Spacer(minLength: 6)
                if isCurrent {
                    Image(systemName: "checkmark.circle.fill").foregroundStyle(.cyan)
                }
            }
            .padding(.horizontal, 9)
            .padding(.vertical, 7)
            .background(
                isCurrent ? Color.accentColor.opacity(0.22) : Color.white.opacity(0.04),
                in: .rect(cornerRadius: 9, style: .continuous)
            )
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
    }
}
