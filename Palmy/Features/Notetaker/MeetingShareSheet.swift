import PalmyCore
import SwiftUI

/// Share-link sheet for a meeting: create a public or PIN-protected page
/// (summary only by default — transcript is opt-in), copy/send the link,
/// or revoke it.
struct MeetingShareSheet: View {
    let itemId: UUID
    @Environment(AppEnvironment.self) private var env
    @Environment(\.dismiss) private var dismiss

    @State private var includeTranscript = false
    @State private var isPrivate = false
    @State private var share: MeetingShare?
    @State private var existing: ShareRef?
    @State private var checking = true
    @State private var creating = false
    @State private var revoking = false
    @State private var failed = false
    @State private var copiedToast = false

    private var linkURL: URL? {
        if let share { return URL(string: share.url) }
        if let existing { return URL(string: "https://palmyapp.com/m/\(existing.id)") }
        return nil
    }

    private var pin: String? { share?.pin ?? existing?.pin }

    var body: some View {
        NavigationStack {
            ScrollView {
                VStack(alignment: .leading, spacing: PalmyTheme.Spacing.lg) {
                    Text("Anyone with the link can read this meeting's summary on palmyapp.com. "
                         + "The transcript stays private unless you include it. Links expire after 30 days.")
                        .font(PalmyFont.footnote)
                        .foregroundStyle(PalmyTheme.fgMuted)

                    if checking {
                        HStack { Spacer(); ProgressView(); Spacer() }
                            .padding(.vertical, PalmyTheme.Spacing.xl)
                    } else if let url = linkURL {
                        linkBlock(url)
                    } else {
                        createBlock
                    }
                }
                .padding(PalmyTheme.Spacing.lg)
            }
            .background(PalmyTheme.bg)
            .navigationTitle("Share link")
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("Done") { dismiss() }
                }
            }
            .overlay(alignment: .top) {
                if copiedToast {
                    Text("Link copied")
                        .font(PalmyFont.footnote.weight(.semibold))
                        .foregroundStyle(PalmyTheme.onAccent)
                        .padding(.horizontal, 14)
                        .frame(height: 34)
                        .background(PalmyTheme.accent, in: Capsule())
                        .padding(.top, 8)
                        .transition(.opacity.combined(with: .move(edge: .top)))
                }
            }
            .animation(.easeOut(duration: 0.2), value: copiedToast)
        }
        .task { await checkExisting() }
    }

    private var expiresLabel: String? {
        let ms = share?.expiresAt ?? existing?.expiresAt
        guard let ms else { return nil }
        return "Expires " + Date(timeIntervalSince1970: TimeInterval(ms) / 1000)
            .formatted(date: .abbreviated, time: .omitted)
    }

    private func linkBlock(_ url: URL) -> some View {
        VStack(alignment: .leading, spacing: PalmyTheme.Spacing.md) {
            VStack(alignment: .leading, spacing: 4) {
                HStack(spacing: PalmyTheme.Spacing.sm) {
                    Text(url.absoluteString)
                        .font(PalmyFont.footnote)
                        .foregroundStyle(PalmyTheme.fg)
                        .lineLimit(1)
                        .truncationMode(.middle)
                    Spacer()
                    Button { copy(url) } label: {
                        Image(systemName: "doc.on.doc")
                            .foregroundStyle(PalmyTheme.fg)
                            .frame(width: 44, height: 44)
                    }
                    .accessibilityLabel("Copy link")
                }
                if let pin {
                    HStack(spacing: PalmyTheme.Spacing.sm) {
                        Text("Access code")
                            .font(PalmyFont.caption)
                            .foregroundStyle(PalmyTheme.fgMuted)
                        Text(pin)
                            .font(PalmyFont.callout.monospacedDigit().weight(.semibold))
                            .foregroundStyle(PalmyTheme.fg)
                        Button {
                            UIPasteboard.general.string = pin
                            copiedToast = true
                            Task { @MainActor in
                                try? await Task.sleep(for: .seconds(1.4))
                                copiedToast = false
                            }
                        } label: {
                            Image(systemName: "doc.on.doc")
                                .font(PalmyFont.caption)
                                .foregroundStyle(PalmyTheme.fgMuted)
                                .frame(width: 32, height: 32)
                        }
                        .accessibilityLabel("Copy access code")
                    }
                }
                if let expiresLabel {
                    Text(expiresLabel)
                        .font(PalmyFont.caption)
                        .foregroundStyle(PalmyTheme.fgMuted)
                }
            }
            .padding(.leading, PalmyTheme.Spacing.md)
            .padding(.vertical, 4)
            .background(PalmyTheme.surface, in: RoundedRectangle(cornerRadius: PalmyTheme.Radius.card))
            .overlay(RoundedRectangle(cornerRadius: PalmyTheme.Radius.card)
                .strokeBorder(PalmyTheme.border, lineWidth: 1))

            ShareLink(item: url) {
                Label("Send link…", systemImage: "square.and.arrow.up")
                    .font(PalmyFont.callout)
                    .frame(maxWidth: .infinity, minHeight: 44)
            }
            .buttonStyle(.borderedProminent)
            .tint(PalmyTheme.accent)
            .accessibilityIdentifier("meetingShareSend")

            Button(role: .destructive) { Task { await revoke() } } label: {
                if revoking { ProgressView() } else { Text("Revoke link") }
            }
            .font(PalmyFont.callout)
            .frame(maxWidth: .infinity, minHeight: 44)
            .disabled(revoking)
            .accessibilityIdentifier("meetingShareRevoke")
        }
    }

    private var createBlock: some View {
        VStack(alignment: .leading, spacing: PalmyTheme.Spacing.md) {
            VStack(alignment: .leading, spacing: 4) {
                Text("Who can open it")
                    .font(PalmyFont.caption.weight(.semibold))
                    .foregroundStyle(PalmyTheme.fgMuted)
                Picker("Visibility", selection: $isPrivate) {
                    Text("Anyone with the link").tag(false)
                    Text("People with a code").tag(true)
                }
                .pickerStyle(.segmented)
                .accessibilityIdentifier("meetingShareVisibility")
                if isPrivate {
                    Text("Viewers enter a 6-digit code once; we remember them for 24 hours.")
                        .font(PalmyFont.caption)
                        .foregroundStyle(PalmyTheme.fgMuted)
                        .padding(.top, 2)
                }
            }
            .padding(PalmyTheme.Spacing.md)
            .background(PalmyTheme.surface, in: RoundedRectangle(cornerRadius: PalmyTheme.Radius.card))
            .overlay(RoundedRectangle(cornerRadius: PalmyTheme.Radius.card)
                .strokeBorder(PalmyTheme.border, lineWidth: 1))

            Toggle(isOn: $includeTranscript) {
                VStack(alignment: .leading, spacing: 2) {
                    Text("Include transcript")
                        .font(PalmyFont.body)
                    Text("Adds the full transcript under the summary")
                        .font(PalmyFont.caption)
                        .foregroundStyle(PalmyTheme.fgMuted)
                }
            }
            .tint(PalmyTheme.accent)
            .padding(PalmyTheme.Spacing.md)
            .background(PalmyTheme.surface, in: RoundedRectangle(cornerRadius: PalmyTheme.Radius.card))
            .overlay(RoundedRectangle(cornerRadius: PalmyTheme.Radius.card)
                .strokeBorder(PalmyTheme.border, lineWidth: 1))
            .accessibilityIdentifier("meetingShareTranscript")

            Button { Task { await create() } } label: {
                if creating { ProgressView().tint(PalmyTheme.onAccent) }
                else { Text("Create link").font(PalmyFont.callout) }
            }
            .frame(maxWidth: .infinity, minHeight: 44)
            .buttonStyle(.borderedProminent)
            .tint(PalmyTheme.accent)
            .disabled(creating || !env.isOnline)
            .accessibilityIdentifier("meetingShareCreate")

            if failed {
                Text("Couldn't create the link. Check your connection and try again.")
                    .font(PalmyFont.footnote)
                    .foregroundStyle(PalmyTheme.danger)
            }
            if !env.isOnline {
                Text("You're offline — sharing needs a connection.")
                    .font(PalmyFont.footnote)
                    .foregroundStyle(PalmyTheme.fgMuted)
            }
        }
    }

    private func copy(_ url: URL) {
        UIPasteboard.general.url = url
        copiedToast = true
        Task { @MainActor in
            try? await Task.sleep(for: .seconds(1.4))
            copiedToast = false
        }
    }

    private func checkExisting() async {
        defer { checking = false }
        guard let shares = try? await env.extraction.listShares() else { return }
        existing = shares.first { $0.itemId.caseInsensitiveCompare(itemId.uuidString) == .orderedSame }
    }

    private func create() async {
        creating = true
        failed = false
        defer { creating = false }
        do {
            share = try await env.extraction.createShare(itemId: itemId,
                                                       includeTranscript: includeTranscript,
                                                       isPrivate: isPrivate)
        } catch {
            failed = true
        }
    }

    private func revoke() async {
        guard let id = share?.id ?? existing?.id else { return }
        revoking = true
        defer { revoking = false }
        do {
            try await env.extraction.deleteShare(id: id)
            share = nil
            existing = nil
        } catch {
            failed = true
        }
    }
}
