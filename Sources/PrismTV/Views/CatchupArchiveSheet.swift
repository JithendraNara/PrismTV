import PrismTVCore
import StalkerKit
import SwiftUI

struct CatchupArchiveSheet: View {
    let app: AppModel
    let channel: StalkerChannel

    @Environment(\.dismiss) private var dismiss

    /// `-1` searches across all available archive days; `0..<maxDaysBack` shows a single day.
    @State private var selectedDayOffset: Int = 0
    @State private var filterText: String = ""
    @State private var programs: [StalkerEPGProgram] = []
    @State private var isLoading: Bool = false

    private var maxDaysBack: Int {
        min(max(channel.effectiveCatchupDays, 1), 7)
    }

    private var dayOffsets: [Int] {
        Array(0..<maxDaysBack)
    }

    private var activeCatchupProgramID: String? {
        if case .catchup(let prog, let ch) = app.player.currentItem, ch.id == channel.id {
            return prog.id
        }
        return nil
    }

    private var filteredPrograms: [StalkerEPGProgram] {
        let now = Date()
        let q = filterText.trimmingCharacters(in: .whitespacesAndNewlines)
        return programs
            .filter { prog in
                guard prog.startTime <= now else { return false }
                if !q.isEmpty {
                    return prog.title.localizedCaseInsensitiveContains(q)
                        || prog.description.localizedCaseInsensitiveContains(q)
                }
                return true
            }
            .sorted { $0.startTime > $1.startTime }
    }

    var body: some View {
        VStack(spacing: 0) {
            HStack(spacing: 12) {
                CachedArtworkView(
                    urlString: channel.logo,
                    fallbackText: app.displayName(for: channel),
                    fallbackSymbol: "tv"
                )
                .frame(width: 46, height: 32)
                .clipShape(RoundedRectangle(cornerRadius: 7, style: .continuous))
                .background(Color.white.opacity(0.08), in: .rect(cornerRadius: 7, style: .continuous))

                VStack(alignment: .leading, spacing: 2) {
                    Text("Catch-Up Archive · \(app.displayName(for: channel))")
                        .font(.title3.weight(.bold))
                        .foregroundStyle(.white)
                        .lineLimit(1)
                    Text("Replay aired broadcasts from the last \(maxDaysBack) day\(maxDaysBack == 1 ? "" : "s")")
                        .font(.caption)
                        .foregroundStyle(.white.opacity(0.55))
                }

                Spacer()

                Button("Close", systemImage: "xmark.circle.fill") {
                    dismiss()
                }
                .labelStyle(.iconOnly)
                .font(.title3)
                .buttonStyle(.plain)
                .foregroundStyle(.white.opacity(0.75))
            }
            .padding(.horizontal, 18)
            .padding(.vertical, 14)

            Rectangle().fill(Color.white.opacity(0.09)).frame(height: 1)

            HStack(spacing: 10) {
                ScrollView(.horizontal) {
                    HStack(spacing: 6) {
                        if maxDaysBack > 1 {
                            dayChip(label: "All Days", selected: selectedDayOffset == -1) {
                                selectedDayOffset = -1
                            }
                        }
                        ForEach(dayOffsets, id: \.self) { offset in
                            dayChip(label: dayLabel(for: offset), selected: selectedDayOffset == offset) {
                                selectedDayOffset = offset
                            }
                        }
                    }
                }
                .scrollIndicators(.hidden)

                HStack(spacing: 5) {
                    Image(systemName: "magnifyingglass")
                        .font(.caption)
                        .foregroundStyle(.white.opacity(0.48))
                    TextField("Search archive...", text: $filterText)
                        .textFieldStyle(.plain)
                        .font(.callout)
                        .foregroundStyle(.white)
                    if !filterText.isEmpty {
                        Button("Clear", systemImage: "xmark.circle.fill") {
                            filterText = ""
                        }
                        .labelStyle(.iconOnly)
                        .buttonStyle(.plain)
                        .foregroundStyle(.white.opacity(0.55))
                    }
                }
                .padding(.horizontal, 8)
                .padding(.vertical, 5.5)
                .frame(width: 196)
                .background(Color.white.opacity(0.08), in: .rect(cornerRadius: 8, style: .continuous))
            }
            .padding(.horizontal, 16)
            .padding(.vertical, 10)

            Rectangle().fill(Color.white.opacity(0.09)).frame(height: 1)

            if isLoading {
                VStack(spacing: 10) {
                    ProgressView().tint(.cyan)
                    Text(selectedDayOffset == -1 ? "Loading \(maxDaysBack)-day archive..." : "Loading broadcast archive...")
                        .font(.callout)
                        .foregroundStyle(.white.opacity(0.65))
                }
                .frame(maxWidth: .infinity, maxHeight: .infinity)
            } else if filteredPrograms.isEmpty {
                ContentUnavailableView(
                    "No Archived Programs Found",
                    systemImage: "clock.arrow.trianglehead.counterclockwise.rotate.90",
                    description: Text("Try 'All Days' or refresh the TV Guide for this source.")
                )
            } else {
                ScrollView {
                    LazyVStack(spacing: 6) {
                        ForEach(filteredPrograms) { prog in
                            let isLiveNow = prog.isLive()
                            let isPlayingThis = activeCatchupProgramID == prog.id
                            let canPlay = prog.isArchivable
                            Button {
                                dismiss()
                                app.playCatchup(program: prog, channel: channel)
                            } label: {
                                HStack(spacing: 12) {
                                    VStack(alignment: .leading, spacing: 2) {
                                        Text(TimeFormatting.shortClock(prog.startTime))
                                            .font(.callout.monospacedDigit().weight(.semibold))
                                            .foregroundStyle(.white)
                                        if selectedDayOffset == -1 {
                                            Text(prog.startTime.formatted(.dateTime.weekday(.abbreviated).day()))
                                                .font(.caption2)
                                                .foregroundStyle(.cyan.opacity(0.85))
                                        } else {
                                            Text("\(max(1, Int(prog.duration / 60)))m")
                                                .font(.caption2.monospacedDigit())
                                                .foregroundStyle(.white.opacity(0.52))
                                        }
                                    }
                                    .frame(width: 78, alignment: .leading)

                                    VStack(alignment: .leading, spacing: 3) {
                                        HStack(spacing: 6) {
                                            Text(prog.title)
                                                .font(.callout.weight(.semibold))
                                                .foregroundStyle(.white)
                                                .lineLimit(1)
                                            if isPlayingThis {
                                                Text("PLAYING")
                                                    .font(.system(size: 9, weight: .heavy))
                                                    .foregroundStyle(.black)
                                                    .padding(.horizontal, 6)
                                                    .padding(.vertical, 1.5)
                                                    .background(Color.cyan, in: .capsule)
                                            } else if isLiveNow {
                                                Text("ON NOW")
                                                    .font(.system(size: 9, weight: .heavy))
                                                    .foregroundStyle(.white)
                                                    .padding(.horizontal, 6)
                                                    .padding(.vertical, 1.5)
                                                    .background(Color.red, in: .capsule)
                                            }
                                        }
                                        if !prog.description.isEmpty {
                                            Text(prog.description)
                                                .font(.caption)
                                                .foregroundStyle(.white.opacity(0.58))
                                                .lineLimit(2)
                                        }
                                    }

                                    Spacer()

                                    Label(isLiveNow ? "Restart" : "Replay", systemImage: "play.circle.fill")
                                        .font(.caption.weight(.semibold))
                                        .foregroundStyle(canPlay ? .cyan : .white.opacity(0.32))
                                }
                                .padding(.horizontal, 12)
                                .padding(.vertical, 9)
                                .background(
                                    isPlayingThis ? Color.cyan.opacity(0.14) : Color.white.opacity(0.045),
                                    in: .rect(cornerRadius: 10, style: .continuous)
                                )
                                .overlay {
                                    RoundedRectangle(cornerRadius: 10, style: .continuous)
                                        .strokeBorder(isPlayingThis ? Color.cyan.opacity(0.45) : Color.white.opacity(0.06), lineWidth: 1)
                                }
                                .contentShape(Rectangle())
                            }
                            .buttonStyle(.plain)
                            .disabled(!canPlay)
                        }
                    }
                    .padding(14)
                }
                .scrollEdgeEffectStyle(.soft, for: .top)
            }
        }
        .frame(width: 700, height: 560)
        .background(Color(red: 0.055, green: 0.065, blue: 0.095))
        .environment(\.colorScheme, .dark)
        .task(id: selectedDayOffset) {
            await loadSelectedRange()
        }
    }

    private func dayChip(label: String, selected: Bool, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Text(label)
                .font(.caption.weight(selected ? .semibold : .medium))
                .foregroundStyle(selected ? .white : .white.opacity(0.7))
                .padding(.horizontal, 11)
                .padding(.vertical, 5)
                .background(selected ? Color.accentColor : Color.white.opacity(0.08), in: .capsule)
        }
        .buttonStyle(.plain)
    }

    private func loadSelectedRange() async {
        isLoading = true
        defer { isLoading = false }
        if selectedDayOffset == -1 {
            var seen: [String: StalkerEPGProgram] = [:]
            for offset in dayOffsets {
                guard !Task.isCancelled else { return }
                let date = Calendar.current.date(byAdding: .day, value: -offset, to: Date()) ?? Date()
                let dayList = await app.loadArchiveSchedule(for: channel, date: date)
                for p in dayList {
                    seen[p.id] = p
                }
            }
            programs = Array(seen.values)
        } else {
            let date = Calendar.current.date(byAdding: .day, value: -selectedDayOffset, to: Date()) ?? Date()
            programs = await app.loadArchiveSchedule(for: channel, date: date)
        }
    }

    private func dayLabel(for offset: Int) -> String {
        if offset == 0 { return "Today" }
        if offset == 1 { return "Yesterday" }
        let date = Calendar.current.date(byAdding: .day, value: -offset, to: Date()) ?? Date()
        return date.formatted(.dateTime.weekday(.abbreviated).month(.abbreviated).day())
    }
}
