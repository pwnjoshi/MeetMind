import SwiftUI
import SwiftData

/// "People" for one meeting (Figma P6 · People in this meeting, P6c, P6l).
///
/// Attendance and voices are kept apart: a person can attend without speaking, and a voice can be
/// named later. Unknown voices come first, then who spoke, who attended silently and who was not there.
/// Tapping a person opens `MeetingPersonScreen`; tapping a voice opens `MeetingVoiceSheet`.
@MainActor
struct MeetingPeopleScreen: View {
    let meeting: Meeting
    /// True when shown in a sheet rather than pushed, so the screen needs its own close button.
    var showsCloseButton = false
    @Environment(\.dismiss) private var dismiss
    @Environment(SettingsViewModel.self) private var settings
    @State private var store = MeetingRecordStore.shared
    @State private var openVoice: MeetingVoiceRow?
    /// Pushed with `navigationDestination(item:)`: the Meetings stack is bound to a typed path,
    /// so value-based links of another type cannot be pushed onto it.
    @State private var openPerson: Speaker?
    @State private var showsAddPeople = false

    private var directory: MeetingPeopleDirectory {
        MeetingPeopleDirectory(meeting: meeting, record: store.record(for: meeting.id))
    }

    var body: some View {
        let directory = self.directory
        let shared = MeetingVoiceChecks.sharedNames(in: meeting, record: store.record(for: meeting.id))
        ScrollView {
            VStack(alignment: .leading, spacing: 12) {
                header
                ForEach(shared, id: \.personID) { item in
                    sharedNameBanner(item)
                }
                if !directory.unknownVoices.isEmpty {
                    unnamedBanner(count: directory.unknownVoices.count, first: directory.unknownVoices[0])
                    PeopleSectionTitle(text: directory.unknownVoices.count == 1 ? "Unknown voice" : "Unknown voices")
                    PeopleCard {
                        ForEach(Array(directory.unknownVoices.enumerated()), id: \.element.id) { index, row in
                            if index > 0 { PeopleRowDivider() }
                            Button { openVoice = row } label: {
                                MeetingPersonRow(initials: "?", colorHex: "#8E8E93", name: row.label,
                                                 detail: voiceSummary(row, in: meeting),
                                                 trailing: "Name", trailingIsAction: true)
                            }
                            .buttonStyle(.plain)
                            .accessibilityHint("Name this voice")
                        }
                    }
                }
                group("Spoke", directory.spoke)
                group("Attended, didn\u{2019}t speak", directory.silent)
                group("Not there", directory.away)
                if meeting.namedAttendees.isEmpty && directory.unknownVoices.isEmpty {
                    Text("No one added yet. Add the people who were there, even if they did not speak.")
                        .font(.subheadline)
                        .foregroundStyle(.secondary)
                        .padding(.horizontal, 4)
                }
                Text("Attendance and voices are separate: someone can be here without speaking, and a voice can be named later.")
                    .font(.footnote)
                    .foregroundStyle(.secondary)
                    .padding(.horizontal, 16)
                    .padding(.top, 4)
            }
            .padding(.horizontal, 16)
            .padding(.bottom, 24)
        }
        .background(Color(uiColor: .systemGroupedBackground).ignoresSafeArea())
        .navigationBarTitleDisplayMode(.inline)
        .toolbar {
            if showsCloseButton {
                ToolbarItem(placement: .cancellationAction) {
                    PrepCloseButton { dismiss() }
                }
            }
            ToolbarItem(placement: .primaryAction) {
                Button("Add People", systemImage: "plus") { showsAddPeople = true }
                    .labelStyle(.iconOnly)
            }
        }
        .navigationDestination(item: $openPerson) { person in
            MeetingPersonScreen(meeting: meeting, person: person)
        }
        .sheet(item: $openVoice) { row in
            MeetingVoiceSheet(meeting: meeting, row: row)
        }
        .sheet(isPresented: $showsAddPeople) {
            MeetingAddPersonSheet(meeting: meeting)
                .presentationDetents([.large])
                .presentationDragIndicator(.visible)
        }
    }

    private var header: some View {
        VStack(alignment: .leading, spacing: 4) {
            Text("People")
                .font(.largeTitle.bold())
                .accessibilityAddTraits(.isHeader)
            Text(subtitle)
                .font(.subheadline)
                .foregroundStyle(.secondary)
        }
        .padding(.horizontal, 4)
    }

    /// "Design review · Thu 12 Nov · 45 min".
    private var subtitle: String {
        var parts = [meeting.title, meeting.createdAt.formatted(.dateTime.weekday(.abbreviated).day().month(.abbreviated))]
        if meeting.duration >= 30 { parts.append("\(max(1, Int((meeting.duration / 60).rounded()))) min") }
        return parts.joined(separator: " \u{00B7} ")
    }

    private func unnamedBanner(count: Int, first: MeetingVoiceRow) -> some View {
        Button { openVoice = first } label: {
            VStack(alignment: .leading, spacing: 2) {
                Text(count == 1 ? "1 voice isn\u{2019}t named yet" : "\(count) voices aren\u{2019}t named yet")
                    .font(.subheadline.weight(.semibold))
                    .foregroundStyle(.primary)
                Text("Name it so the minutes show who said what.")
                    .font(.footnote)
                    .foregroundStyle(.secondary)
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            .padding(.horizontal, 16)
            .padding(.vertical, 12)
            .background(Theme.Colors.manentAccent.opacity(0.09),
                        in: RoundedRectangle(cornerRadius: 22, style: .continuous))
        }
        .buttonStyle(.plain)
    }

    /// "Garima has 2 voices": one person rarely speaks in two voices, so one of them is probably someone else.
    private func sharedNameBanner(_ item: MeetingVoiceChecks.SharedName) -> some View {
        Button { openVoice = item.suspect } label: {
            HStack(spacing: 12) {
                Image(systemName: "person.2.badge.gearshape")
                    .font(.title3)
                    .foregroundStyle(.orange)
                    .accessibilityHidden(true)
                VStack(alignment: .leading, spacing: 2) {
                    Text("\(MeetingRecordFormatting.firstName(item.name)) has \(item.voiceCount) voices")
                        .font(.subheadline.weight(.semibold))
                        .foregroundStyle(.primary)
                    Text("If one of them is someone else, listen to it and give it the right name.")
                        .font(.footnote)
                        .foregroundStyle(.secondary)
                }
                Spacer(minLength: 4)
                Image(systemName: "chevron.right")
                    .font(.footnote.weight(.semibold))
                    .foregroundStyle(.tertiary)
                    .accessibilityHidden(true)
            }
            .padding(.horizontal, 16)
            .padding(.vertical, 12)
            .background(Color.orange.opacity(0.1), in: RoundedRectangle(cornerRadius: 22, style: .continuous))
        }
        .buttonStyle(.plain)
        .accessibilityHint("Opens the voice with fewer lines")
    }

    @ViewBuilder
    private func group(_ title: String, _ people: [MeetingPeopleDirectory.Person]) -> some View {
        if !people.isEmpty {
            PeopleSectionTitle(text: "\(title) \u{00B7} \(people.count)")
            PeopleCard {
                ForEach(Array(people.enumerated()), id: \.element.id) { index, person in
                    if index > 0 { PeopleRowDivider() }
                    Button { openPerson = person.speaker } label: {
                        personRow(person)
                    }
                    .buttonStyle(.plain)
                }
            }
        }
    }

    private func personRow(_ person: MeetingPeopleDirectory.Person) -> some View {
        let record = store.record(for: meeting.id)
        let wantsMinutes = record.receivesMinutes(person.id)
        let missingEmail = wantsMinutes && person.attendance.isPresent
            && (person.speaker.email ?? "").trimmingCharacters(in: .whitespaces).isEmpty
            && person.speaker.name != settings.userProfile?.name
        return MeetingPersonRow(initials: person.speaker.initials, colorHex: person.speaker.avatarColorHex,
                                name: person.speaker.name, detail: person.detail,
                                trailing: missingEmail ? "No email" : person.talkTimeText,
                                trailingIsWarning: missingEmail)
    }
}
