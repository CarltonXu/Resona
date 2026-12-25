import SwiftUI

extension MainView {
    // MARK: - Sidebar

    var sidebar: some View {
        // Grouping/filtering once per body evaluation (it used to
        // run twice: ForEach + isEmpty, each re-filtering the list).
        let grouped = groupedRecordings
        return VStack(alignment: .leading, spacing: 0) {
            HStack(spacing: 10) {
                ZStack {
                    RoundedRectangle(cornerRadius: 9, style: .continuous)
                        .fill(Theme.accentGradient)
                        .frame(width: 34, height: 34)
                        .shadow(color: Theme.accent.opacity(0.28), radius: 6, y: 2)
                    ResonanceWave(level: 0.55, active: session.isRecording, color: .white)
                        .frame(width: 22, height: 14)
                }
                VStack(alignment: .leading, spacing: 1) {
                    Text("Resona").font(.headline.weight(.bold))
                    Text(l.t("app.tagline"))
                        .font(.caption2).foregroundStyle(.secondary)
                }
                Spacer()
            }
            .padding(.horizontal, 14)
            .padding(.top, 4)
            .padding(.bottom, 8)

            HStack(spacing: 4) {
                ForEach(LibraryFilter.allCases) { filter in
                    let selected = library.filter == filter
                    Button {
                        withAnimation(.spring(response: 0.25, dampingFraction: 0.8)) {
                            library.filter = filter
                        }
                    } label: {
                        Text(filter.displayName(l))
                            .font(.caption.weight(selected ? .semibold : .medium))
                            .lineLimit(1)
                            .minimumScaleFactor(0.75)
                            .foregroundStyle(selected ? .primary : .secondary)
                            .frame(maxWidth: .infinity)
                            .padding(.vertical, 6)
                            .background(
                                selected ? Theme.surface : Color.clear,
                                in: RoundedRectangle(cornerRadius: 7, style: .continuous)
                            )
                            .shadow(color: selected ? .black.opacity(0.06) : .clear,
                                    radius: 2, y: 1)
                            .contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)
                    .focusEffectDisabled()
                }
            }
            .padding(3)
            .background(Theme.subtleFill,
                        in: RoundedRectangle(cornerRadius: 9, style: .continuous))
            .overlay(
                RoundedRectangle(cornerRadius: 9, style: .continuous)
                    .stroke(Theme.hairline, lineWidth: 1)
            )
            .padding(.horizontal, 12)

            HStack(spacing: 6) {
                Image(systemName: "magnifyingglass")
                    .foregroundStyle(.secondary).font(.caption)
                TextField(l.t("library.search"), text: $library.searchQuery)
                    .textFieldStyle(.plain)
                    .font(.callout)
                if !library.searchQuery.isEmpty {
                    Button {
                        library.searchQuery = ""
                    } label: {
                        Image(systemName: "xmark.circle.fill")
                            .font(.caption)
                            .foregroundStyle(.tertiary)
                    }
                    .buttonStyle(.plain)
                }
            }
            .padding(.horizontal, 10)
            .padding(.vertical, 7)
            .background(Theme.subtleFill, in: RoundedRectangle(cornerRadius: 9, style: .continuous))
            .overlay(
                RoundedRectangle(cornerRadius: 9, style: .continuous)
                    .stroke(Theme.hairline, lineWidth: 1)
            )
            .padding(.horizontal, 12)
            .padding(.vertical, 10)

            List(selection: selectionBinding) {
                ForEach(grouped, id: \.group) { group in
                    Section(l.t(group.group.titleKey)) {
                        ForEach(group.items) { recording in
                            recordingRow(recording)
                                .tag(recording.id)
                                .contextMenu { contextMenu(recording) }
                        }
                    }
                }
                if grouped.isEmpty {
                    Text(l.t("library.empty"))
                        .font(.callout).foregroundStyle(.secondary)
                        .padding(.vertical, 16)
                }
            }
            .listStyle(.sidebar)

            Divider()
            VStack(spacing: 8) {
                HStack(spacing: 8) {
                    Button {
                        intelligence.generateDigest(weekly: false)
                    } label: {
                        Label(l.t("digest.daily"), systemImage: "calendar")
                            .lineLimit(1)
                            .minimumScaleFactor(0.85)
                            .frame(maxWidth: .infinity)
                    }
                    .buttonStyle(SoftButtonStyle())
                    .focusEffectDisabled()
                    .disabled(intelligence.state(for: .digest).isRunning)

                    Button {
                        intelligence.generateDigest(weekly: true)
                    } label: {
                        Label(l.t("digest.weekly"), systemImage: "calendar.badge.clock")
                            .lineLimit(1)
                            .minimumScaleFactor(0.85)
                            .frame(maxWidth: .infinity)
                    }
                    .buttonStyle(SoftButtonStyle())
                    .focusEffectDisabled()
                    .disabled(intelligence.state(for: .digest).isRunning)

                    if intelligence.state(for: .digest).isRunning {
                        ProgressView().controlSize(.small)
                    }
                }
                if let status = intelligence.digestStatus {
                    Text(status)
                        .font(.caption2).foregroundStyle(.secondary)
                        .lineLimit(2)
                        .frame(maxWidth: .infinity, alignment: .leading)
                }
            }
            .padding(.horizontal, 12)
            .padding(.vertical, 10)

            Divider()
            HStack {
                Image(systemName: "internaldrive").font(.caption2)
                Text(library.storageLabel).font(.caption2)
                Spacer()
                Button {
                    appState.openDataFolder()
                } label: {
                    Image(systemName: "folder")
                        .font(.caption)
                }
                .buttonStyle(.plain)
                .help(l.t("settings.openDataFolder"))
            }
            .foregroundStyle(.secondary)
            .padding(.horizontal, 14)
            .padding(.vertical, 9)
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
        .navigationTitle(l.t("library.title"))
        .navigationSplitViewColumnWidth(
                min: MainWindowLayoutPolicy.sidebarMinWidth,
                ideal: MainWindowLayoutPolicy.sidebarIdealWidth,
                max: MainWindowLayoutPolicy.sidebarMaxWidth)
    }

    private var groupedRecordings: [(group: LibraryGroup, items: [Recording])] {
        LibraryGrouping.grouped(library.filteredRecordings, now: Date(), calendar: .current)
    }

    private func recordingRow(_ recording: Recording) -> some View {
        let iconColor = recording.kind.accentColor
        return HStack(spacing: 10) {
            ZStack {
                RoundedRectangle(cornerRadius: 7, style: .continuous)
                    .fill(iconColor.opacity(0.13))
                    .frame(width: 28, height: 28)
                Image(systemName: recording.kind.systemImage)
                    .font(.caption.weight(.semibold))
                    .foregroundStyle(iconColor)
            }
            VStack(alignment: .leading, spacing: 2) {
                Text(recording.title)
                    .font(.subheadline.weight(.medium))
                    .lineLimit(1)
                Text(Self.rowDate(recording.startedAt))
                    .font(.caption2.monospacedDigit())
                    .foregroundStyle(.secondary)
            }
            Spacer(minLength: 0)
            if recording.isFavorite {
                Image(systemName: "star.fill")
                    .font(.caption2)
                    .foregroundStyle(.orange)
            }
        }
        .padding(.vertical, 3)
    }

    private static func rowDate(_ date: Date) -> String {
        rowDateFormatter.string(from: date)
    }

    @ViewBuilder
    private func contextMenu(_ recording: Recording) -> some View {
        Button(l.t("action.rename")) { library.beginRename(recording) }
        Button(recording.isFavorite ? l.t("action.unfavorite")
                                     : l.t("action.favorite")) {
            library.toggleFavorite(recording)
        }
        // Export menu renders from the registry (blueprint §3.3):
        // top-level targets, then the audio submenu, in registry order.
        ForEach(ExportRegistry.topLevel) { target in
            Button(l.t(target.titleKey)) { library.export(target, recording: recording) }
        }
        Menu(l.t("action.exportAudio")) {
            ForEach(ExportRegistry.audioMenu) { target in
                Button(l.t(target.titleKey)) { library.export(target, recording: recording) }
            }
        }
        ForEach(ExportRegistry.topLevelAfterAudio) { target in
            Button(l.t(target.titleKey)) { library.export(target, recording: recording) }
        }
        Divider()
        Button(l.t("action.delete"), role: .destructive) {
            library.deletingRecording = recording
        }
    }

    private var selectionBinding: Binding<String?> {
        Binding(
            get: { library.selectedRecordingID },
            set: { library.select(id: $0) }
        )
    }
}
