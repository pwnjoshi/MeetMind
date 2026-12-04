import SwiftUI
import SwiftData

/// One detected voice (Figma P6a · Voice · Speaker 6).
///
/// Listen to its clips, say who it is (P6g asks before assigning), or fix it: merge it with another
/// voice (P6h), split it into two people (P6i), take it out of the meeting (P6j) or keep it unknown.
@MainActor
struct MeetingVoiceSheet: View {
    let meeting: Meeting
    let row: MeetingVoiceRow
    @Environment(\.dismiss) private var dismiss
    @Environment(\.modelContext) private var context
    @State private var store = MeetingRecordStore.shared
    @State private var player = VoiceSamplePlayer()
    @State private var pendingAssignee: Speaker?
    @State private var confirmsRemoval = false
    @State private var showsNewPerson = false
    /// The name "Someone new" opens with: empty, or the suggested name.
    @State private var newPersonName = ""
    @State private var errorMessage: String?

    private var samples: [MeetingVoiceSample] { MeetingVoiceSamples.samples(for: row, in: meeting) }

    /// Named attendees other than the one this voice already belongs to.
    private var people: [Speaker] {
        meeting.namedAttendees.filter { $0.id != row.assignedPersonID }
    }

    var body: some View {
        NavigationStack {
            ScrollView {
                VStack(alignment: .leading, spacing: 12) {
                    listenSection
                    whoSection
                    fixSection
                }
                .padding(.horizontal, 16)
                .padding(.bottom, 24)
            }
            .background(Color(uiColor: .systemGroupedBackground).ignoresSafeArea())
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .principal) {
                    VStack(spacing: 0) {
                        Text(row.label).font(.headline)
                        Text(voiceSummary(row, in: meeting)).font(.caption).foregroundStyle(.secondary)
                    }
                    .accessibilityElement(children: .combine)
                }
                ToolbarItem(placement: .cancellationAction) {
                    PrepCloseButton { close() }
                }
            }
            .navigationDestination(for: Fix.self) { fix in
                switch fix {
                case .merge: MeetingVoiceMergeScreen(meeting: meeting, row: row) { close() }
                case .split: MeetingVoiceSplitScreen(meeting: meeting, row: row) { close() }
                }
            }
            .sheet(isPresented: $showsNewPerson) {
                MeetingNewPersonSheet(meeting: meeting, voice: row, suggestedName: newPersonName) { close() }
            }
            .alert(assignTitle, isPresented: Binding(get: { pendingAssignee != nil },
                                                     set: { if !$0 { pendingAssignee = nil } })) {
                Button("Assign") { assign(includeWork: true) }
                Button("Assign Lines Only") { assign(includeWork: false) }
                Button("Cancel", role: .cancel) { pendingAssignee = nil }
            } message: {
                Text(assignMessage)
            }
            .alert("Not Part of the Meeting?", isPresented: $confirmsRemoval) {
                Button("Remove Lines", role: .destructive) { removeVoice() }
                Button("Cancel", role: .cancel) {}
            } message: {
                Text("\(row.label)\u{2019}s \(lineCountText) are removed from the transcript. The recording itself is kept.")
            }
            .recordErrorAlert("Could Not Update People", message: $errorMessage)
            .onDisappear { player.stop() }
        }
        .tint(Theme.Colors.manentAccent)
    }

    private enum Fix: Hashable { case merge, split }

    private var lineCountText: String {
        row.segmentIDs.count == 1 ? "1 line" : "\(row.segmentIDs.count) lines"
    }

    // MARK: Sections

    @ViewBuilder
    private var listenSection: some View {
        PeopleSectionTitle(text: "Listen")
        PeopleCard {
            if samples.isEmpty {
                Text("No clear clip of this voice to play.")
                    .font(.subheadline)
                    .foregroundStyle(.secondary)
                    .frame(maxWidth: .infinity, minHeight: 52, alignment: .leading)
                    .padding(.horizontal, 16)
            }
            ForEach(Array(samples.enumerated()), id: \.element.id) { index, sample in
                if index > 0 { PeopleRowDivider(leading: 60) }
                PeopleClipRow(sample: sample, canPlay: meeting.resolvedAudioFileURL != nil,
                              isPlaying: player.isPlaying(sample)) {
                    guard let url = meeting.resolvedAudioFileURL else { return }
                    player.toggle(sample, audioURL: url)
                }
            }
        }
    }

    /// Who was addressed by name right before this voice spoke, offered for a voice nobody has named yet.
    private var suggestion: String? {
        row.assignedPersonID == nil ? MeetingVoiceChecks.suggestedName(for: row, in: meeting) : nil
    }

    @ViewBuilder
    private var suggestionRow: some View {
        if let name = suggestion {
            let existing = meeting.namedAttendees.first { person in
                person.id != row.assignedPersonID
                    && MeetingRecordFormatting.firstName(person.name).lowercased() == name.lowercased()
            }
            Button {
                if let existing {
                    pendingAssignee = existing
                } else {
                    newPersonName = name
                    showsNewPerson = true
                }
            } label: {
                HStack(spacing: 12) {
                    Image(systemName: "sparkles")
                        .font(.footnote.weight(.bold))
                        .foregroundStyle(.white)
                        .frame(width: 32, height: 32)
                        .background(Color.orange, in: Circle())
                        .accessibilityHidden(true)
                    VStack(alignment: .leading, spacing: 2) {
                        Text("Suggested: \(existing?.name ?? name)").font(.body).foregroundStyle(.primary)
                        Text("Addressed by name just before this voice spoke").font(.footnote).foregroundStyle(.secondary)
                    }
                    Spacer(minLength: 8)
                    Image(systemName: "chevron.right").font(.footnote.weight(.semibold)).foregroundStyle(.tertiary)
                }
                .padding(.horizontal, 16)
                .frame(minHeight: 60)
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .accessibilityHint(existing == nil ? "Adds \(name) to the meeting with this voice" : "Assigns this voice to \(name)")
            PeopleRowDivider()
        }
    }

    @ViewBuilder
    private var whoSection: some View {
        PeopleSectionTitle(text: "Who is this?")
        PeopleCard {
            suggestionRow
            Button {
                newPersonName = ""
                showsNewPerson = true
            } label: {
                HStack(spacing: 12) {
                    Image(systemName: "plus")
                        .font(.footnote.weight(.bold))
                        .foregroundStyle(.white)
                        .frame(width: 32, height: 32)
                        .background(Theme.Colors.manentAccent, in: Circle())
                        .accessibilityHidden(true)
                    VStack(alignment: .leading, spacing: 2) {
                        Text("Someone new\u{2026}").font(.body).foregroundStyle(.primary)
                        Text("Add as a guest, e.g. a vendor on the phone").font(.footnote).foregroundStyle(.secondary)
                    }
                    Spacer(minLength: 8)
                    Image(systemName: "chevron.right").font(.footnote.weight(.semibold)).foregroundStyle(.tertiary)
                }
                .padding(.horizontal, 16)
                .frame(minHeight: 60)
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            let record = store.record(for: meeting.id)
            ForEach(people, id: \.id) { person in
                PeopleRowDivider()
                Button { pendingAssignee = person } label: {
                    MeetingPersonRow(initials: person.initials, colorHex: person.avatarColorHex, name: person.name,
                                     detail: MeetingPeopleDirectory.roleTitle(for: person, chairID: nil) + " \u{00B7} "
                                        + MeetingAttendanceBook.status(of: person, in: meeting, record: record).label)
                }
                .buttonStyle(.plain)
                .accessibilityHint("Assigns this voice to \(person.name)")
            }
        }
    }

    @ViewBuilder
    private var fixSection: some View {
        PeopleSectionTitle(text: "Fix this voice")
        PeopleCard {
            NavigationLink(value: Fix.merge) {
                PeopleActionLabel(title: "Merge With Another Voice")
            }
            .buttonStyle(.plain)
            PeopleRowDivider(leading: 16)
            NavigationLink(value: Fix.split) {
                PeopleActionLabel(title: "Split Into Two People")
            }
            .buttonStyle(.plain)
            .disabled(row.segmentIDs.count < 2)
            PeopleRowDivider(leading: 16)
            PeopleActionRow(title: "Not Part of the Meeting", role: .destructive) { confirmsRemoval = true }
            if row.assignedPersonID != nil {
                PeopleRowDivider(leading: 16)
                PeopleActionRow(title: "Keep as Unknown") {
                    run { try MeetingPeopleEditor.keepUnknown(row, meeting: meeting, context: context, store: store) }
                }
            }
        }
    }

    // MARK: Assign

    private var assignTitle: String {
        guard let person = pendingAssignee else { return "" }
        return "Assign \(row.label) to \(person.name)?"
    }

    private var assignMessage: String {
        guard let person = pendingAssignee else { return "" }
        let effects = MeetingPeopleEditor.assignmentEffects(of: row, to: person, in: meeting)
        let first = MeetingRecordFormatting.firstName(person.name)
        return "These will show \(first):\n" + effects.map { "\u{2022} \($0)" }.joined(separator: "\n")
    }

    private func assign(includeWork: Bool) {
        guard let person = pendingAssignee else { return }
        pendingAssignee = nil
        run {
            try MeetingPeopleEditor.assign(row, to: person, meeting: meeting, context: context,
                                           store: store, includeWork: includeWork)
            MeetingPeopleEditor.logChange("\(row.label) is now \(person.name)", meeting: meeting, store: store)
            close()
        }
    }

    private func removeVoice() {
        run {
            try MeetingPeopleEditor.removeVoice(row, meeting: meeting, context: context, store: store)
            close()
        }
    }

    private func close() {
        player.stop()
        dismiss()
    }

    private func run(_ action: () throws -> Void) {
        do { try action() } catch { errorMessage = error.localizedDescription }
    }
}

/// Label of a pushed fix row: title and chevron.
struct PeopleActionLabel: View {
    let title: String

    var body: some View {
        HStack {
            Text(title).font(.body).foregroundStyle(.primary)
            Spacer(minLength: 8)
            Image(systemName: "chevron.right")
                .font(.footnote.weight(.semibold))
                .foregroundStyle(.tertiary)
                .accessibilityHidden(true)
        }
        .padding(.horizontal, 16)
        .frame(minHeight: 52)
        .contentShape(Rectangle())
    }
}

/// Pick the voice this one belongs to (Figma P6h · Merge voices).
@MainActor
struct MeetingVoiceMergeScreen: View {
    let meeting: Meeting
    let row: MeetingVoiceRow
    let onDone: () -> Void
    @Environment(\.modelContext) private var context
    @State private var store = MeetingRecordStore.shared
    @State private var selection: String?
    @State private var errorMessage: String?

    /// Other voices: unnamed ones and people who spoke.
    private var targets: [MeetingVoiceRow] {
        let record = store.record(for: meeting.id)
        var rows = MeetingPeopleEditor.voices(in: meeting, record: record).filter { $0.id != row.id }
        for person in meeting.namedAttendees where person.id != row.assignedPersonID {
            guard !rows.contains(where: { $0.assignedPersonID == person.id }),
                  let voice = MeetingPeopleEditor.voiceRow(for: person, in: meeting, record: record) else { continue }
            rows.append(voice)
        }
        return rows.sorted {
            MeetingVoiceSamples.stats(for: $0, in: meeting).talkTime > MeetingVoiceSamples.stats(for: $1, in: meeting).talkTime
        }
    }

    var body: some View {
        let targets = self.targets
        ScrollView {
            VStack(alignment: .leading, spacing: 12) {
                Text("Pick the voice \(row.label) belongs to. Use this when one person was split into two, for example after moving to the phone.")
                    .font(.footnote)
                    .foregroundStyle(.secondary)
                    .padding(.horizontal, 16)
                PeopleSectionTitle(text: "Voices")
                PeopleCard {
                    if targets.isEmpty {
                        Text("There is no other voice in this meeting.")
                            .font(.subheadline)
                            .foregroundStyle(.secondary)
                            .frame(maxWidth: .infinity, minHeight: 52, alignment: .leading)
                            .padding(.horizontal, 16)
                    }
                    ForEach(Array(targets.enumerated()), id: \.element.id) { index, target in
                        if index > 0 { PeopleRowDivider() }
                        Button { selection = target.id } label: { targetRow(target) }
                            .buttonStyle(.plain)
                            .accessibilityAddTraits(selection == target.id ? .isSelected : [])
                    }
                }
                if let chosen = targets.first(where: { $0.id == selection }) {
                    Text("Merging moves all \(row.segmentIDs.count == 1 ? "1 line" : "\(row.segmentIDs.count) lines") to \(name(of: chosen)). You can split them again later.")
                        .font(.footnote)
                        .foregroundStyle(.secondary)
                        .padding(.horizontal, 16)
                }
            }
            .padding(.horizontal, 16)
            .padding(.bottom, 24)
        }
        .background(Color(uiColor: .systemGroupedBackground).ignoresSafeArea())
        .navigationTitle("Merge \(row.label)")
        .navigationBarTitleDisplayMode(.inline)
        .toolbar {
            ToolbarItem(placement: .confirmationAction) {
                PrepConfirmButton(isEnabled: selection != nil) { merge(into: targets) }
            }
        }
        .recordErrorAlert("Could Not Merge", message: $errorMessage)
    }

    private func name(of target: MeetingVoiceRow) -> String {
        meeting.participants.first { $0.id == target.assignedPersonID }?.name ?? target.label
    }

    private func targetRow(_ target: MeetingVoiceRow) -> some View {
        let person = meeting.participants.first { $0.id == target.assignedPersonID }
        let stats = MeetingVoiceSamples.stats(for: target, in: meeting)
        return HStack(spacing: 12) {
            MeetingPersonRow(initials: person?.initials ?? "?", colorHex: person?.avatarColorHex ?? "#8E8E93",
                             name: person?.name ?? target.label, detail: stats.talkTimeText, showsChevron: false)
            Image(systemName: selection == target.id ? "checkmark.circle.fill" : "circle")
                .font(.title3)
                .foregroundStyle(selection == target.id ? Theme.Colors.manentAccent : Color.secondary)
                .padding(.trailing, 16)
                .accessibilityHidden(true)
        }
    }

    private func merge(into targets: [MeetingVoiceRow]) {
        guard let target = targets.first(where: { $0.id == selection }) else { return }
        do {
            try MeetingPeopleEditor.merge(row, into: target, meeting: meeting, context: context, store: store)
            MeetingPeopleEditor.logChange("\(row.label) merged into \(name(of: target))", meeting: meeting, store: store)
            onDone()
        } catch {
            errorMessage = error.localizedDescription
        }
    }
}

/// Tick the lines said by someone else and choose who (Figma P6i · Split voice).
@MainActor
struct MeetingVoiceSplitScreen: View {
    let meeting: Meeting
    let row: MeetingVoiceRow
    /// A person to offer as the owner of the ticked lines even if they are not in the meeting yet (the name the
    /// meeting addressed). Choosing it adds them, reusing someone with that name from other meetings.
    var suggestedName: String? = nil
    /// Lines ticked when the screen opens.
    var initiallyTicked: [UUID] = []
    let onDone: () -> Void
    @Environment(\.modelContext) private var context
    @State private var store = MeetingRecordStore.shared
    @State private var player = VoiceSamplePlayer()
    @State private var ticked = Set<UUID>()
    @State private var owner: Speaker?
    /// True when the ticked lines go to `suggestedName`, who is added to the meeting on Move.
    @State private var ownerIsSuggested = false
    @State private var errorMessage: String?

    /// The attendee already called `suggestedName`, if any.
    private var suggestedAttendee: Speaker? {
        guard let suggestedName else { return nil }
        return meeting.namedAttendees.first {
            MeetingRecordFormatting.firstName($0.name).lowercased() == suggestedName.lowercased()
        }
    }

    /// Every line of the voice, as playable clips.
    private var lines: [MeetingVoiceSample] {
        let ids = Set(row.segmentIDs)
        return meeting.orderedTranscriptSegments.filter { ids.contains($0.id) }.map {
            MeetingVoiceSample(id: $0.id, startTime: $0.startTime, endTime: $0.endTime, text: $0.text)
        }
    }

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 12) {
                Text(suggestedName.map { "The ticked lines followed a question to \($0). Listen, untick any that are not "
                                          + "theirs, and move the rest." }
                     ?? "Tick the lines said by a second person. Use this when two people were heard as one voice.")
                    .font(.footnote)
                    .foregroundStyle(.secondary)
                    .padding(.horizontal, 16)
                PeopleSectionTitle(text: "Lines")
                PeopleCard {
                    ForEach(Array(lines.enumerated()), id: \.element.id) { index, line in
                        if index > 0 { PeopleRowDivider() }
                        HStack(spacing: 0) {
                            PeopleClipRow(sample: line, canPlay: meeting.resolvedAudioFileURL != nil,
                                          isPlaying: player.isPlaying(line)) {
                                guard let url = meeting.resolvedAudioFileURL else { return }
                                player.toggle(line, audioURL: url)
                            }
                            Button { toggle(line.id) } label: {
                                Image(systemName: ticked.contains(line.id) ? "checkmark.circle.fill" : "circle")
                                    .font(.title3)
                                    .foregroundStyle(ticked.contains(line.id) ? Theme.Colors.manentAccent : Color.secondary)
                                    .frame(width: 44, height: 44)
                            }
                            .buttonStyle(.borderless)
                            .padding(.trailing, 8)
                            .accessibilityLabel(ticked.contains(line.id) ? "Ticked" : "Not ticked")
                        }
                    }
                }
                PeopleCard {
                    HStack {
                        Text("Ticked lines belong to").font(.body)
                        Spacer(minLength: 8)
                        Menu {
                            if let suggestedName, suggestedAttendee == nil {
                                Button("\(suggestedName) (new)", systemImage: "person.badge.plus") {
                                    owner = nil
                                    ownerIsSuggested = true
                                }
                            }
                            ForEach(meeting.namedAttendees.filter { $0.id != row.assignedPersonID }, id: \.id) { person in
                                Button(person.name) {
                                    owner = person
                                    ownerIsSuggested = false
                                }
                            }
                        } label: {
                            HStack(spacing: 4) {
                                Text(owner?.name ?? (ownerIsSuggested ? suggestedName : nil) ?? "Choose")
                                Image(systemName: "chevron.up.chevron.down").font(.footnote)
                            }
                            .foregroundStyle(.secondary)
                            .frame(minHeight: 44)
                        }
                    }
                    .padding(.horizontal, 16)
                    .frame(minHeight: 52)
                }
            }
            .padding(.horizontal, 16)
            .padding(.bottom, 24)
        }
        .background(Color(uiColor: .systemGroupedBackground).ignoresSafeArea())
        .navigationTitle(suggestedName.map { "Lines for \($0)" } ?? "Split \(row.label)")
        .navigationBarTitleDisplayMode(.inline)
        .toolbar {
            ToolbarItem(placement: .confirmationAction) {
                PrepConfirmButton(isEnabled: !ticked.isEmpty && (owner != nil || ownerIsSuggested)) { split() }
            }
        }
        .recordErrorAlert("Could Not Split", message: $errorMessage)
        .onAppear {
            if ticked.isEmpty { ticked = Set(initiallyTicked) }
            if owner == nil, !ownerIsSuggested, suggestedName != nil {
                if let existing = suggestedAttendee { owner = existing } else { ownerIsSuggested = true }
            }
        }
        .onDisappear { player.stop() }
    }

    private func toggle(_ id: UUID) {
        if ticked.contains(id) { ticked.remove(id) } else { ticked.insert(id) }
    }

    private func split() {
        do {
            let person: Speaker
            if let owner {
                person = owner
            } else if ownerIsSuggested, let suggestedName {
                // Adds them to the meeting, reusing a person of that name from other meetings.
                person = try MeetingPeopleEditor.addNewAttendee(name: suggestedName, email: nil, role: nil,
                                                                meeting: meeting, context: context)
            } else {
                return
            }
            try MeetingPeopleEditor.split(Array(ticked), of: row, to: person, meeting: meeting,
                                          context: context, store: store)
            onDone()
        } catch {
            errorMessage = error.localizedDescription
        }
    }
}
