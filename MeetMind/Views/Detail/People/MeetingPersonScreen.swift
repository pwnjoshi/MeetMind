import SwiftUI
import SwiftData

/// One person in one meeting (Figma P6d · Person).
///
/// Name (P6e), role, attendance (P6f), email and whether they receive the minutes; their voice with
/// "Reassign This Voice"; and the two removals: their lines (P6n) or the person (P6m blocks removal
/// while they still own actions or decisions).
@MainActor
struct MeetingPersonScreen: View {
    let meeting: Meeting
    let person: Speaker
    @Environment(\.dismiss) private var dismiss
    @Environment(\.modelContext) private var context
    @State private var store = MeetingRecordStore.shared
    @State private var player = VoiceSamplePlayer()
    @State private var openVoice: MeetingVoiceRow?
    @State private var editsEmail = false
    @State private var emailDraft = ""
    @State private var confirmsRedaction = false
    @State private var confirmsRemoval = false
    @State private var blockedOwnership: MeetingPersonOwnership?
    @State private var showsReassign = false
    @State private var errorMessage: String?

    private var record: MeetingRecordData { store.record(for: meeting.id) }
    private var firstName: String { MeetingRecordFormatting.firstName(person.name) }
    private var lineCount: Int { MeetingPeopleEditor.segments(of: person, in: meeting).count }

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 16) {
                header
                detailsCard
                voiceSection
                removalCard
            }
            .padding(.horizontal, 16)
            .padding(.bottom, 24)
        }
        .background(Color(uiColor: .systemGroupedBackground).ignoresSafeArea())
        .navigationBarTitleDisplayMode(.inline)
        .navigationDestination(isPresented: $editsName) {
            MeetingPersonNameScreen(meeting: meeting, person: person) { dismiss() }
        }
        .sheet(item: $openVoice) { row in
            MeetingVoiceSheet(meeting: meeting, row: row)
        }
        .sheet(isPresented: $showsReassign) {
            MeetingReassignWorkSheet(meeting: meeting, person: person)
        }
        .alert("Email", isPresented: $editsEmail) {
            TextField("name@example.com", text: $emailDraft)
                .keyboardType(.emailAddress)
                .textContentType(.emailAddress)
                .textInputAutocapitalization(.never)
            Button("Cancel", role: .cancel) {}
            Button("Save") { saveEmail() }
        } message: {
            Text("Used to send \(firstName) the minutes.")
        }
        .alert("Remove \(firstName)\u{2019}s Lines?", isPresented: $confirmsRedaction) {
            Button("Remove Lines", role: .destructive) {
                run { try MeetingPeopleEditor.redactLines(of: person, meeting: meeting, context: context, store: store) }
            }
            Button("Cancel", role: .cancel) {}
        } message: {
            Text("\(firstName)\u{2019}s \(lineCount == 1 ? "line becomes" : "\(lineCount) lines become") \u{201C}\(MeetingPeopleEditor.redactedLineText)\u{201D} in the transcript. This can\u{2019}t be undone. The recording itself is not changed.")
        }
        .alert("Reassign \(firstName)\u{2019}s Work First", isPresented: Binding(
            get: { blockedOwnership != nil }, set: { if !$0 { blockedOwnership = nil } })) {
            Button("Reassign\u{2026}") { showsReassign = true }
            Button("Cancel", role: .cancel) {}
        } message: {
            Text("\(firstName) owns \(blockedOwnership?.sentence ?? "work") in this meeting. Give them to someone else, then remove \(firstName).")
        }
        .alert("Remove \(firstName) From This Meeting?", isPresented: $confirmsRemoval) {
            Button("Remove", role: .destructive) { remove() }
            Button("Cancel", role: .cancel) {}
        } message: {
            Text("\(firstName) stays in your contacts and in other meetings.")
        }
        .recordErrorAlert("Could Not Update People", message: $errorMessage)
        .onDisappear { player.stop() }
    }

    @State private var editsName = false

    // MARK: Header

    private var header: some View {
        VStack(spacing: 6) {
            Text(person.initials)
                .font(.title2.weight(.semibold))
                .foregroundStyle(.white)
                .frame(width: 64, height: 64)
                .background(Color(hex: person.avatarColorHex), in: Circle())
                .accessibilityHidden(true)
            Text(person.name)
                .font(.title2.bold())
                .multilineTextAlignment(.center)
            Text("\(meeting.title) \u{00B7} \(meeting.createdAt.formatted(.dateTime.weekday(.abbreviated).day().month(.abbreviated)))")
                .font(.footnote)
                .foregroundStyle(.secondary)
                .multilineTextAlignment(.center)
        }
        .frame(maxWidth: .infinity)
        .padding(.top, 4)
    }

    // MARK: Details

    private var detailsCard: some View {
        let status = MeetingAttendanceBook.status(of: person, in: meeting, record: record)
        let chairID = MoMSidecarStore.shared.sidecar(for: meeting.id).chairpersonID
        let role = MeetingPeopleDirectory.roleTitle(for: person, chairID: chairID)
        return PeopleCard {
            Button { editsName = true } label: {
                detailRow("Name", value: person.name, accessory: "chevron.right")
            }
            .buttonStyle(.plain)
            PeopleRowDivider(leading: 16)
            Menu {
                ForEach(MeetingPeopleDirectory.roleChoices, id: \.self) { choice in
                    Button { setRole(choice) } label: {
                        if choice == role { Label(choice, systemImage: "checkmark") } else { Text(choice) }
                    }
                }
            } label: {
                detailRow("Role", value: role, accessory: "chevron.up.chevron.down")
            }
            .buttonStyle(.plain)
            PeopleRowDivider(leading: 16)
            Menu {
                Section {
                    ForEach(MeetingAttendance.presentChoices) { choice in attendanceButton(choice, current: status) }
                }
                Section {
                    ForEach(MeetingAttendance.absentChoices) { choice in attendanceButton(choice, current: status) }
                }
            } label: {
                detailRow("Attendance", value: status.label, accessory: "chevron.up.chevron.down")
            }
            .buttonStyle(.plain)
            PeopleRowDivider(leading: 16)
            Button {
                emailDraft = person.email ?? ""
                editsEmail = true
            } label: {
                let email = (person.email ?? "").trimmingCharacters(in: .whitespaces)
                detailRow("Email", value: email.isEmpty ? "Add" : email, valueIsAction: email.isEmpty)
            }
            .buttonStyle(.plain)
            PeopleRowDivider(leading: 16)
            Toggle("Receives Minutes", isOn: Binding(
                get: { record.receivesMinutes(person.id) },
                set: { on in run { try MeetingPeopleEditor.setReceivesMinutes(on, person: person, meeting: meeting, store: store) } }
            ))
            .tint(.green)
            .padding(.horizontal, 16)
            .frame(minHeight: 52)
        }
    }

    private func detailRow(_ title: String, value: String, accessory: String? = nil,
                           valueIsAction: Bool = false) -> some View {
        HStack(spacing: 8) {
            Text(title).font(.body).foregroundStyle(.primary)
            Spacer(minLength: 8)
            Text(value)
                .font(.body)
                .foregroundStyle(valueIsAction ? Theme.Colors.manentAccent : Color.secondary)
                .lineLimit(1)
            if let accessory {
                Image(systemName: accessory)
                    .font(.footnote.weight(.semibold))
                    .foregroundStyle(.tertiary)
                    .accessibilityHidden(true)
            }
        }
        .padding(.horizontal, 16)
        .frame(minHeight: 52)
        .contentShape(Rectangle())
        .accessibilityElement(children: .combine)
    }

    private func attendanceButton(_ choice: MeetingAttendance, current: MeetingAttendance) -> some View {
        Button {
            run {
                try MeetingAttendanceBook.set(choice, for: person, in: meeting, context: context, store: store)
                MeetingPeopleEditor.logChange("\(person.name) marked \(choice.label.lowercased())", meeting: meeting, store: store)
            }
        } label: {
            if choice == current { Label(choice.menuTitle, systemImage: "checkmark") } else { Text(choice.menuTitle) }
        }
    }

    // MARK: Voice

    @ViewBuilder
    private var voiceSection: some View {
        if let voice = MeetingPeopleEditor.voiceRow(for: person, in: meeting, record: record) {
            PeopleSectionTitle(text: "Voice")
            PeopleCard {
                if let sample = MeetingVoiceSamples.samples(for: voice, in: meeting, limit: 1).first {
                    PeopleClipRow(sample: sample, canPlay: meeting.resolvedAudioFileURL != nil,
                                  isPlaying: player.isPlaying(sample),
                                  caption: "\(voice.label) \u{00B7} \(voiceSummary(voice, in: meeting))") {
                        guard let url = meeting.resolvedAudioFileURL else { return }
                        player.toggle(sample, audioURL: url)
                    }
                    PeopleRowDivider(leading: 16)
                }
                Button { openVoice = voice } label: {
                    Text("Not \(firstName)? Reassign This Voice")
                        .font(.body)
                        .foregroundStyle(Theme.Colors.manentAccent)
                        .frame(maxWidth: .infinity, minHeight: 52, alignment: .leading)
                        .padding(.horizontal, 16)
                        .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
            }
        }
    }

    // MARK: Removal

    private var removalCard: some View {
        PeopleCard {
            if lineCount > 0 {
                PeopleActionRow(title: "Remove \(firstName)\u{2019}s Lines\u{2026}", role: .destructive) {
                    confirmsRedaction = true
                }
                PeopleRowDivider(leading: 16)
            }
            PeopleActionRow(title: "Remove From Meeting", role: .destructive) { requestRemoval() }
        }
    }

    private func requestRemoval() {
        let ownership = MeetingPeopleEditor.ownership(of: person, in: meeting, record: record)
        if !ownership.isEmpty {
            blockedOwnership = ownership
        } else if !MeetingPeopleEditor.canRemove(person, from: meeting) {
            errorMessage = MeetingPeopleError.spokeInMeeting(person.name).errorDescription
        } else {
            confirmsRemoval = true
        }
    }

    private func remove() {
        run {
            try MeetingPeopleEditor.removeAttendee(person, from: meeting, context: context)
            MeetingPeopleEditor.logChange("\(person.name) removed from the meeting", meeting: meeting, store: store)
            dismiss()
        }
    }

    // MARK: Edits

    private func setRole(_ role: String) {
        let sidecars = MoMSidecarStore.shared
        run {
            if role == "Chair" {
                try sidecars.update(meeting.id) { $0.chairpersonID = person.id.uuidString }
            } else {
                if sidecars.sidecar(for: meeting.id).chairpersonID == person.id.uuidString {
                    try sidecars.update(meeting.id) { $0.chairpersonID = nil }
                }
                try MeetingPeopleEditor.updatePerson(person, name: person.name, email: person.email, role: role,
                                                     meeting: meeting, context: context)
            }
        }
    }

    private func saveEmail() {
        run {
            try MeetingPeopleEditor.updatePerson(person, name: person.name, email: emailDraft, role: person.role,
                                                 meeting: meeting, context: context)
        }
    }

    private func run(_ action: () throws -> Void) {
        do { try action() } catch { errorMessage = error.localizedDescription }
    }
}

/// Edit a person's name, in this meeting only or everywhere (Figma P6e · Edit name).
@MainActor
struct MeetingPersonNameScreen: View {
    let meeting: Meeting
    let person: Speaker
    /// Called after a "This Meeting Only" rename, which replaces the person, so the person page closes.
    let onReplaced: () -> Void
    @Environment(\.dismiss) private var dismiss
    @Environment(\.modelContext) private var context
    @State private var store = MeetingRecordStore.shared
    @State private var name = ""
    @State private var everywhere = false
    @State private var errorMessage: String?
    @FocusState private var focused: Bool

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 12) {
                TextField("Name", text: $name)
                    .font(.body)
                    .textContentType(.name)
                    .submitLabel(.done)
                    .focused($focused)
                    .onSubmit(save)
                    .padding(.horizontal, 16)
                    .frame(minHeight: 52)
                    .background(Color(uiColor: .secondarySystemGroupedBackground),
                                in: RoundedRectangle(cornerRadius: 26, style: .continuous))
                PeopleSectionTitle(text: "Apply to")
                PeopleCard {
                    scopeRow("This Meeting Only", detail: nil, selected: !everywhere) { everywhere = false }
                    PeopleRowDivider(leading: 16)
                    scopeRow("Everywhere", detail: "Contacts and past meetings", selected: everywhere) { everywhere = true }
                }
                Text("\u{201C}This meeting only\u{201D} fixes a spelling or nickname in these minutes. \u{201C}Everywhere\u{201D} also updates the contact and every past meeting with \(MeetingRecordFormatting.firstName(person.name)).")
                    .font(.footnote)
                    .foregroundStyle(.secondary)
                    .padding(.horizontal, 16)
            }
            .padding(.horizontal, 16)
            .padding(.top, 8)
        }
        .background(Color(uiColor: .systemGroupedBackground).ignoresSafeArea())
        .navigationTitle("Name")
        .navigationBarTitleDisplayMode(.inline)
        .toolbar {
            ToolbarItem(placement: .confirmationAction) {
                PrepConfirmButton(isEnabled: !name.trimmingCharacters(in: .whitespaces).isEmpty) { save() }
            }
        }
        .recordErrorAlert("Could Not Rename", message: $errorMessage)
        .onAppear {
            name = person.name
            focused = true
        }
    }

    private func scopeRow(_ title: String, detail: String?, selected: Bool,
                          action: @escaping () -> Void) -> some View {
        Button(action: action) {
            HStack(spacing: 8) {
                Text(title).font(.body).foregroundStyle(.primary)
                Spacer(minLength: 8)
                if let detail { Text(detail).font(.subheadline).foregroundStyle(.secondary) }
                if selected {
                    Image(systemName: "checkmark")
                        .font(.body.weight(.semibold))
                        .foregroundStyle(Theme.Colors.manentAccent)
                }
            }
            .padding(.horizontal, 16)
            .frame(minHeight: 52)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityAddTraits(selected ? .isSelected : [])
    }

    private func save() {
        let trimmed = name.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty, trimmed != person.name else { dismiss(); return }
        do {
            if everywhere {
                let previous = person.name
                try MeetingPeopleEditor.updatePerson(person, name: trimmed, email: person.email, role: person.role,
                                                     meeting: meeting, context: context)
                MeetingPeopleEditor.logChange("\(previous) is now \(trimmed)", meeting: meeting, store: store)
                dismiss()
            } else {
                try MeetingPeopleEditor.renameInThisMeeting(person, to: trimmed, meeting: meeting,
                                                            context: context, store: store)
                onReplaced()
            }
        } catch {
            errorMessage = error.localizedDescription
        }
    }
}

/// Give everything a person owns in this meeting to someone else (from Figma P6m "Reassign…").
@MainActor
struct MeetingReassignWorkSheet: View {
    let meeting: Meeting
    let person: Speaker
    @Environment(\.dismiss) private var dismiss
    @Environment(\.modelContext) private var context
    @State private var store = MeetingRecordStore.shared
    @State private var errorMessage: String?

    var body: some View {
        NavigationStack {
            ScrollView {
                VStack(alignment: .leading, spacing: 12) {
                    Text("Actions and decisions \(MeetingRecordFormatting.firstName(person.name)) owns in this meeting move to the person you pick.")
                        .font(.footnote)
                        .foregroundStyle(.secondary)
                        .padding(.horizontal, 16)
                    PeopleCard {
                        let others = meeting.namedAttendees.filter { $0.id != person.id }
                        ForEach(Array(others.enumerated()), id: \.element.id) { index, other in
                            if index > 0 { PeopleRowDivider() }
                            Button { reassign(to: other) } label: {
                                MeetingPersonRow(initials: other.initials, colorHex: other.avatarColorHex,
                                                 name: other.name, detail: other.role ?? "Member", showsChevron: false)
                            }
                            .buttonStyle(.plain)
                        }
                    }
                }
                .padding(.horizontal, 16)
                .padding(.top, 8)
            }
            .background(Color(uiColor: .systemGroupedBackground).ignoresSafeArea())
            .navigationTitle("Reassign Work")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) { PrepCloseButton { dismiss() } }
            }
            .recordErrorAlert("Could Not Reassign", message: $errorMessage)
        }
        .presentationDetents([.medium, .large])
    }

    private func reassign(to other: Speaker) {
        do {
            try MeetingPeopleEditor.reassignWork(from: person, to: other, meeting: meeting, context: context, store: store)
            dismiss()
        } catch {
            errorMessage = error.localizedDescription
        }
    }
}

/// Name a voice as someone new, with their email, role and how they attended (Figma P6b · New guest).
@MainActor
struct MeetingNewPersonSheet: View {
    let meeting: Meeting
    /// The voice being named, or nil when adding someone who did not speak.
    let voice: MeetingVoiceRow?
    /// A name to start with, such as the one the meeting addressed this voice by.
    var suggestedName: String = ""
    let onSaved: () -> Void
    @Environment(\.dismiss) private var dismiss
    @Environment(\.modelContext) private var context
    @State private var store = MeetingRecordStore.shared
    @State private var name = ""
    @State private var email = ""
    @State private var role = "Guest"
    @State private var attendance: MeetingAttendance = .phone
    @State private var errorMessage: String?

    var body: some View {
        NavigationStack {
            ScrollView {
                VStack(alignment: .leading, spacing: 12) {
                    PeopleCard {
                        field("Name", text: $name, content: .name)
                        PeopleRowDivider(leading: 16)
                        field("Email", text: $email, content: .emailAddress)
                    }
                    PeopleCard {
                        pickerRow("Role", selection: role) {
                            ForEach(MeetingPeopleDirectory.roleChoices.filter { $0 != "Chair" }, id: \.self) { choice in
                                Button(choice) { role = choice }
                            }
                        }
                        PeopleRowDivider(leading: 16)
                        pickerRow("Attended", selection: attendance.label) {
                            ForEach(MeetingAttendance.presentChoices) { choice in
                                Button(choice.menuTitle) { attendance = choice }
                            }
                        }
                        if let voice {
                            PeopleRowDivider(leading: 16)
                            HStack {
                                Text("Voice").font(.body)
                                Spacer(minLength: 8)
                                Text("\(voice.label) \u{00B7} \(voice.segmentIDs.count == 1 ? "1 line" : "\(voice.segmentIDs.count) lines")")
                                    .font(.body)
                                    .foregroundStyle(.secondary)
                            }
                            .padding(.horizontal, 16)
                            .frame(minHeight: 52)
                        }
                    }
                    Text(footnote)
                        .font(.footnote)
                        .foregroundStyle(.secondary)
                        .padding(.horizontal, 16)
                }
                .padding(.horizontal, 16)
                .padding(.top, 8)
            }
            .background(Color(uiColor: .systemGroupedBackground).ignoresSafeArea())
            .navigationTitle("New Person")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) { PrepCloseButton { dismiss() } }
                ToolbarItem(placement: .confirmationAction) {
                    PrepConfirmButton(isEnabled: !name.trimmingCharacters(in: .whitespaces).isEmpty) { save() }
                }
            }
            .recordErrorAlert("Could Not Add Person", message: $errorMessage)
            .onAppear { if name.isEmpty { name = suggestedName } }
        }
    }

    private var footnote: String {
        let first = name.isEmpty ? "this person" : MeetingRecordFormatting.firstName(name)
        let voicePart = voice.map { "\($0.label)\u{2019}s lines will show \(first)\u{2019}s name. " } ?? ""
        return voicePart + "Add an email to send \(first) the minutes; without one, \(first) is listed but not sent anything."
    }

    private func field(_ title: String, text: Binding<String>, content: UITextContentType) -> some View {
        HStack(spacing: 8) {
            Text(title).font(.body)
            TextField(title == "Email" ? "Optional" : "Required", text: text)
                .multilineTextAlignment(.trailing)
                .textContentType(content)
                .keyboardType(content == .emailAddress ? .emailAddress : .default)
                .textInputAutocapitalization(content == .emailAddress ? .never : .words)
        }
        .padding(.horizontal, 16)
        .frame(minHeight: 52)
    }

    private func pickerRow<Items: View>(_ title: String, selection: String,
                                        @ViewBuilder items: () -> Items) -> some View {
        HStack {
            Text(title).font(.body)
            Spacer(minLength: 8)
            Menu {
                items()
            } label: {
                HStack(spacing: 4) {
                    Text(selection)
                    Image(systemName: "chevron.up.chevron.down").font(.footnote)
                }
                .foregroundStyle(.secondary)
                .frame(minHeight: 44)
            }
        }
        .padding(.horizontal, 16)
        .frame(minHeight: 52)
    }

    private func save() {
        do {
            let person: Speaker
            if let voice {
                try MeetingPeopleEditor.rename(voice, to: name, meeting: meeting, context: context, store: store)
                guard let named = meeting.namedAttendees.first(where: {
                    MeetingPeopleEditor.sameName($0.name, name)
                }) else { throw MeetingPeopleError.missingTarget }
                person = named
                try MeetingPeopleEditor.updatePerson(person, name: person.name,
                                                     email: (person.email ?? "").isEmpty ? email : person.email,
                                                     role: (person.role ?? "").isEmpty ? role : person.role,
                                                     meeting: meeting, context: context)
                MeetingPeopleEditor.logChange("\(voice.label) is now \(person.name) (\(role.lowercased()))",
                                              meeting: meeting, store: store)
            } else {
                person = try MeetingPeopleEditor.addNewAttendee(name: name, email: email, role: role,
                                                                meeting: meeting, context: context)
            }
            try MeetingAttendanceBook.set(attendance, for: person, in: meeting, context: context, store: store)
            dismiss()
            onSaved()
        } catch {
            errorMessage = error.localizedDescription
        }
    }
}
