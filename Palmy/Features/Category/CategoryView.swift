import SwiftUI
import PalmyCore

/// Bills / Travel / Docs / Notes — 2-column card grid per the v3 Notes frame.
struct CategoryView: View {
    let section: AppSection
    let viewModel: CategoryViewModel
    let onMenu: () -> Void
    let onOpenItem: (Item) -> Void

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 0) {
                header
                if viewModel.isEmpty {
                    EmptyStateView(section: section)
                        .frame(maxWidth: .infinity)
                        .padding(.top, 60)
                } else {
                    LazyVGrid(columns: [GridItem(.flexible(), spacing: 10),
                                        GridItem(.flexible())], spacing: 10) {
                        ForEach(viewModel.filtered, id: \.id) { item in
                            Button { onOpenItem(item) } label: { card(item) }
                                .buttonStyle(.plain)
                        }
                    }
                    .padding(.top, 14)
                }
            }
            .padding(.horizontal, PalmyTheme.Spacing.lg)
            .padding(.bottom, 88)
        }
        .background(PalmyTheme.bg)
    }

    private var header: some View {
        HStack(spacing: PalmyTheme.Spacing.md) {
            Button(action: onMenu) {
                PalmyMascot(state: .idle, size: 36)
            }
            .frame(width: 44, height: 44)
            .accessibilityLabel("Open menu")
            HStack(alignment: .firstTextBaseline, spacing: 8) {
                Text(section.title)
                    .font(PalmyFont.largeTitle)
                    .foregroundStyle(PalmyTheme.fg)
                if !viewModel.isEmpty {
                    Text("\(viewModel.filtered.count)")
                        .font(PalmyFont.footnote)
                        .foregroundStyle(PalmyTheme.fgMuted)
                        .tabular()
                }
            }
            Spacer()
        }
        .padding(.top, PalmyTheme.Spacing.sm)
    }

    @ViewBuilder private func card(_ item: Item) -> some View {
        switch section {
        case .bills: billCard(item)
        case .travel: travelCard(item)
        case .docs: docCard(item)
        case .notes: noteCard(item)
        default: docCard(item)
        }
    }

    // MARK: - cards

    private func billCard(_ item: Item) -> some View {
        VStack(alignment: .leading, spacing: 3) {
            Text(item.title.isEmpty ? String(localized: "Bill") : item.title)
                .font(.system(size: 15, weight: .semibold))
                .foregroundStyle(PalmyTheme.fg)
                .lineLimit(2)
            if let amount = viewModel.fieldsByItem[item.id]?.value("amount")?.value {
                Text(amount)
                    .font(PalmyFont.amount)
                    .foregroundStyle(PalmyTheme.fg)
                    .tabular()
                    .lineLimit(2)
                    .padding(.top, 2)
            }
            Spacer(minLength: 0)
            if let status = viewModel.billStatus(item) {
                Text(status.text)
                    .font(.system(size: 11.5, weight: .semibold))
                    .foregroundStyle(status.overdue ? PalmyTheme.danger : PalmyTheme.fg)
                    .lineLimit(1).fixedSize()
                    .padding(.horizontal, 8).padding(.vertical, 3)
                    .background(status.overdue ? PalmyTheme.dangerSoft : PalmyTheme.accentSoft,
                                in: RoundedRectangle(cornerRadius: 9))
            }
        }
        .padding(12)
        .frame(maxWidth: .infinity, minHeight: 108, maxHeight: .infinity, alignment: .topLeading)
        .palmyCard()
    }

    /// Boarding-pass card: dashed tear line with side notches.
    private func travelCard(_ item: Item) -> some View {
        VStack(alignment: .leading, spacing: 0) {
            HStack(spacing: 6) {
                PalmyIcon(.travel, size: 16).foregroundStyle(PalmyTheme.fgMuted)
                Text("Flight")
                    .font(PalmyFont.caption)
                    .foregroundStyle(PalmyTheme.fgMuted)
            }
            Text(viewModel.route(item))
                .font(PalmyFont.bvp(PalmyFont.BVP.semibold, size: 17))
                .foregroundStyle(PalmyTheme.fg)
                .padding(.top, 6)
            Spacer(minLength: 8)
            Perforation()
            Spacer(minLength: 8)
            if let t = viewModel.flightTime(item) {
                Text(t)
                    .font(PalmyFont.caption)
                    .foregroundStyle(PalmyTheme.fgMuted)
                    .tabular()
                    .lineLimit(2)
            }
        }
        .padding(12)
        .frame(maxWidth: .infinity, minHeight: 108, maxHeight: .infinity, alignment: .topLeading)
        .palmyCard()
    }

    private func docCard(_ item: Item) -> some View {
        VStack(alignment: .leading, spacing: 6) {
            HStack(alignment: .top) {
                VStack(alignment: .leading, spacing: 3) {
                    Text(item.title.isEmpty ? String(localized: "Document") : item.title)
                        .font(.system(size: 15, weight: .semibold))
                        .foregroundStyle(PalmyTheme.fg)
                        .lineLimit(2)
                }
                Spacer(minLength: 6)
                if let data = viewModel.thumbnails[item.id], let img = UIImage(data: data) {
                    Image(uiImage: img)
                        .resizable().scaledToFill()
                        .frame(width: 40, height: 52)
                        .clipShape(RoundedRectangle(cornerRadius: 6))
                        .overlay(RoundedRectangle(cornerRadius: 6)
                            .strokeBorder(PalmyTheme.border, lineWidth: 0.5))
                }
            }
            Spacer(minLength: 0)
            if let issued = viewModel.fieldsByItem[item.id]?.value("issued") {
                Text(issued.displayValue)
                    .font(PalmyFont.caption)
                    .foregroundStyle(PalmyTheme.fgMuted)
                    .lineLimit(1)
            } else {
                Text("Document")
                    .font(PalmyFont.caption)
                    .foregroundStyle(PalmyTheme.fgMuted)
            }
        }
        .padding(12)
        .frame(maxWidth: .infinity, minHeight: 108, maxHeight: .infinity, alignment: .topLeading)
        .palmyCard()
    }

    private func noteCard(_ item: Item) -> some View {
        VStack(alignment: .leading, spacing: 6) {
            Text(item.title.isEmpty ? String(localized: "Note") : item.title)
                .font(.system(size: 16, weight: .semibold))
                .foregroundStyle(PalmyTheme.fg)
                .lineLimit(2)
            if item.source == .voice {
                HStack(spacing: 8) {
                    waveform
                    if let seconds = Int(viewModel.fieldsByItem[item.id]?
                        .value("durationSeconds")?.value ?? ""), seconds > 0 {
                        Text(String(format: "%d:%02d", seconds / 60, seconds % 60))
                            .font(PalmyFont.caption)
                            .foregroundStyle(PalmyTheme.fgMuted)
                            .tabular()
                    }
                }
            } else {
                Text(item.summary.isEmpty ? item.rawText : item.summary)
                    .font(PalmyFont.footnote)
                    .foregroundStyle(PalmyTheme.fgMuted)
                    .lineLimit(3)
            }
            Spacer(minLength: 0)
            Text(Self.shortDate(item.createdAt))
                .font(PalmyFont.caption)
                .foregroundStyle(PalmyTheme.fgMuted)
        }
        .padding(12)
        .frame(maxWidth: .infinity, minHeight: 108, maxHeight: .infinity, alignment: .topLeading)
        .palmyCard()
    }

    /// App date style "2 Dec".
    static func shortDate(_ d: Date) -> String {
        let f = DateFormatter()
        f.locale = Locale(identifier: "en_US_POSIX")
        f.dateFormat = "d MMM"
        return f.string(from: d)
    }

    /// Accent bars for voice notes.
    private var waveform: some View {
        HStack(alignment: .center, spacing: 3) {
            ForEach(Array([10, 16, 22, 14, 8, 18, 24, 12, 6, 14, 20, 10].enumerated()),
                    id: \.offset) { _, h in
                RoundedRectangle(cornerRadius: 1.5)
                    .fill(PalmyTheme.accent)
                    .frame(width: 3, height: CGFloat(h))
            }
        }
        .frame(height: 26)
    }
}

/// Meetings teaser — sleepy Palmy + the coming-soon copy.
struct MeetingsTeaserView: View {
    let onMenu: () -> Void

    var body: some View {
        VStack(spacing: 0) {
            HStack(spacing: PalmyTheme.Spacing.md) {
                Button(action: onMenu) {
                    PalmyMascot(state: .idle, size: 36)
                }
                .frame(width: 44, height: 44)
                .accessibilityLabel("Open menu")
                Text("Meetings")
                    .font(PalmyFont.largeTitle)
                    .foregroundStyle(PalmyTheme.fg)
                Spacer()
            }
            .padding(.top, PalmyTheme.Spacing.sm)
            VStack(spacing: PalmyTheme.Spacing.lg) {
                PalmyMascot(state: .sleepy, size: 120)
                Text("Meeting notes are coming soon.")
                    .font(PalmyFont.body)
                    .foregroundStyle(PalmyTheme.fg)
                Text("Palmy will listen, summarise and turn action items into reminders.")
                    .font(PalmyFont.footnote)
                    .foregroundStyle(PalmyTheme.fgMuted)
                    .multilineTextAlignment(.center)
                    .padding(.horizontal, 40)
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
        }
        .padding(.horizontal, PalmyTheme.Spacing.lg)
        .background(PalmyTheme.bg)
    }
}
