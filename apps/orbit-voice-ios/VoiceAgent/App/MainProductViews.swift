import SwiftUI

struct FamilyHubView: View {
    @State private var profiles: [OrbitFamilyProfile] = []
    @State private var messages: [OrbitFamilyMessage] = []
    @State private var isLoading = true
    @State private var error: Error?

    var body: some View {
        List {
                Section {
                    if let error {
                        VStack(alignment: .leading, spacing: 8) {
                            Label("Не вдалося завантажити сімейні дані", systemImage: "exclamationmark.triangle")
                            Text(error.localizedDescription).font(.footnote).foregroundStyle(.secondary)
                            Button("Повторити") { Task { await load() } }
                        }
                    } else if profiles.isEmpty && !isLoading {
                        ContentUnavailableView("Профілів ще немає", systemImage: "person.3", description: Text("Коли профілі будуть доступні, вони з’являться тут."))
                    } else {
                        ForEach(profiles) { profile in
                            HStack(spacing: 12) {
                                Text(initials(profile.displayName))
                                    .font(.headline)
                                    .foregroundStyle(.white)
                                    .frame(width: 40, height: 40)
                                    .background(profile.isMinor ? Color.teal : Color.indigo, in: Circle())
                                VStack(alignment: .leading, spacing: 2) {
                                    Text(profile.displayName).font(.headline)
                                    Text(profile.isMinor ? "Дитина" : "Член родини")
                                        .font(.caption).foregroundStyle(.secondary)
                                }
                                Spacer()
                            }
                            .accessibilityElement(children: .combine)
                        }
                    }
                }

                Section("Останнє в родині") {
                    if messages.isEmpty && !isLoading {
                        Text("Спільних повідомлень ще немає.").foregroundStyle(.secondary)
                    } else {
                        ForEach(messages.suffix(3)) { message in
                            VStack(alignment: .leading, spacing: 4) {
                                HStack {
                                    Text(message.senderDisplayName).font(.subheadline.weight(.semibold))
                                    Spacer()
                                    Text(message.createdAt, style: .relative).font(.caption).foregroundStyle(.secondary)
                                }
                                Text(message.content).lineLimit(2)
                            }
                        }
                    }
                }

                Section {
                    NavigationLink { FamilyMessengerView() } label: {
                        Label("Відкрити родинний чат", systemImage: "bubble.left.and.bubble.right")
                    }
                }

                Section {
                    Label("Приватна інформація доступна лише відповідно до налаштувань доступу.", systemImage: "lock.fill")
                        .font(.footnote).foregroundStyle(.secondary)
                }
        }
        .listStyle(.insetGrouped)
        .routes05ContextSurface()
        .navigationTitle("Сім’я")
        .navigationBarTitleDisplayMode(.inline)
        .refreshable { await load() }
        .task { await load() }
        .overlay { if isLoading { ProgressView() } }
    }

    private func load() async {
        isLoading = true; defer { isLoading = false }
        do {
            async let loadedProfiles = MainProductAPI.shared.familyProfiles()
            async let loadedMessages = MainProductAPI.shared.familyMessages(limit: 20)
            profiles = try await loadedProfiles
            messages = try await loadedMessages
        } catch let caught { error = caught }
    }

    private func initials(_ name: String) -> String {
        let parts = name.split(separator: " ")
        return String(parts.prefix(2).compactMap { $0.first }).uppercased()
    }
}

struct FamilyMessengerView: View {
    @State private var messages: [OrbitFamilyMessage] = []
    @State private var draft = ""
    @State private var isSending = false
    @State private var error: Error?

    var body: some View {
        VStack(spacing: 0) {
            Routes05ContextHeader(
                section: "system",
                eyebrow: "SYSTEM / 18",
                title: "Родинний чат",
                detail: "Повідомлення лише в межах авторизованого профілю.",
                accent: Routes05Tokens.mint
            )
            if messages.isEmpty {
                ContentUnavailableView("Родинний чат", systemImage: "bubble.left.and.bubble.right", description: Text("Напишіть коротке повідомлення для сім’ї."))
            } else {
                ScrollViewReader { proxy in
                    ScrollView {
                        LazyVStack(alignment: .leading, spacing: 10) {
                            ForEach(messages) { message in
                                familyMessage(message)
                                    .id(message.id)
                            }
                        }
                        .padding()
                        .onChange(of: messages.count) { _, _ in
                            if let id = messages.last?.id { withAnimation { proxy.scrollTo(id, anchor: .bottom) } }
                        }
                    }
                }
            }
            Divider()
            HStack(alignment: .bottom, spacing: 10) {
                TextField("Повідомлення сім’ї…", text: $draft, axis: .vertical)
                    .textFieldStyle(.roundedBorder)
                    .lineLimit(1 ... 4)
                Button { send() } label: { Image(systemName: "arrow.up.circle.fill").font(.system(size: 30)) }
                    .disabled(draft.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty || isSending)
            }
            .padding()
        }
        .navigationTitle("Родинний чат")
        .routes05UnsavedInput("family-chat", when: !draft.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
        .navigationBarTitleDisplayMode(.inline)
        .toolbar(.hidden, for: .tabBar)
        .task { await load() }
        .refreshable { await load() }
        .alert("Родинний чат недоступний", isPresented: .constant(error != nil)) {
            Button("Гаразд") { error = nil }
        } message: { Text(error?.localizedDescription ?? "Спробуйте ще раз.") }
    }

    private func familyMessage(_ message: OrbitFamilyMessage) -> some View {
        VStack(alignment: .leading, spacing: 3) {
            HStack {
                Text(message.senderDisplayName).font(.caption.weight(.semibold))
                Text(message.createdAt, style: .time).font(.caption2).foregroundStyle(.secondary)
            }
            Text(message.content)
                .textSelection(.enabled)
                #if os(iOS)
                .contextMenu { Button { UIPasteboard.general.string = message.content } label: { Label("Копіювати", systemImage: "doc.on.doc") } }
                #endif
        }
        .padding(12)
        .background(Color(uiColor: .secondarySystemBackground), in: RoundedRectangle(cornerRadius: 14))
    }

    private func load() async {
        do { messages = try await MainProductAPI.shared.familyMessages() } catch { self.error = error }
    }

    private func send() {
        let text = draft.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !text.isEmpty, !isSending else { return }
        draft = ""; isSending = true
        Task {
            defer { isSending = false }
            do { messages.append(try await MainProductAPI.shared.sendFamilyMessage(text)) }
            catch let caught { draft = text; error = caught }
        }
    }
}

@available(*, deprecated, message: "Use OrbitCalendarView backed by OrbitCalendarV2View")
private struct OrbitCalendarLegacyView: View {
    @State private var events: [OrbitCalendarEvent] = []
    @State private var selectedDate = Calendar.current.startOfDay(for: .now)
    @State private var filter = "Всі"
    @State private var showingEditor = false
    @State private var editingEvent: OrbitCalendarEvent?
    @State private var deleteCandidate: OrbitCalendarEvent?
    @State private var error: Error?
    @State private var loaded = false

    var body: some View {
        NavigationStack {
            List {
                Section {
                    Routes05ContextHeader(
                        section: "core",
                        eyebrow: "ORBIT / 06",
                        title: "Календар",
                        detail: "Події вашої сім’ї та підключених календарів.",
                        accent: Routes05Tokens.yellow
                    )
                    .listRowInsets(EdgeInsets(top: 8, leading: 16, bottom: 4, trailing: 16))
                    .listRowBackground(Color.clear)
                    filterPills
                    dayStrip
                    NavigationLink { SchoolCalendarView() } label: { Label("Шкільні події — окремий календар школи", systemImage: "graduationcap") }
                        .frame(minHeight: OrbitSpacing.minTarget)
                } footer: { Text("Тут сімейні та підключені зовнішні події. Шкільні події з вкладки «Школа» потрапляють сюди лише після вашого підтвердження.") }
                if events.isEmpty && loaded {
                    ContentUnavailableView("Подій не знайдено", systemImage: "calendar", description: Text("Немає подій у сімейному та підключених календарях на найближчі 3 місяці. Додайте першу сімейну подію кнопкою «+»."))
                } else {
                    ForEach(displayedEvents) { event in calendarRow(event) }
                }
            }
            .listStyle(.insetGrouped)
            .routes05ContextSurface()
            .navigationTitle("Календар")
            .navigationBarTitleDisplayMode(.inline)
            .environment(\.locale, Locale(identifier: "uk_UA"))
            .toolbar { ToolbarItem(placement: .topBarTrailing) { Button { editingEvent = nil; showingEditor = true } label: { Image(systemName: "plus") }.orbitRequires(.calendarWrite) } }
            .task { await load() }
            .refreshable { await load() }
            .sheet(isPresented: $showingEditor) {
                CalendarEventEditor(event: editingEvent, onDelete: { await delete($0) }) { event in
                    await save(event)
                }
            }
            .onChange(of: showingEditor) { _, isPresented in
                if !isPresented { Task { await load() } }
            }
            .confirmationDialog("Видалити подію?", isPresented: Binding(
                get: { deleteCandidate != nil },
                set: { if !$0 { deleteCandidate = nil } }
            )) {
                Button("Видалити", role: .destructive) {
                    if let event = deleteCandidate { Task { await delete(event) } }
                    deleteCandidate = nil
                }
                Button("Скасувати", role: .cancel) {}
            } message: { Text("Подію буде приховано з родинного календаря.") }
            .alert("Помилка календаря", isPresented: .constant(error != nil)) {
                Button("Гаразд") { error = nil }
            } message: { Text(error?.localizedDescription ?? "Спробуйте ще раз.") }
        }
    }

    private var displayedEvents: [OrbitCalendarEvent] {
        events.filter { event in
            let filterMatches = filter == "Всі" || (filter == "Сімейні" && event.sourceType == "orbit_family") || (filter == "Зовнішні" && event.sourceType != "orbit_family")
            return filterMatches && Calendar.current.isDate(event.startsAt, inSameDayAs: selectedDate)
        }
    }

    private var calendarDays: [Date] {
        (-2...2).compactMap { Calendar.current.date(byAdding: .day, value: $0, to: selectedDate) }
    }

    private var filterPills: some View {
        HStack(spacing: 8) {
            ForEach(["Всі", "Сімейні", "Зовнішні"], id: \.self) { value in
                Button(value) { filter = value }
                    .font(.caption.weight(.black))
                    .foregroundStyle(filter == value ? Routes05Tokens.darkSurfaceInk : Routes05Tokens.ink)
                    .padding(.horizontal, 13)
                    .frame(minHeight: 36)
                    .background(filter == value ? Routes05Tokens.darkSurface : Routes05Tokens.surface, in: Capsule())
                    .overlay(Capsule().stroke(Routes05Tokens.rule, lineWidth: 1))
            }
        }
        .padding(.horizontal, 16)
        .padding(.top, 10)
    }

    private var dayStrip: some View {
        HStack(spacing: 8) {
            ForEach(calendarDays, id: \.self) { date in
                Button { selectedDate = date } label: {
                    VStack(spacing: 4) {
                        Text(date.formatted(.dateTime.weekday(.abbreviated))).font(.caption2.weight(.black))
                        Text(date.formatted(.dateTime.day())).font(.title3.weight(.black))
                    }
                    .frame(maxWidth: .infinity, minHeight: 68)
                    .foregroundStyle(Calendar.current.isDate(date, inSameDayAs: selectedDate) ? Routes05Tokens.accentInk : Routes05Tokens.ink)
                    .background(Calendar.current.isDate(date, inSameDayAs: selectedDate) ? Routes05Tokens.yellow : Routes05Tokens.surface)
                    .overlay(RoundedRectangle(cornerRadius: 4).stroke(Routes05Tokens.ink, lineWidth: 1))
                }
                .buttonStyle(.plain)
            }
        }
        .padding(.horizontal, 16)
        .padding(.top, 10)
    }

    private func load() async {
        do {
            let loadedEvents = try await MainProductAPI.shared.calendarEvents()
            events = loadedEvents
            if !loadedEvents.contains(where: { Calendar.current.isDate($0.startsAt, inSameDayAs: selectedDate) }),
               let first = loadedEvents.sorted(by: { $0.startsAt < $1.startsAt }).first {
                selectedDate = Calendar.current.startOfDay(for: first.startsAt)
            }
            loaded = true
        } catch let caught {
            error = caught
        }
    }

    private func calendarRow(_ event: OrbitCalendarEvent) -> some View {
        Group {
        if event.sourceType == "orbit_family" {
        Button { editingEvent = event; showingEditor = true } label: {
            VStack(alignment: .leading, spacing: 5) {
                HStack {
                    Text(event.title).font(.headline).foregroundStyle(.primary)
                    Spacer()
                    Text(event.startsAt, style: .date).font(.caption).foregroundStyle(.secondary)
                }
                Text(event.startsAt, style: .time).font(.subheadline).foregroundStyle(.secondary)
                if !event.notes.isEmpty {
                    Text(event.notes).font(.footnote).foregroundStyle(.secondary).lineLimit(2)
                }
                Label(event.sourceName ?? (event.sourceType == "external" ? "Зовнішній календар (iCloud)" : "Сімейний Orbit"), systemImage: event.sourceType == "external" ? "icloud" : "calendar.badge.checkmark")
                    .font(.caption2).foregroundStyle(.tertiary)
            }
        }
        .buttonStyle(.plain)
        .swipeActions(edge: .trailing, allowsFullSwipe: false) {
            Button(role: .destructive) { deleteCandidate = event } label: {
                Label("Видалити", systemImage: "trash")
            }
            .orbitRequires(.calendarWrite)
        }
        } else {
            VStack(alignment: .leading, spacing: 5) {
                HStack { Text(event.title).font(.headline); Spacer(); Text(event.startsAt, style: .date).font(.caption).foregroundStyle(.secondary) }
                Text(event.allDay ? "Увесь день" : event.startsAt.formatted(date: .omitted, time: .shortened)).font(.subheadline).foregroundStyle(.secondary)
                Label((event.sourceName ?? "iCloud") + " · лише перегляд", systemImage: "icloud").font(.caption2).foregroundStyle(.tertiary)
            }
        }
        }
    }

    private func save(_ event: OrbitCalendarEvent?) async {
        do {
            if let event { let updated = try await MainProductAPI.shared.updateCalendarEvent(event); replace(updated) }
        } catch let caught { error = caught }
        if event == nil { await load() }
    }
    @discardableResult
    private func delete(_ event: OrbitCalendarEvent) async -> Bool {
        do { try await MainProductAPI.shared.deleteCalendarEvent(event); events.removeAll { $0.id == event.id }; return true }
        catch let caught { error = caught; return false }
    }
    private func replace(_ event: OrbitCalendarEvent) { if let index = events.firstIndex(where: { $0.id == event.id }) { events[index] = event } else { events.append(event) } }
}

struct CalendarEventEditor: View {
    @Environment(\.dismiss) private var dismiss
    let existing: OrbitCalendarEvent?
    let onSave: (OrbitCalendarEvent?) async -> Void
    /// Deletes an existing family (orbit_family) event. Returns false when the server refused; the editor then stays open.
    let onDelete: ((OrbitCalendarEvent) async -> Bool)?
    @State private var confirmDelete = false
    @State private var title = ""
    @State private var notes = ""
    @State private var location = ""
    @State private var startsAt = Date().addingTimeInterval(3600)
    @State private var endsAt = Date().addingTimeInterval(7200)
    @State private var allDay = false
    @State private var saving = false
    @State private var targets: [OrbitCalendarTarget] = []
    @State private var inviteOptions: [OrbitInviteOption] = []
    @State private var targetsLoaded = false
    @State private var targetId = "orbit_local"
    @State private var invitees = Set<String>()
    @State private var message: String?
    // One key per open editor: a repeated tap on "Зберегти" cannot create a second event in iCloud.
    @State private var idempotencyKey = "ios:" + UUID().uuidString

    init(event: OrbitCalendarEvent?, initialDate: Date? = nil, onDelete: ((OrbitCalendarEvent) async -> Bool)? = nil, onSave: @escaping (OrbitCalendarEvent?) async -> Void) {
        existing = event
        self.onDelete = onDelete
        self.onSave = onSave
        let defaultStart = Date().addingTimeInterval(3600)
        if let initialDate {
            let components = Calendar.current.dateComponents([.hour, .minute], from: defaultStart)
            let selectedDayStart = Calendar.current.date(
                bySettingHour: components.hour ?? 9,
                minute: components.minute ?? 0,
                second: 0,
                of: initialDate
            ) ?? initialDate
            _startsAt = State(initialValue: selectedDayStart)
            _endsAt = State(initialValue: selectedDayStart.addingTimeInterval(3600))
        } else {
            _startsAt = State(initialValue: defaultStart)
            _endsAt = State(initialValue: defaultStart.addingTimeInterval(3600))
        }
    }
    private var isProviderTarget: Bool { existing == nil && targetId != "orbit_local" }
    private var formValues: Binding<OrbitEventFormValues> {
        Binding(
            get: { OrbitEventFormValues(title: title, notes: notes, location: location, allDay: allDay, startsAt: startsAt, endsAt: endsAt) },
            set: { title = $0.title; notes = $0.notes; location = $0.location; allDay = $0.allDay; startsAt = $0.startsAt; endsAt = $0.endsAt }
        )
    }
    private var formAvailability: OrbitEventFormAvailability {
        OrbitEventFormAvailability(location: isProviderTarget, locationNote: "Місце доступне лише для подій у календарі iCloud.")
    }
    var body: some View {
        NavigationStack {
            Form {
                // Same sections as every other event form; the place is gray unless the event goes to an iCloud calendar.
                OrbitEventDetailSections(values: formValues, availability: formAvailability)
                Section("Календар") {
                    if existing != nil {
                        Text("Календар існуючої події змінити не можна.").font(.footnote).foregroundStyle(.secondary)
                    } else if !targetsLoaded {
                        ProgressView()
                    } else if targets.isEmpty {
                        Text("Немає календарів, у які ви можете додавати події.").font(.footnote).foregroundStyle(.secondary)
                    } else {
                        Picker("Календар", selection: $targetId) {
                            ForEach(targets) { target in Text(target.name).tag(target.id) }
                        }
                    }
                }
                OrbitInviteSection(options: inviteOptions, invitesAvailable: isProviderTarget, unavailableNote: existing == nil ? nil : "Гостей існуючої події тут змінити не можна.", invitees: $invitees)
                if let message {
                    Section { Text(message).font(.footnote).foregroundStyle(.red) }
                }
                if let existing, existing.sourceType == "orbit_family", onDelete != nil {
                    Section {
                        Button(role: .destructive) { confirmDelete = true } label: {
                            Label("Видалити подію", systemImage: "trash")
                        }
                        .disabled(saving)
                        .orbitRequires(.calendarWrite)
                    }
                }
            }
            .confirmationDialog("Видалити подію?", isPresented: $confirmDelete, titleVisibility: .visible) {
                Button("Видалити", role: .destructive) { Task { await deleteEvent() } }
                Button("Скасувати", role: .cancel) {}
            } message: { Text("Подію буде приховано з родинного календаря.") }
            .navigationTitle(existing == nil ? "Нова подія" : "Редагувати")
            .environment(\.locale, Locale(identifier: "uk_UA"))
            .toolbar {
                ToolbarItem(placement: .cancellationAction) { Button("Скасувати") { dismiss() } }
                ToolbarItem(placement: .confirmationAction) { Button("Зберегти") { Task { await save() } }.disabled(title.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty || saving || (existing == nil && targetsLoaded && targets.isEmpty)) }
            }
            .onAppear { if let existing { title = existing.title; notes = existing.notes; startsAt = existing.startsAt; endsAt = existing.endsAt; allDay = existing.allDay } }
            .task { await loadTargets() }
        }
    }
    private func loadTargets() async {
        guard existing == nil, !targetsLoaded else { return }
        if let response = try? await MainProductAPI.shared.calendarTargets() {
            targets = response.targets
            inviteOptions = response.inviteOptions ?? []
            // Family events default to the iCloud "Family" calendar; a child with only the internal target keeps it.
            let picked = OrbitCalendarTargetPicker.choose(response.targets)
            targets = picked.targets
            targetId = picked.defaultId
        }
        targetsLoaded = true
    }
    private func deleteEvent() async {
        guard let existing, let onDelete else { return }
        saving = true; defer { saving = false }
        message = nil
        if await onDelete(existing) { dismiss() } else { message = "Не вдалося видалити подію. Спробуйте ще раз." }
    }

    private func save() async {
        saving = true; defer { saving = false }
        message = nil
        if let existing { await onSave(OrbitCalendarEvent(id: existing.id, familyId: existing.familyId, ownerPersonId: existing.ownerPersonId, title: title, notes: notes, startsAt: startsAt, endsAt: endsAt, allDay: allDay, sourceType: existing.sourceType, sourceIdentifier: existing.sourceIdentifier, sourceName: existing.sourceName, sourceColor: existing.sourceColor, createdAt: existing.createdAt, updatedAt: existing.updatedAt)) }
        else if isProviderTarget {
            do {
                let result = try await MainProductAPI.shared.createProviderEvent(
                    targetId: targetId, title: title.trimmingCharacters(in: .whitespacesAndNewlines), notes: notes, location: location, startsAt: startsAt, endsAt: endsAt,
                    allDay: allDay, attendees: Array(invitees).sorted(), idempotencyKey: idempotencyKey
                )
                guard result.state == "accepted" || result.state == "already_requested" || result.state == "outcome_unknown" else { message = OrbitProviderWriteCopy.text(result); return }
                if result.state == "outcome_unknown" { message = OrbitProviderWriteCopy.text(result) }
            } catch { message = "Не вдалося зв’язатися з сервером. Спробуйте ще раз."; return }
            await onSave(nil)
            if message != nil { return }   // an unconfirmed write stays visible so it is not repeated blindly
        }
        else {
            do { _ = try await MainProductAPI.shared.createCalendarEvent(title: title, notes: notes, startsAt: startsAt, endsAt: endsAt, allDay: allDay) }
            catch { message = "Не вдалося зберегти подію."; return }
        }
        dismiss()
    }
}

/// Edit / delete of an event that lives in iCloud (mirrored by the server). Only what the server allows for this person is offered:
/// adults everything, a child everything in their own calendar and only the place of an event they are invited to.
struct ProviderEventEditor: View {
    @Environment(\.dismiss) private var dismiss
    let event: OrbitCalendarEvent
    let onDone: () async -> Void
    @State private var title: String
    @State private var notes: String
    @State private var location: String
    @State private var startsAt: Date
    @State private var endsAt: Date
    @State private var saving = false
    @State private var message: String?
    @State private var confirmDelete = false

    init(event: OrbitCalendarEvent, onDone: @escaping () async -> Void) {
        self.event = event
        self.onDone = onDone
        _title = State(initialValue: event.title)
        _notes = State(initialValue: event.notes)
        _location = State(initialValue: event.location ?? "")
        _startsAt = State(initialValue: event.startsAt)
        _endsAt = State(initialValue: event.endsAt)
    }
    private var editable: Set<String> { Set(event.capabilities?.edit ?? []) }
    private var canDelete: Bool { event.capabilities?.delete == true }
    private var canEditTime: Bool { !event.allDay && editable.contains("starts_at") && editable.contains("ends_at") }
    private var formValues: Binding<OrbitEventFormValues> {
        Binding(
            get: { OrbitEventFormValues(title: title, notes: notes, location: location, allDay: event.allDay, startsAt: startsAt, endsAt: endsAt) },
            set: { title = $0.title; notes = $0.notes; location = $0.location; startsAt = $0.startsAt; endsAt = $0.endsAt }
        )
    }
    private var formAvailability: OrbitEventFormAvailability {
        OrbitEventFormAvailability(title: editable.contains("title"), notes: editable.contains("notes"), location: editable.contains("location"), allDay: false, time: canEditTime, locationNote: "Місце цього календаря змінити не можна.")
    }

    var body: some View {
        NavigationStack {
            Form {
                // Same sections as every other event form; what this iCloud calendar does not allow to change stays visible but gray.
                OrbitEventDetailSections(values: formValues, availability: formAvailability)
                if let message { Section { Text(message).font(.footnote).foregroundStyle(.red) } }
                if canDelete {
                    Section { Button("Видалити подію", role: .destructive) { confirmDelete = true }.disabled(saving) }
                }
            }
            .navigationTitle("Редагувати")
            .navigationBarTitleDisplayMode(.inline)
            .environment(\.locale, Locale(identifier: "uk_UA"))
            .toolbar {
                ToolbarItem(placement: .cancellationAction) { Button("Скасувати") { dismiss() } }
                ToolbarItem(placement: .confirmationAction) { Button("Зберегти") { Task { await save() } }.disabled(saving || editable.isEmpty || title.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty) }
            }
            .confirmationDialog("Видалити подію з iCloud?", isPresented: $confirmDelete, titleVisibility: .visible) {
                Button("Видалити", role: .destructive) { Task { await remove() } }
                Button("Скасувати", role: .cancel) {}
            }
        }
    }

    private func finish(_ result: OrbitProviderWriteResult) async {
        if result.state == "accepted" { await onDone(); dismiss(); return }
        message = OrbitProviderWriteCopy.text(result)
        if result.state == "conflict" || result.state == "outcome_unknown" { await onDone() }
    }

    private func save() async {
        saving = true; defer { saving = false }
        message = nil
        let newTitle = title.trimmingCharacters(in: .whitespacesAndNewlines)
        let timeChanged = canEditTime && (startsAt != event.startsAt || endsAt != event.endsAt)
        let titleChanged = editable.contains("title") && newTitle != event.title
        let notesChanged = editable.contains("notes") && notes != event.notes
        let locationChanged = editable.contains("location") && location != (event.location ?? "")
        guard titleChanged || notesChanged || locationChanged || timeChanged, let id = event.mirrorEventId else { dismiss(); return }
        do {
            let result = try await MainProductAPI.shared.updateProviderEvent(
                mirrorEventId: id, title: titleChanged ? newTitle : nil, notes: notesChanged ? notes : nil, location: locationChanged ? location : nil,
                startsAt: timeChanged ? startsAt : nil, endsAt: timeChanged ? endsAt : nil
            )
            await finish(result)
        } catch { message = "Не вдалося зв’язатися з сервером. Спробуйте ще раз." }
    }

    private func remove() async {
        guard let id = event.mirrorEventId else { return }
        saving = true; defer { saving = false }
        message = nil
        do {
            let result = try await MainProductAPI.shared.deleteProviderEvent(mirrorEventId: id)
            await finish(result)
        } catch { message = "Не вдалося зв’язатися з сервером. Спробуйте ще раз." }
    }
}

/// "Запросити": always shown. Only iCloud calendars can invite people, so for the Orbit calendar the list stays visible but gray.
struct OrbitInviteSection: View {
    let options: [OrbitInviteOption]
    let invitesAvailable: Bool
    /// Overrides the default gray reason (e.g. an existing event's guests cannot be changed here).
    var unavailableNote: String? = nil
    @Binding var invitees: Set<String>

    var body: some View {
        Section("Запросити") {
            ForEach(options) { person in
                Toggle(person.name, isOn: Binding(
                    get: { invitees.contains(person.id) },
                    set: { isOn in if isOn { invitees.insert(person.id) } else { invitees.remove(person.id) } }
                )).disabled(!invitesAvailable)
            }
            if let note = unavailableNote {
                Text(note).font(.footnote).foregroundStyle(.secondary)
            } else if options.isEmpty {
                Text("Немає людей, яких можна запросити.").font(.footnote).foregroundStyle(.secondary)
            } else if !invitesAvailable {
                Text("Запрошення доступні лише для календарів iCloud.").font(.footnote).foregroundStyle(.secondary)
            }
        }
    }
}

/// Calendar choice (Orbit family calendar or an iCloud calendar from the server list) and, for iCloud, whom to invite. Reused inside forms.
/// Family events go to the iCloud "Family" calendar. The internal "Сімейний Orbit" target is no longer offered when an iCloud calendar exists (owner decision 2026-12-01).
enum OrbitCalendarTargetPicker {
    static func choose(_ all: [OrbitCalendarTarget]) -> (targets: [OrbitCalendarTarget], defaultId: String) {
        let icloud = all.filter { $0.id != "orbit_local" }
        guard !icloud.isEmpty else { return (all, all.first { $0.id == "orbit_local" }?.id ?? all.first?.id ?? "orbit_local") }
        let family = icloud.first { $0.name.caseInsensitiveCompare("Family") == .orderedSame }
        return (icloud, (family ?? icloud[0]).id)
    }
}

struct CalendarChoiceSections: View {
    @Binding var targetId: String
    @Binding var invitees: Set<String>
    @State private var targets: [OrbitCalendarTarget] = []
    @State private var inviteOptions: [OrbitInviteOption] = []
    @State private var loaded = false

    var body: some View {
        Section("Календар") {
            if !loaded {
                ProgressView()
            } else if targets.isEmpty {
                Text("Немає календарів, у які ви можете додавати події.").font(.footnote).foregroundStyle(.secondary)
            } else {
                Picker("Календар", selection: $targetId) {
                    ForEach(targets) { target in Text(target.name).tag(target.id) }
                }
            }
        }
        .task { await load() }
        OrbitInviteSection(options: inviteOptions, invitesAvailable: targetId != "orbit_local", invitees: $invitees)
    }

    private func load() async {
        guard !loaded else { return }
        if let response = try? await MainProductAPI.shared.calendarTargets() {
            targets = response.targets
            inviteOptions = response.inviteOptions ?? []
            let picked = OrbitCalendarTargetPicker.choose(response.targets)
            targets = picked.targets
            targetId = picked.defaultId
        }
        loaded = true
    }
}

/// School "add to calendar" sheet: the SAME event form as everywhere else. What the school source does not let the user change stays visible but gray.
struct SchoolCalendarChoiceSheet: View {
    @Environment(\.dismiss) private var dismiss
    let baseAvailability: OrbitEventFormAvailability
    let addLocal: (OrbitEventFormValues) async throws -> String
    let addProvider: (String, [String], OrbitEventFormValues) async throws -> OrbitProviderWriteResult
    let onResult: (String) -> Void
    @State private var values: OrbitEventFormValues
    @State private var targetId = "orbit_local"
    @State private var invitees = Set<String>()
    @State private var saving = false
    @State private var message: String?

    init(values: OrbitEventFormValues, availability: OrbitEventFormAvailability, addLocal: @escaping (OrbitEventFormValues) async throws -> String, addProvider: @escaping (String, [String], OrbitEventFormValues) async throws -> OrbitProviderWriteResult, onResult: @escaping (String) -> Void) {
        _values = State(initialValue: values)
        self.baseAvailability = availability
        self.addLocal = addLocal
        self.addProvider = addProvider
        self.onResult = onResult
    }

    /// An event extracted from a letter or message: title, notes, time and (for iCloud) place are editable; the server takes them from the request.
    init(schoolEvent event: OrbitSchoolEvent, itemID: String, onResult: @escaping (String) -> Void) {
        self.init(
            values: OrbitEventFormValues(schoolEvent: event),
            availability: .all,
            addLocal: { edited in
                let result = try await MainProductAPI.shared.addSchoolEvent(itemID: itemID, event: Self.edited(event, edited), notes: edited.notes, confirm: true)
                return result.duplicate == true ? "Подію вже додано." : (result.created ? "Подію додано до календаря." : "Не вдалося додати подію.")
            },
            addProvider: { target, people, edited in
                try await MainProductAPI.shared.addSchoolEventToProvider(itemID: itemID, event: Self.edited(event, edited), notes: edited.notes, targetId: target, attendees: people)
            },
            onResult: onResult
        )
    }

    /// A school calendar event (by Schulmanager uid) is added exactly as the school published it: every event field is gray.
    init(schulmanagerEvent event: OrbitSchulmanagerCalendarEvent, onResult: @escaping (String) -> Void) {
        let uid = event.uid
        self.init(
            values: OrbitEventFormValues(schulmanagerEvent: event),
            availability: .readOnly,
            addLocal: { _ in
                let result = try await MainProductAPI.shared.addSchoolCalendarEvent(uid: uid, confirm: true)
                return result.duplicate == true ? "Цю подію вже додано." : (result.created ? "Подію додано до сімейного календаря Orbit." : "Не вдалося додати подію.")
            },
            addProvider: { target, people, _ in
                try await MainProductAPI.shared.addSchoolCalendarEventToProvider(uid: uid, targetId: target, attendees: people)
            },
            onResult: onResult
        )
    }

    private static func edited(_ event: OrbitSchoolEvent, _ values: OrbitEventFormValues) -> OrbitSchoolEvent {
        OrbitSchoolEvent(
            key: event.key,
            title: values.title.trimmingCharacters(in: .whitespacesAndNewlines),
            startsAt: values.startsAt,
            endsAt: values.endsAt,
            allDay: values.allDay,
            location: values.location.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty ? nil : values.location
        )
    }

    /// The place exists only on iCloud events; everything else follows what the source allows.
    private var availability: OrbitEventFormAvailability {
        var result = baseAvailability
        if targetId == "orbit_local" { result.location = false }
        result.locationNote = "Місце доступне лише для подій у календарі iCloud."
        return result
    }

    var body: some View {
        NavigationStack {
            Form {
                OrbitEventDetailSections(values: $values, availability: availability)
                CalendarChoiceSections(targetId: $targetId, invitees: $invitees)
                if let message { Section { Text(message).font(.footnote).foregroundStyle(.red) } }
            }
            .navigationTitle("До календаря")
            .navigationBarTitleDisplayMode(.inline)
            .environment(\.locale, Locale(identifier: "uk_UA"))
            .environment(\.timeZone, SchoolHubLogic.schoolTimeZone)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) { Button("Скасувати") { dismiss() } }
                ToolbarItem(placement: .confirmationAction) { Button("Додати") { Task { await add() } }.disabled(saving || values.title.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty) }
            }
        }
    }

    private func add() async {
        saving = true; defer { saving = false }
        message = nil
        do {
            if targetId != "orbit_local" {
                let result = try await addProvider(targetId, Array(invitees).sorted(), values)
                if result.state == "accepted" || result.state == "already_requested" || result.state == "outcome_unknown" {
                    onResult(result.state == "accepted" ? "Подію додано до обраного календаря." : OrbitProviderWriteCopy.text(result))
                    dismiss()
                } else { message = OrbitProviderWriteCopy.text(result) }
            } else {
                onResult(try await addLocal(values))
                dismiss()
            }
        } catch { message = "Не вдалося додати подію. Спробуйте ще раз." }
    }
}

struct CalendarSettingsView: View {
    @State private var connections: [OrbitCalendarConnection] = []
    @State private var sources: [OrbitCalendarSource] = []
    @State private var error: Error?
    @State private var showingConnect = false
    @State private var disconnectCandidate: OrbitCalendarConnection?

    var body: some View {
        List {
            Section("iCloud Calendar") {
                if connections.isEmpty {
                    LabeledContent("Стан", value: "Не підключено")
                    Text("Підключіть iCloud, щоб вибрати календарі для Orbit. Дані входу не зберігаються на iPhone.")
                        .font(.footnote).foregroundStyle(.secondary)
                    Button("Підключити iCloud") { showingConnect = true }
                } else {
                    ForEach(connections) { connection in
                        VStack(alignment: .leading, spacing: 8) {
                            LabeledContent(connection.accountLabel, value: calendarConnectionStatus(connection.status))
                            HStack {
                                Button("Оновити") { Task { await refresh(connection) } }
                                Button("Відключити", role: .destructive) { disconnectCandidate = connection }
                            }
                            .font(.subheadline)
                        }
                    }
                }
            }
            if !sources.isEmpty {
                Section("Календарі для перегляду") {
                    ForEach($sources) { $source in
                        Toggle(isOn: Binding(get: { source.selected }, set: { enabled in Task { await update(source.id, enabled) } })) {
                            HStack(spacing: 8) {
                                Circle().fill(source.color.flatMap(Color.init(hex:)) ?? .blue).frame(width: 9, height: 9)
                                Text(source.displayName)
                                if !source.writable { Image(systemName: "eye").foregroundStyle(.secondary) }
                            }
                        }
                    }
                }
                let writable = sources.filter { $0.selected && $0.writable }
                if !writable.isEmpty {
                    Section("Календар для нових подій") {
                        ForEach(writable) { source in
                            Button { Task { await setDefault(source.id) } } label: {
                                HStack { Text(source.displayName); Spacer(); if source.isDefaultWritable { Image(systemName: "checkmark").foregroundStyle(.tint) } }
                            }
                            .foregroundStyle(.primary)
                        }
                    }
                }
            }
            Section("Google Calendar") {
                Label("Підтримка буде додана пізніше", systemImage: "clock")
                    .foregroundStyle(.secondary)
            }
        }
        .navigationTitle("Календар")
        .task { await load() }
        .refreshable { await load() }
        .sheet(isPresented: $showingConnect) {
            ICloudConnectionView { await load() }
        }
        .confirmationDialog("Відключити iCloud?", isPresented: Binding(
            get: { disconnectCandidate != nil },
            set: { if !$0 { disconnectCandidate = nil } }
        ), titleVisibility: .visible) {
            Button("Відключити", role: .destructive) {
                guard let connection = disconnectCandidate else { return }
                disconnectCandidate = nil
                Task { await disconnect(connection) }
            }
            Button("Скасувати", role: .cancel) {}
        } message: { Text("Orbit перестане читати календарі цього підключення. Дані входу буде видалено із сервера Orbit.") }
        .alert("Календар недоступний", isPresented: .constant(error != nil)) { Button("Гаразд") { error = nil } } message: { Text(error.map(calendarErrorText) ?? "Спробуйте ще раз пізніше.") }
    }

    private func load() async {
        do { async let c = MainProductAPI.shared.calendarConnections(); async let s = MainProductAPI.shared.calendarSources(); connections = try await c; sources = try await s }
        catch { self.error = error }
    }
    private func update(_ id: String, _ selected: Bool) async { do { let updated = try await MainProductAPI.shared.updateCalendarSource(id: id, selected: selected); if let index = sources.firstIndex(where: { $0.id == id }) { sources[index] = updated } } catch { self.error = error } }
    private func setDefault(_ id: String) async { do { try await MainProductAPI.shared.setDefaultWritableCalendar(sourceId: id); await load() } catch { self.error = error } }
    private func refresh(_ connection: OrbitCalendarConnection) async { do { try await MainProductAPI.shared.refreshCalendarConnection(id: connection.id); await load() } catch { self.error = error } }
    private func disconnect(_ connection: OrbitCalendarConnection) async { do { try await MainProductAPI.shared.disconnectCalendarConnection(id: connection.id); await load() } catch { self.error = error } }
}

private struct ICloudConnectionView: View {
    @Environment(\.dismiss) private var dismiss
    @State private var accountLabel = "iCloud"
    @State private var username = ""
    @State private var password = ""
    @State private var submitting = false
    @State private var error: Error?
    let onConnected: () async -> Void

    var body: some View {
        NavigationStack {
            Form {
                Section("iCloud Calendar") {
                    TextField("Назва", text: $accountLabel)
                    TextField("Apple ID", text: $username)
                        .textInputAutocapitalization(.never)
                        .textContentType(.username)
                        .keyboardType(.emailAddress)
                    SecureField("Пароль для програми", text: $password)
                        .textContentType(.password)
                    Text("Використовуйте пароль для програми Apple, а не пароль Apple ID.")
                        .font(.footnote).foregroundStyle(.secondary)
                }
                if let error {
                    Text(calendarErrorText(error)).font(.footnote).foregroundStyle(.red)
                }
                if submitting {
                    HStack(spacing: 10) {
                        ProgressView()
                        Text("Перевіряємо підключення…")
                            .foregroundStyle(.secondary)
                    }
                }
            }
            .navigationTitle("Підключити iCloud")
            .toolbar {
                ToolbarItem(placement: .cancellationAction) { Button("Скасувати") { clearAndDismiss() }.disabled(submitting) }
                ToolbarItem(placement: .confirmationAction) {
                    Button(submitting ? "Підключення…" : "Підключити") { Task { await connect() } }
                        .disabled(submitting || accountLabel.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty || username.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty || password.isEmpty)
                }
            }
        }
    }

    private func connect() async {
        submitting = true
        defer { password = ""; submitting = false }
        do {
            _ = try await MainProductAPI.shared.connectICloudCalendar(accountLabel: accountLabel.trimmingCharacters(in: .whitespacesAndNewlines), username: username.trimmingCharacters(in: .whitespacesAndNewlines), appSpecificPassword: password)
            await onConnected()
            dismiss()
        } catch { self.error = error }
    }

    private func clearAndDismiss() { password = ""; dismiss() }
}

private func calendarErrorText(_ error: Error) -> String {
    if case let OrbitChatAPIError.requestFailed(message) = error { return message }
    return "Не вдалося підключитися до iCloud. Спробуйте ще раз."
}

private func calendarConnectionStatus(_ status: String) -> String {
    switch status { case "verified": "Підключено"; case "authentication_error": "Потрібне повторне підключення"; case "sync_error": "Помилка синхронізації"; default: "Налаштовується" }
}

private extension Color {
    init?(hex: String) {
        let value = hex.trimmingCharacters(in: CharacterSet(charactersIn: "#"))
        guard value.count >= 6, let number = UInt64(value.prefix(6), radix: 16) else { return nil }
        self.init(.sRGB, red: Double((number >> 16) & 0xff) / 255, green: Double((number >> 8) & 0xff) / 255, blue: Double(number & 0xff) / 255)
    }
}

struct OrbitToolsView: View {
    @State private var integrations: OrbitIntegrationStatus?
    @State private var statusUnavailable = false

    var body: some View {
        List {
                Section {
                    Routes05ContextHeader(
                        section: "system",
                        eyebrow: "SYSTEM / 20",
                        title: "Інтеграції",
                        detail: "Стан сервісів і безпечні точки входу Orbit.",
                        accent: Routes05Tokens.yellow
                    )
                    .listRowInsets(EdgeInsets(top: 8, leading: 16, bottom: 4, trailing: 16))
                    .listRowBackground(Color.clear)
                }
                Section("Дії") {
                    NavigationLink { OrbitChatsView() } label: { Label("Виконати дію через Orbit", systemImage: "paperplane") }
                    Text("Orbit підготує дію в чаті та попросить підтвердження, якщо воно потрібне.")
                        .font(.footnote).foregroundStyle(.secondary)
                }
                Section("Інтеграції") {
                    Label("Пам’ять Orbit — активна", systemImage: "brain.head.profile")
                    Label("Telegram — керується Orbit", systemImage: "paperplane")
                    whatsappStatus
                }
                Section("Контакти") {
                    NavigationLink { OrbitContactsView() } label: {
                        Label("Контакти Orbit", systemImage: "person.crop.circle.badge.plus")
                    }
                    Text("Єдина адресна книга Orbit для явних WhatsApp і Telegram-ідентичностей.")
                        .font(.footnote).foregroundStyle(.secondary)
                }
            }
            .listStyle(.insetGrouped)
            .routes05ContextSurface()
            .navigationTitle("Інструменти")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar(.hidden, for: .tabBar)
            .task { await loadStatus() }
    }

    @ViewBuilder
    private var whatsappStatus: some View {
        if let whatsapp = integrations?.whatsapp {
            Label(whatsAppStatusLabel(whatsapp), systemImage: "message.badge")
                .foregroundStyle(whatsapp.state == "not_configured" ? .secondary : .primary)
        } else if statusUnavailable {
            Label("WhatsApp — стан недоступний", systemImage: "exclamationmark.triangle")
                .foregroundStyle(.secondary)
        } else {
            Label("WhatsApp — перевірка…", systemImage: "message.badge")
                .foregroundStyle(.secondary)
        }
    }

    private func loadStatus() async {
        do {
            integrations = try await MainProductAPI.shared.integrationStatus()
            statusUnavailable = false
        } catch {
            statusUnavailable = true
        }
    }
}

struct OrbitContactsView: View {
    @State private var contacts: [OrbitContact] = []
    @State private var query = ""
    @State private var isLoading = true
    @State private var error: Error?
    @State private var editor: OrbitContact?
    @State private var showingEditor = false

    var body: some View {
        List {
            Section {
                Routes05ContextHeader(
                    section: "core",
                    eyebrow: "ORBIT / 07",
                    title: "Контакти",
                    detail: "Явно збережені ідентичності для безпечних пропозицій у Orbit.",
                    accent: Routes05Tokens.yellow
                )
                .listRowInsets(EdgeInsets(top: 8, leading: 16, bottom: 4, trailing: 16))
                .listRowBackground(Color.clear)
            }
            if isLoading && contacts.isEmpty {
                ProgressView("Завантажую контакти…")
            } else if contacts.isEmpty {
                ContentUnavailableView {
                    Label(query.isEmpty ? "Контактів ще немає" : "Нічого не знайдено", systemImage: "person.2")
                } description: {
                    Text(query.isEmpty ? "Додайте контакт, щоб швидко знаходити його в Orbit." : "Спробуйте інше ім’я, номер або username.")
                }
            } else {
                ForEach(contacts) { contact in
                    NavigationLink {
                        OrbitContactDetailView(contact: contact) { updated in
                            replace(updated)
                        } onArchive: {
                            contacts.removeAll { $0.id == contact.id }
                        }
                    } label: { OrbitContactRow(contact: contact) }
                }
            }
        }
        .listStyle(.insetGrouped)
        .routes05ContextSurface()
        .navigationTitle("Контакти")
        .navigationBarTitleDisplayMode(.inline)
        .searchable(text: $query, prompt: "Знайти контакт")
        .toolbar {
            ToolbarItem(placement: .topBarTrailing) {
                Button { editor = nil; showingEditor = true } label: { Image(systemName: "plus") }.orbitRequires(.contactsWrite)
            }
        }
        .task { await load() }
        .refreshable { await load() }
        .onChange(of: query) { _, _ in Task { await load() } }
        .sheet(isPresented: $showingEditor) {
            NavigationStack {
                OrbitContactEditor(contact: editor) { saved in
                    replace(saved)
                    showingEditor = false
                }
            }
        }
        .alert("Контакти недоступні", isPresented: .constant(error != nil)) {
            Button("Гаразд") { error = nil }
        } message: { Text(error?.localizedDescription ?? "Спробуйте ще раз.") }
    }

    private func load() async {
        do { contacts = try await MainProductAPI.shared.contacts(query: query); error = nil }
        catch { self.error = error }
        isLoading = false
    }
    private func replace(_ contact: OrbitContact) {
        if let index = contacts.firstIndex(where: { $0.id == contact.id }) { contacts[index] = contact }
        else { contacts.append(contact); contacts.sort { $0.displayName.localizedCaseInsensitiveCompare($1.displayName) == .orderedAscending } }
    }
}

private struct OrbitContactRow: View {
    let contact: OrbitContact
    var body: some View {
        HStack(spacing: 12) {
            Text(String(contact.displayName.prefix(1)).uppercased())
                .font(.headline).foregroundStyle(.white).frame(width: 40, height: 40)
                .background(Color.indigo, in: Circle())
            VStack(alignment: .leading, spacing: 3) {
                Text(contact.displayName).font(.headline)
                if let nickname = contact.nickname, !nickname.isEmpty { Text(nickname).font(.caption).foregroundStyle(.secondary) }
                HStack(spacing: 10) {
                    if contact.whatsappNumber != nil { Label("WhatsApp", systemImage: "message.fill") }
                    if contact.telegramPeer != nil { Label("Telegram", systemImage: "paperplane.fill") }
                }.font(.caption2).foregroundStyle(.secondary)
                if let channel = contact.defaultMessagingChannel, !channel.isEmpty {
                    Text("За замовчуванням: \(channel == "whatsapp" ? "WhatsApp" : channel == "telegram" ? "Telegram" : channel)")
                        .font(.caption2).foregroundStyle(.tint)
                }
            }
        }.padding(.vertical, 3)
    }
}

private struct OrbitContactEditor: View {
    @Environment(\.dismiss) private var dismiss
    let existing: OrbitContact?
    let onSaved: (OrbitContact) -> Void
    @State private var name: String
    @State private var nickname: String
    @State private var note: String
    @State private var whatsapp: String
    @State private var telegram: String
    @State private var visibility: String
    @State private var targetPersonId: String
    @State private var defaultChannel: String
    @State private var profiles: [OrbitFamilyProfile] = []
    @State private var saving = false
    @State private var error: Error?

    init(contact: OrbitContact?, onSaved: @escaping (OrbitContact) -> Void) {
        existing = contact; self.onSaved = onSaved
        _name = State(initialValue: contact?.displayName ?? "")
        _nickname = State(initialValue: contact?.nickname ?? "")
        _note = State(initialValue: contact?.note ?? "")
        _whatsapp = State(initialValue: contact?.whatsappNumber.map { "+\($0)" } ?? "")
        _telegram = State(initialValue: contact?.telegramUsername ?? contact?.telegramPeer ?? "")
        _visibility = State(initialValue: contact?.visibility ?? "private")
        _targetPersonId = State(initialValue: contact?.targetPersonId ?? "")
        _defaultChannel = State(initialValue: contact?.defaultMessagingChannel ?? "")
    }

    var body: some View {
        Form {
            Section("Контакт") {
                TextField("Ім’я", text: $name)
                TextField("Псевдонім", text: $nickname)
                TextField("Нотатка", text: $note, axis: .vertical).lineLimit(2...5)
            }
            Section("Канали") {
                TextField("WhatsApp · +380…", text: $whatsapp).keyboardType(.phonePad)
                TextField("Telegram username або відомий peer", text: $telegram).textInputAutocapitalization(.never)
                Text("Orbit надсилає лише через явно збережену ідентичність. Це не змінює телефонну книгу Telegram.")
                    .font(.footnote).foregroundStyle(.secondary)
            }
            Section("Канал за замовчуванням") {
                Picker("Надсилати через", selection: $defaultChannel) {
                    Text("Не обрано").tag("")
                    if !whatsapp.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty { Text("WhatsApp").tag("whatsapp") }
                    if !telegram.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty { Text("Telegram").tag("telegram") }
                }
                .onChange(of: whatsapp) { _, value in if value.nilIfBlank == nil && defaultChannel == "whatsapp" { defaultChannel = "" } }
                .onChange(of: telegram) { _, value in if value.nilIfBlank == nil && defaultChannel == "telegram" { defaultChannel = "" } }
            }
            Section("Видимість") {
                Picker("Контакт", selection: $visibility) {
                    Text("Особистий").tag("private")
                    Text("Спільний для родини").tag("family_shared")
                }
                .pickerStyle(.segmented)
            }
            Section("Явний профіль Orbit") {
                Picker("Пов’язати з профілем", selection: $targetPersonId) {
                    Text("Не пов’язувати").tag("")
                    ForEach(profiles) { profile in Text(profile.displayName).tag(profile.personId) }
                }
                Text("Це лише явна позначка профілю Orbit і не визначається за ім’ям чи номером.")
                    .font(.footnote).foregroundStyle(.secondary)
            }
        }
        .navigationTitle(existing == nil ? "Новий контакт" : "Редагувати контакт")
        .navigationBarTitleDisplayMode(.inline)
        .toolbar {
            ToolbarItem(placement: .cancellationAction) { Button("Скасувати") { dismiss() } }
            ToolbarItem(placement: .confirmationAction) { Button("Зберегти") { Task { await save() } }.disabled(name.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty || saving) }
        }
        .task { profiles = (try? await MainProductAPI.shared.familyProfiles()) ?? [] }
        .alert("Не вдалося зберегти", isPresented: .constant(error != nil)) { Button("Гаразд") { error = nil } } message: { Text(error?.localizedDescription ?? "Перевірте дані.") }
    }

    private func save() async {
        saving = true; defer { saving = false }
        let payload = MainProductAPI.OrbitContactPayload(displayName: name.trimmingCharacters(in: .whitespacesAndNewlines), nickname: nickname.nilIfBlank, note: note.nilIfBlank, whatsappNumber: whatsapp.nilIfBlank, telegramPeer: telegram.nilIfBlank, telegramUsername: telegram.nilIfBlank, targetPersonId: targetPersonId.nilIfBlank, visibility: visibility, defaultMessagingChannel: defaultChannel.nilIfBlank)
        do {
            let saved = if let existing { try await MainProductAPI.shared.updateContact(id: existing.id, payload) } else { try await MainProductAPI.shared.createContact(payload) }
            onSaved(saved); dismiss()
        } catch { self.error = error }
    }
}

private struct OrbitContactDetailView: View {
    let contact: OrbitContact
    let onUpdated: (OrbitContact) -> Void
    let onArchive: () -> Void
    @State private var current: OrbitContact
    @State private var showingEditor = false
    @State private var showingArchive = false
    @State private var archiveError: Error?

    init(contact: OrbitContact, onUpdated: @escaping (OrbitContact) -> Void, onArchive: @escaping () -> Void) {
        self.contact = contact; self.onUpdated = onUpdated; self.onArchive = onArchive
        _current = State(initialValue: contact)
    }

    var body: some View {
        List {
            Section {
                OrbitContactRow(contact: current)
                if let note = current.note, !note.isEmpty { Text(note).font(.subheadline).foregroundStyle(.secondary) }
            }
            Section("Написати через Orbit") {
                if current.defaultMessagingChannel != nil || current.whatsappNumber != nil || current.telegramPeer != nil {
                    NavigationLink { OrbitChatsView(contactPrompt: "Напиши \(current.displayName): ") } label: { Label("Написати повідомлення", systemImage: "paperplane.fill") }
                }
                if current.whatsappNumber != nil {
                    NavigationLink { OrbitChatsView(contactPrompt: "Напиши \(current.displayName) у WhatsApp: ") } label: { Label("Написати в WhatsApp", systemImage: "message.fill") }
                }
                if current.telegramPeer != nil {
                    NavigationLink { OrbitChatsView(contactPrompt: "Напиши \(current.displayName) у Telegram: ") } label: { Label("Написати в Telegram", systemImage: "paperplane.fill") }
                }
            }
            Section {
                Button("Редагувати") { showingEditor = true }.orbitRequires(.contactsWrite)
                Button("Архівувати контакт", role: .destructive) { showingArchive = true }.orbitRequires(.contactsWrite)
            }
        }
        .navigationTitle(current.displayName)
        .navigationBarTitleDisplayMode(.inline)
        .sheet(isPresented: $showingEditor) { NavigationStack { OrbitContactEditor(contact: current) { current = $0; onUpdated($0) } } }
        .confirmationDialog("Архівувати контакт?", isPresented: $showingArchive) {
            Button("Архівувати", role: .destructive) {
                Task {
                    do { try await MainProductAPI.shared.archiveContact(id: current.id); onArchive() }
                    catch { archiveError = error }
                }
            }
            Button("Скасувати", role: .cancel) {}
        } message: { Text("Історія повідомлень не видаляється. Контакт просто зникне зі списку.") }
        .alert("Не вдалося архівувати", isPresented: .constant(archiveError != nil)) {
            Button("Гаразд") { archiveError = nil }
        } message: { Text(archiveError?.localizedDescription ?? "Спробуйте ще раз.") }
    }
}

private extension String {
    var nilIfBlank: String? { trimmingCharacters(in: .whitespacesAndNewlines).isEmpty ? nil : self }
}

private func whatsAppStatusLabel(_ status: OrbitWhatsAppIntegrationStatus) -> String {
    if status.state == "linked" || status.outboundProviderAccepted {
        return "WhatsApp — підключено, надсилання потребує підтвердження"
    }
    if status.inboundVerified { return "WhatsApp — вхідні повідомлення перевірені" }
    switch status.state {
    case "configured": return "WhatsApp — налаштовано"
    case "link_required": return "WhatsApp — потрібно підключити пристрій"
    case "connecting": return "WhatsApp — підключається"
    case "unavailable": return "WhatsApp — тимчасово недоступний"
    default: return "WhatsApp — потребує налаштування"
    }
}

struct MemoryCenterView: View {
    @State private var response: OrbitMemoryCenterResponse?
    @State private var query = ""
    @State private var isLoading = true
    @State private var error: Error?
    @State private var correctingAssertion: OrbitMemoryAssertion?
    @State private var proposingAssertion: OrbitMemoryAssertion?
    @ObservedObject private var permissions = OrbitPermissionStore.shared
    @AppStorage("orbit.memory.showHistory") private var showHistory = false

    var body: some View {
            Group {
                if isLoading && response == nil {
                    ProgressView("Завантажую пам’ять…")
                } else if let error, response == nil {
                    ContentUnavailableView {
                        Label("Пам’ять недоступна", systemImage: "exclamationmark.triangle")
                    } description: {
                        Text(error.localizedDescription)
                    } actions: {
                        Button("Повторити") { Task { await load() } }
                    }
                } else if isEmpty {
                    ContentUnavailableView {
                        Label(query.isEmpty ? "Пам’яті ще немає" : "Нічого не знайдено", systemImage: query.isEmpty ? "brain.head.profile" : "magnifyingglass")
                    } description: {
                        Text(query.isEmpty ? "Коли Orbit збереже важливу інформацію, вона з’явиться тут." : memorySearchEmptyDescription(showHistory: showHistory))
                    }
                } else {
                    List {
                        if let response {
                            Section {
                                Routes05ContextHeader(
                                    section: "core",
                                    eyebrow: "ORBIT / 08",
                                    title: "Пам’ять",
                                    detail: "Факти з часом, джерелом і межами профілю.",
                                    accent: Routes05Tokens.lilac
                                )
                                .listRowInsets(EdgeInsets(top: 8, leading: 16, bottom: 4, trailing: 16))
                                .listRowBackground(Color.clear)
                            }
                            if permissions.allows(.reviewProposals) {
                                Section {
                                    NavigationLink { MemoryProposalsReviewView() } label: { Label("Пропозиції від родини", systemImage: "tray.full") }
                                } footer: { Text("Діти можуть запропонувати виправлення спільних фактів. Затверджений факт змінюється лише після вашого рішення.") }
                            }
                            if !response.assertions.isEmpty {
                                Section("Факти та вподобання") {
                                    ForEach(response.assertions) { assertion in
                                        NavigationLink {
                                            MemoryAssertionDetailView(assertion: assertion, onPropose: { proposingAssertion = assertion }) { correctingAssertion = assertion }
                                        } label: {
                                            MemoryAssertionRow(assertion: assertion)
                                        }
                                    }
                                }
                            }
                            if !response.relationships.isEmpty {
                                Section("Зв’язки") {
                                    ForEach(response.relationships) { relationship in
                                        MemoryRelationshipRow(relationship: relationship)
                                    }
                                }
                            }
                            if !response.events.isEmpty {
                                Section("Події") {
                                    ForEach(response.events) { event in
                                        MemoryEventRow(event: event)
                                    }
                                }
                            }
                        }
                    }
                    .listStyle(.insetGrouped)
                    .routes05ContextSurface()
                }
            }
            .navigationTitle("Центр пам’яті")
            .navigationBarTitleDisplayMode(.inline)
            .searchable(text: $query, placement: .navigationBarDrawer(displayMode: .always), prompt: "Знайти в пам’яті")
            .toolbar {
                ToolbarItem(placement: .topBarLeading) {
                    NavigationLink {
                        MemoryImportsView()
                    } label: {
                        Image(systemName: "tray.full")
                    }
                    .accessibilityLabel("Імпорти пам’яті")
                }
                ToolbarItem(placement: .topBarTrailing) {
                    Menu {
                        Toggle("Показувати історію", isOn: $showHistory)
                        Button { Task { await load() } } label: { Label("Оновити", systemImage: "arrow.clockwise") }
                    } label: {
                        Image(systemName: showHistory ? "clock.arrow.circlepath" : "line.3.horizontal.decrease.circle")
                    }
                }
            }
            .environment(\.locale, Locale(identifier: "uk_UA"))
            .task { await load() }
            .refreshable { await load() }
            .onSubmit(of: .search) { Task { await load() } }
            .onChange(of: showHistory) { _, _ in Task { await load() } }
            .onChange(of: query) { _, value in
                if value.isEmpty { Task { await load() } }
            }
            .sheet(item: $correctingAssertion) { assertion in
                MemoryCorrectionSheet(assertion: assertion) {
                    try await MainProductAPI.shared.correctMemoryAssertion(id: assertion.id, correction: $0)
                    await load()
                }
            }
            .sheet(item: $proposingAssertion) { assertion in
                MemoryCorrectionSheet(assertion: assertion, isProposal: true) {
                    try await MainProductAPI.shared.proposeMemoryCorrection(targetAssertionId: assertion.id, value: $0, clientRequestId: UUID().uuidString)
                }
            }
            .alert("Помилка пам’яті", isPresented: .constant(error != nil && response != nil)) {
                Button("Гаразд") { error = nil }
            } message: {
                Text(error?.localizedDescription ?? "Спробуйте ще раз.")
            }
    }

    private var isEmpty: Bool {
        guard let response else { return true }
        return response.assertions.isEmpty && response.relationships.isEmpty && response.events.isEmpty
    }

    private func load() async {
        isLoading = true
        defer { isLoading = false }
        do {
            response = try await MainProductAPI.shared.memoryCenter(query: query, includeHistory: showHistory)
            error = nil
        } catch {
            self.error = error
        }
    }
}

private struct MemoryImportsView: View {
    @State private var batches: [OrbitMemoryImportBatch] = []
    @State private var isLoading = true
    @State private var error: Error?

    var body: some View {
        Group {
            if isLoading {
                ProgressView("Завантажую імпорти…")
            } else if let error {
                ContentUnavailableView {
                    Label("Імпорти тимчасово недоступні", systemImage: "exclamationmark.triangle")
                } description: {
                    Text(error.localizedDescription)
                } actions: {
                    Button("Повторити") { Task { await load() } }
                }
            } else if batches.isEmpty {
                ContentUnavailableView {
                    Label("Імпортів ще немає", systemImage: "tray")
                } description: {
                    Text("Коли експорт ChatGPT буде безпечно проаналізовано, тут з’являться його стан і підсумок. Дані не додаються до пам’яті без окремого підтвердження.")
                }
            } else {
                List(batches) { batch in
                    NavigationLink {
                        MemoryImportDetailView(batch: batch)
                    } label: {
                        VStack(alignment: .leading, spacing: 4) {
                            HStack {
                                Label("ChatGPT", systemImage: "sparkles")
                                Spacer()
                                Text(memoryImportStatusLabel(batch))
                                    .font(.caption)
                                    .foregroundStyle(memoryImportStatusColor(batch))
                            }
                            Text(memoryDateTime(batch.startedAt))
                                .font(.footnote)
                                .foregroundStyle(.secondary)
                            Text(memoryImportSummary(batch))
                                .font(.footnote)
                                .foregroundStyle(.secondary)
                        }
                        .padding(.vertical, 3)
                    }
                }
                .listStyle(.insetGrouped)
                .routes05ContextSurface()
            }
        }
        .navigationTitle("Імпорти")
        .navigationBarTitleDisplayMode(.inline)
        .task { await load() }
        .refreshable { await load() }
    }

    private func load() async {
        isLoading = true
        defer { isLoading = false }
        do {
            batches = try await MainProductAPI.shared.memoryImports()
            error = nil
        } catch {
            self.error = error
        }
    }
}

private struct MemoryImportDetailView: View {
    let batch: OrbitMemoryImportBatch

    var body: some View {
        List {
            Section("Джерело") {
                LabeledContent("Імпорт", value: "ChatGPT")
                LabeledContent("Стан", value: memoryImportStatusLabel(batch))
                LabeledContent("Початок", value: memoryDateTime(batch.startedAt))
                if let completedAt = batch.completedAt { LabeledContent("Завершено", value: memoryDateTime(completedAt)) }
            }
            Section("Підсумок") {
                LabeledContent("Розмов проаналізовано", value: String(batch.conversations))
                LabeledContent("Кандидатів у пам’ять", value: String(batch.candidates))
                LabeledContent("Додано або оновлено", value: String(batch.operationsCreated))
                if batch.duplicatesSkipped > 0 { LabeledContent("Дублікати пропущено", value: String(batch.duplicatesSkipped)) }
                if batch.credentialRejected > 0 { LabeledContent("Дані доступу не імпортовано", value: String(batch.credentialRejected)) }
                if batch.needsReview > 0 { LabeledContent("Потребує перевірки", value: String(batch.needsReview)) }
            }
            Section {
                Text("Orbit зберігає лише підсумок імпорту та походження пам’яті. Сирий архів не показується в застосунку.")
                    .font(.footnote)
                    .foregroundStyle(.secondary)
            }
        }
        .navigationTitle("Імпорт ChatGPT")
        .navigationBarTitleDisplayMode(.inline)
    }
}

private func memoryImportStatusLabel(_ batch: OrbitMemoryImportBatch) -> String {
    switch batch.phase {
    case "analysis": "Аналіз"
    case "ready": "Готово до імпорту"
    case "applying": "Імпортується"
    case "completed": "Завершено"
    case "failed": "Помилка"
    default:
        switch batch.status {
        case "completed": "Завершено"
        case "failed": "Помилка"
        default: "Очікує"
        }
    }
}

private func memoryImportStatusColor(_ batch: OrbitMemoryImportBatch) -> Color {
    switch batch.phase {
    case "completed": .green
    case "failed": .red
    case "ready", "analysis", "applying": .orange
    default: .secondary
    }
}

private func memoryImportSummary(_ batch: OrbitMemoryImportBatch) -> String {
    if batch.phase == "completed" { return "\(batch.operationsCreated) змін у пам’яті · \(batch.duplicatesSkipped) дублікатів пропущено" }
    return "\(batch.conversations) розмов · \(batch.candidates) кандидатів у пам’ять"
}

private struct MemoryAssertionRow: View {
    let assertion: OrbitMemoryAssertion

    var body: some View {
        HStack(spacing: 12) {
            Image(systemName: assertion.status == "active" ? "brain.head.profile" : "clock.arrow.circlepath")
                .foregroundStyle(assertion.status == "active" ? .indigo : .secondary)
                .frame(width: 28)
            VStack(alignment: .leading, spacing: 4) {
                Text(assertion.subjectName).font(.subheadline.weight(.semibold))
                Text(assertion.valueText).font(.body).lineLimit(2)
                HStack(spacing: 6) {
                    Text(memoryPredicateLabel(assertion.predicate))
                    Text("·")
                    Text(memoryStatusLabel(assertion.status))
                }
                .font(.caption)
                .foregroundStyle(assertion.status == "active" ? Color.secondary : Color.orange)
            }
        }
        .padding(.vertical, 4)
    }
}

private struct MemoryAssertionDetailView: View {
    let assertion: OrbitMemoryAssertion
    var onPropose: (() -> Void)? = nil
    let onCorrect: () -> Void
    @ObservedObject private var permissions = OrbitPermissionStore.shared

    var body: some View {
        List {
            Section {
                Text(assertion.valueText)
                    .font(.title3.weight(.medium))
                    .textSelection(.enabled)
            } header: {
                Text(memoryPredicateLabel(assertion.predicate))
            }
            Section("Стан") {
                LabeledContent("Статус", value: memoryStatusLabel(assertion.status))
                LabeledContent("Кому належить", value: assertion.subjectName)
                if let observedAt = assertion.observedAt { LabeledContent("Помічено", value: memoryDateTime(observedAt)) }
                if let validFrom = assertion.validFrom { LabeledContent("Дійсне від", value: memoryDate(validFrom)) }
                if let validTo = assertion.validTo { LabeledContent("Дійсне до", value: memoryDate(validTo)) }
            }
            if assertion.status == "superseded" {
                Section("Наступна інформація") {
                    if let successor = assertion.successor {
                        NavigationLink {
                            MemorySuccessorDetailView(successor: successor, subjectName: assertion.subjectName, predicate: assertion.predicate)
                        } label: {
                            VStack(alignment: .leading, spacing: 4) {
                                Text(successor.valueText).font(.body.weight(.medium))
                                Text(memoryStatusLabel(successor.status)).font(.caption).foregroundStyle(.secondary)
                            }
                        }
                    } else {
                        Text("Новіше значення недоступне")
                            .foregroundStyle(.secondary)
                    }
                }
            }
            Section("Походження") {
                LabeledContent("Джерело", value: memorySourceLabel(assertion.sourceType))
                if let timestamp = assertion.sourceTimestamp { LabeledContent("Дата джерела", value: memoryDateTime(timestamp)) }
                Text("Orbit зберігає історію змін, щоб старі відомості не ставали поточними непомітно.")
                    .font(.footnote).foregroundStyle(.secondary)
            }
            if !assertion.canCorrect, assertion.status == "active", assertion.valueType == "text", let onPropose, permissions.allows(.proposeSharedFact) {
                Section {
                    Button { onPropose() } label: {
                        Label("Запропонувати виправлення", systemImage: "text.badge.plus")
                    }
                } footer: {
                    Text("Затверджений факт не зміниться, доки дорослий не підтвердить пропозицію.")
                }
            }
            if assertion.canCorrect {
                Section {
                    Button { onCorrect() } label: {
                        Label("Виправити цю інформацію", systemImage: "pencil")
                    }
                } footer: {
                    Text("Нова відповідь замінить цю як актуальну, а попередня залишиться в історії.")
                }
            }
        }
        .navigationTitle("Пам’ять")
        .navigationBarTitleDisplayMode(.inline)
    }
}

private struct MemorySuccessorDetailView: View {
    let successor: OrbitMemorySuccessor
    let subjectName: String
    let predicate: String

    var body: some View {
        List {
            Section {
                Text(successor.valueText)
                    .font(.title3.weight(.medium))
                    .textSelection(.enabled)
            } header: {
                Text(memoryPredicateLabel(predicate))
            }
            Section("Стан") {
                LabeledContent("Статус", value: memoryStatusLabel(successor.status))
                LabeledContent("Кому належить", value: subjectName)
                if let observedAt = successor.observedAt { LabeledContent("Помічено", value: memoryDateTime(observedAt)) }
                if let validFrom = successor.validFrom { LabeledContent("Дійсне від", value: memoryDate(validFrom)) }
                if let validTo = successor.validTo { LabeledContent("Дійсне до", value: memoryDate(validTo)) }
            }
        }
        .navigationTitle("Наступна інформація")
        .navigationBarTitleDisplayMode(.inline)
    }
}

private struct MemoryCorrectionSheet: View {
    @Environment(\.dismiss) private var dismiss
    let assertion: OrbitMemoryAssertion
    var isProposal = false
    let onSave: (String) async throws -> Void
    @State private var correction = ""
    @State private var isSaving = false
    @State private var error: Error?

    var body: some View {
        NavigationStack {
            Form {
                Section("Поточна інформація") {
                    Text(assertion.valueText).foregroundStyle(.secondary)
                }
                Section("Правильна інформація") {
                    TextField("Введіть нове значення", text: $correction, axis: .vertical)
                        .lineLimit(2 ... 5)
                }
                Section {
                    Text(isProposal ? "Це лише пропозиція: поточний факт залишиться без змін, доки дорослий не підтвердить її." : "Orbit збереже нове значення як актуальне, а попереднє — як історію.")
                        .font(.footnote).foregroundStyle(.secondary)
                }
            }
            .navigationTitle(isProposal ? "Запропонувати виправлення" : "Виправити пам’ять")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) { Button("Скасувати") { dismiss() } }
                ToolbarItem(placement: .confirmationAction) {
                    Button(isProposal ? "Надіслати" : "Зберегти") { Task { await save() } }
                        .disabled(correction.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty || isSaving)
                }
            }
            .alert("Не вдалося зберегти", isPresented: .constant(error != nil)) {
                Button("Гаразд") { error = nil }
            } message: { Text(error?.localizedDescription ?? "Спробуйте ще раз.") }
        }
    }

    private func save() async {
        isSaving = true
        defer { isSaving = false }
        do {
            try await onSave(correction.trimmingCharacters(in: .whitespacesAndNewlines))
            dismiss()
        } catch { self.error = error }
    }
}

private struct MemoryProposalsReviewView: View {
    @State private var proposals: [OrbitMemoryProposal] = []
    @State private var isLoading = true
    @State private var error: Error?

    var body: some View {
        List {
            if proposals.isEmpty && !isLoading {
                ContentUnavailableView("Немає пропозицій", systemImage: "tray", description: Text("Нових пропозицій від родини немає."))
            }
            ForEach(proposals) { proposal in
                VStack(alignment: .leading, spacing: 8) {
                    Text(proposal.kind == "correct" ? "Пропозиція виправлення" : "Новий факт").font(.caption).foregroundStyle(.secondary)
                    Text(proposal.value).font(.body.weight(.medium))
                    HStack {
                        Button("Затвердити") { Task { await decide(proposal, approve: true) } }.buttonStyle(.borderedProminent)
                        Button("Відхилити", role: .destructive) { Task { await decide(proposal, approve: false) } }.buttonStyle(.bordered)
                    }
                }
                .padding(.vertical, 4)
            }
        }
        .navigationTitle("Пропозиції")
        .navigationBarTitleDisplayMode(.inline)
        .overlay { if isLoading { ProgressView() } }
        .task { await load() }
        .alert("Не вдалося виконати", isPresented: .constant(error != nil)) {
            Button("Гаразд") { error = nil }
        } message: { Text(error?.localizedDescription ?? "Спробуйте ще раз.") }
    }

    private func load() async {
        isLoading = true
        defer { isLoading = false }
        do { proposals = try await MainProductAPI.shared.pendingMemoryProposals() } catch { self.error = error }
    }

    private func decide(_ proposal: OrbitMemoryProposal, approve: Bool) async {
        do {
            try await MainProductAPI.shared.decideMemoryProposal(id: proposal.id, approve: approve)
            proposals.removeAll { $0.id == proposal.id }
        } catch { self.error = error }
    }
}

private struct MemoryRelationshipRow: View {
    let relationship: OrbitMemoryRelationship
    var body: some View {
        Label {
            VStack(alignment: .leading, spacing: 3) {
                Text("\(relationship.subjectName) · \(relationship.relationType)").font(.subheadline.weight(.semibold))
                Text(relationship.objectName).foregroundStyle(.secondary)
            }
        } icon: { Image(systemName: "arrow.triangle.branch").foregroundStyle(.teal) }
    }
}

private struct MemoryEventRow: View {
    let event: OrbitMemoryEvent
    var body: some View {
        Label {
            VStack(alignment: .leading, spacing: 3) {
                Text(event.summary).font(.subheadline.weight(.semibold)).lineLimit(3)
                if let date = event.occurredFrom { Text(date, style: .date).font(.caption).foregroundStyle(.secondary) }
            }
        } icon: { Image(systemName: "calendar.badge.clock").foregroundStyle(.orange) }
    }
}

private func memorySearchEmptyDescription(showHistory: Bool) -> String {
    showHistory ? "Спробуйте інше слово або сховайте історичні записи." : "Спробуйте інше слово або увімкніть перегляд історії."
}

private func memoryDateTime(_ date: Date) -> String {
    let formatter = DateFormatter()
    formatter.locale = Locale(identifier: "uk_UA")
    formatter.dateStyle = .long
    formatter.timeStyle = .short
    return formatter.string(from: date)
}

private func memoryDate(_ date: Date) -> String {
    let formatter = DateFormatter()
    formatter.locale = Locale(identifier: "uk_UA")
    formatter.dateStyle = .long
    formatter.timeStyle = .none
    return formatter.string(from: date)
}

private func memoryPredicateLabel(_ predicate: String) -> String {
    switch predicate {
    case "preferred_drink", "preference": "Уподобання"
    case "grade", "school_class": "Освіта"
    case "job", "employer": "Робота"
    case "address", "home_address": "Дім"
    case "vehicle": "Автомобіль"
    default: predicate.replacingOccurrences(of: "_", with: " ").capitalized
    }
}

private func memoryStatusLabel(_ status: String) -> String {
    switch status {
    case "active": "Актуальне"
    case "superseded": "Замінено новішою інформацією"
    case "retracted": "Відкликано"
    case "disputed": "Потребує уточнення"
    default: "Історичне"
    }
}

private func memorySourceLabel(_ source: String?) -> String {
    switch source {
    case "user_chat_message": "Розмова з Orbit"
    case "manual_confirmation": "Ручне уточнення"
    case "chatgpt_export": "Імпорт ChatGPT"
    case "tool/runtime_verified": "Підтверджена дія"
    default: "Orbit"
    }
}

struct OrbitSettingsView: View {
    @EnvironmentObject private var authentication: OrbitAuthentication
    @EnvironmentObject private var appLock: OrbitAppLock
    @EnvironmentObject private var audioOptions: AudioOptions
    @State private var showingAudio = false
    @State private var serverOnline: Bool?
    @State private var showsChangeUserConfirmation = false
    @State private var showsAccountLogin = false
    @AppStorage("orbit.chat.showTimestamps") private var showChatTimestamps = false
    @AppStorage("orbit.chat.compact") private var compactChat = false
    @AppStorage("orbit.chat.haptics") private var chatHaptics = true
    @AppStorage("orbit.appearance") private var appearance = "system"

    var body: some View {
            List {
                Section {
                    Routes05ContextHeader(
                        section: "system",
                        eyebrow: "SYSTEM / 19",
                        title: "Налаштування",
                        detail: "Приватність, голос і вигляд застосунку на цьому пристрої.",
                        accent: Routes05Tokens.yellow
                    )
                    .listRowInsets(EdgeInsets(top: 8, leading: 16, bottom: 4, trailing: 16))
                    .listRowBackground(Color.clear)
                }
                Section("Профіль") {
                    Label(authentication.displayName ?? "Активний профіль", systemImage: "person.crop.circle")
                    Button("Змінити профіль на цьому iPhone", role: .destructive) { showsChangeUserConfirmation = true }
                }
                Section("Orbit акаунт") {
                    if authentication.hasAccountSession {
                        Label {
                            Text("Ви увійшли як \(authentication.displayName ?? "активний профіль")")
                        } icon: {
                            Image(systemName: "person.crop.circle.badge.checkmark")
                        }
                        Button("Вийти з акаунта Orbit", role: .destructive) {
                            Task { await authentication.logout() }
                        }
                    } else if authentication.isPaired {
                        Label("Цей iPhone активовано", systemImage: "iphone")
                        Button("Увійти в акаунт Orbit") { showsAccountLogin = true }
                        Text("Поточна активація цього iPhone залишиться доступною після входу.")
                            .font(.footnote)
                            .foregroundStyle(.secondary)
                    }
                }
                SchoolRemindersMirrorSettingsRow()
                Section("Голос") {
                    Button { showingAudio = true } label: { LabeledContent("Обробка мікрофона", value: audioOptions.voiceProcessingModeLabel) }
                    LabeledContent("Стан голосу", value: "Готовий до запуску")
                }
                Section("Захист застосунку") {
                    Toggle("Face ID / Touch ID", isOn: Binding(
                        get: { appLock.isEnabled },
                        set: { enabled in
                            if enabled {
                                Task { _ = await appLock.enable() }
                            } else {
                                appLock.disable()
                            }
                        }
                    ))
                    Text("Після переходу Main Orbit у фон застосунок попросить Face ID, Touch ID або код-пароль. Активний голосовий сеанс не переривається.")
                        .font(.footnote)
                        .foregroundStyle(.secondary)
                    LabeledContent("Доступний захист", value: appLock.availabilityDescription)
                }
                Section("Чат") {
                    Toggle("Показувати час повідомлень", isOn: $showChatTimestamps)
                    Toggle("Компактний вигляд", isOn: $compactChat)
                    Toggle("Легкий відгук під час надсилання", isOn: $chatHaptics)
                    Text("Ці параметри діють лише на цьому iPhone.")
                        .font(.footnote).foregroundStyle(.secondary)
                }
                Section("Вигляд") {
                    Picker("Тема", selection: $appearance) {
                        Text("Системна").tag("system")
                        Text("Світла").tag("light")
                        Text("Темна").tag("dark")
                    }
                }
                Section("Стан") {
                    LabeledContent("Сервер") {
                        HStack(spacing: 4) {
                            if serverOnline == true {
                                Image(systemName: "checkmark.circle.fill")
                                    .foregroundStyle(.green)
                                    .accessibilityHidden(true)
                            }
                            Text(serverOnline == true ? "Доступний" : serverOnline == false ? "Недоступний" : "Перевірка…")
                        }
                    }
                    LabeledContent("Telegram", value: "Керується сервером")
                    LabeledContent("Версія / збірка", value: "\(Bundle.main.infoDictionary?["CFBundleShortVersionString"] as? String ?? "—") (\(Bundle.main.infoDictionary?["CFBundleVersion"] as? String ?? "—"))")
                }
                Section("Інструменти та інтеграції") {
                    NavigationLink { OrbitToolsView() } label: { Label("Інструменти", systemImage: "wrench.and.screwdriver") }
                }
                Section("Про Orbit") { Text("Main Orbit — сімейний AI-помічник. Orbit Mini залишається окремим клієнтом для голосу без рук.").font(.footnote).foregroundStyle(.secondary) }
            }
            .listStyle(.insetGrouped)
            .routes05ContextSurface()
            .navigationTitle("Налаштування")
            .navigationBarTitleDisplayMode(.inline)
            .sheet(isPresented: $showingAudio) { AudioOptionsSheet() }
            .sheet(isPresented: $showsAccountLogin) { OrbitAccountLoginSheet() }
            .task { await checkServer() }
            .confirmationDialog("Змінити профіль на цьому iPhone?", isPresented: $showsChangeUserConfirmation) {
                Button("Змінити профіль", role: .destructive) { authentication.forgetDevice() }
                Button("Скасувати", role: .cancel) {}
            } message: {
                Text("Це видалить активацію цього iPhone і всі локальні сесії. Для повторної активації знадобиться новий одноразовий код. Вихід з акаунта Orbit у розділі акаунта залишає активацію iPhone.")
            }
    }
    private func checkServer() async {
        guard let url = URL(string: "https://voice.orbit.opik.net/healthz") else { return }
        do { let (_, response) = try await URLSession.shared.data(from: url); serverOnline = (response as? HTTPURLResponse)?.statusCode == 200 }
        catch { serverOnline = false }
    }
}

private struct OrbitAccountLoginSheet: View {
    @EnvironmentObject private var authentication: OrbitAuthentication
    @Environment(\.dismiss) private var dismiss
    @State private var login = ""
    @State private var password = ""
    @State private var errorMessage: String?
    @State private var isSigningIn = false

    var body: some View {
        NavigationStack {
            Form {
                Section("Вхід до Main Orbit") {
                    TextField("Логін", text: $login)
                        .textInputAutocapitalization(.never)
                        .autocorrectionDisabled()
                        .textContentType(.username)
                    SecureField("Пароль", text: $password)
                        .textContentType(.password)
                }
                if let errorMessage {
                    Section { Text(errorMessage).foregroundStyle(.red) }
                }
                Section {
                    Button {
                        Task { await signIn() }
                    } label: {
                        if isSigningIn { ProgressView() } else { Text("Увійти в акаунт Orbit") }
                    }
                    .frame(maxWidth: .infinity)
                    .disabled(login.isEmpty || password.isEmpty || isSigningIn)
                }
                Section {
                    Text("Вхід в акаунт не змінює активацію цього iPhone.")
                        .font(.footnote)
                        .foregroundStyle(.secondary)
                }
            }
            .navigationTitle("Orbit акаунт")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("Скасувати") { dismiss() }
                }
            }
        }
        .onChange(of: authentication.hasAccountSession) { _, isActive in
            if isActive { dismiss() }
        }
    }

    private func signIn() async {
        isSigningIn = true
        errorMessage = nil
        defer { isSigningIn = false }
        do {
            try await authentication.login(login: login, password: password)
        } catch {
            errorMessage = error.localizedDescription
        }
    }
}

private extension AudioOptions {
    var voiceProcessingModeLabel: String {
        switch voiceProcessingMode { case .automatic: "Автоматично"; case .platform: "Система"; case .software: "Програмно" }
    }
}
