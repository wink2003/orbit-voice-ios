import SwiftUI

// MARK: - Store

@MainActor @Observable
final class SchoolHubStore {
    enum Phase: Equatable {
        case idle, loading, loaded, failed
    }

    var itemsPhase: Phase = .idle
    var calendarPhase: Phase = .idle
    /// Pull-to-refresh status under the School home grid (same meaning as SchoolHubV2Store.refreshStatus).
    var refreshStatus: String?
    func refreshFromProvider() async {
        refreshStatus = "Оновлення: надсилаю запит…"
        do {
            let response = try await withSchoolRefreshTimeout { try await MainProductAPI.shared.refreshSchoolHub() }
            refreshStatus = "Оновлення: відповідь сервера OK (синхронізовано \(response.synced ?? 0), пропущено \(response.skipped ?? 0), помилок \(response.failed ?? 0))"
        } catch let error as OrbitHTTPResponseFailure {
            refreshStatus = "Оновлення: помилка HTTP \(error.status) \(error.code ?? "")"
        } catch {
            refreshStatus = "Оновлення: помилка \(String(describing: error).prefix(160))"
        }
    }
    var items: [OrbitSchoolItem] = []
    var events: [OrbitSchulmanagerCalendarEvent] = []
    var canonicalTasks: [OrbitSchoolTask] = []
    var studentNames: [String] = []
    var studentClass: String?
    var itemsLoadedOnce = false
    var calendarLoadedOnce = false
    var tasksLoadedOnce = false
    var taskCoverage: String?
    var taskCoverageTruncated = false
    var tasksPhase: Phase = .idle
    var actionTasksPhase: Phase = .idle
    private(set) var actionTasksLoadedOnce = false
    private var actionTasksReadForCurrentLoad = false
    var actionTasks: [OrbitSchoolActionTask] = []
    var actionCapability: SchoolActionsCapability = .unknown
    var calendarLinks: [String: String] = [:]
    private(set) var updatingTaskIDs: Set<String> = []
    private(set) var gate = SchoolHubLoadGate()
    #if DEBUG
    private let fixture: Routes05SchoolFixture?
    #endif
    var scopeKey: String? { gate.scopeKey }

    #if DEBUG
    init(fixture: Routes05SchoolFixture? = nil) {
        self.fixture = fixture
        if let fixture {
            items = fixture.items
            events = fixture.events
            canonicalTasks = fixture.tasks
            studentNames = fixture.studentNames
            itemsLoadedOnce = true
            calendarLoadedOnce = true
            tasksLoadedOnce = true
            itemsPhase = .loaded
            calendarPhase = .loaded
            tasksPhase = .loaded
            actionTasksPhase = .loaded
            actionCapability = .available
            taskCoverage = "all"
            gate.reset(to: "routes05-fixture")
        }
    }
    #endif

    func reset(to key: String) {
        gate.reset(to: key)
        items = []; events = []; canonicalTasks = []; actionTasks = []; studentNames = []; studentClass = nil
        actionCapability = .unknown
        actionTasksReadForCurrentLoad = false
        calendarLinks = [:]; updatingTaskIDs = []
        itemsLoadedOnce = false; calendarLoadedOnce = false; tasksLoadedOnce = false; actionTasksLoadedOnce = false; taskCoverage = nil; taskCoverageTruncated = false
        itemsPhase = .idle; calendarPhase = .idle; tasksPhase = .idle; actionTasksPhase = .idle
    }

    var letters: [SchoolHubLetter] {
        items.map { item in
            SchoolHubLetter(
                id: item.id, type: item.type,
                title: item.displayTitle,
                sender: item.sender,
                originalText: item.originalPlainText ?? item.originalGerman,
                translation: item.translationUkrainian, important: item.important,
                unread: item.unread, date: item.sourceTimestamp ?? item.importedAt
            )
        }
    }

    var hubEvents: [SchoolHubEvent] {
        events.map { SchoolHubEvent(uid: $0.uid, title: $0.title, description: $0.description, location: $0.location, startsAt: $0.startsAt, endsAt: $0.endsAt, allDay: $0.allDay, relevanceClass: $0.relevanceClass, audienceClass: $0.audienceClass, relevanceReason: $0.relevanceReason) }
    }

    var hubTasks: [SchoolHubTask] {
        let sourceTasks: [SchoolHubTask]
        if tasksLoadedOnce {
            sourceTasks = canonicalTasks.map { task in
                let state = actionTasks.first { $0.kind == "source" && $0.sourceItemId == task.sourceItemId && $0.sourceTaskKey == task.key }
                let effective = SchoolHubLogic.effectiveDue(dueAt: task.dueAt, allDay: task.allDay, planningDate: state?.planningDate)
                return SchoolHubTask(
                    id: task.id,
                    title: task.title,
                    action: task.action,
                    dueAt: effective.dueAt,
                    allDay: effective.allDay,
                    importance: task.importance,
                    target: task.target,
                    confidence: task.confidence,
                    reason: task.reason,
                    sourceItemId: task.sourceItemId,
                    sourceType: task.sourceType,
                    sourceExternalId: task.sourceExternalId,
                    actionID: state?.id,
                    sourceOrigin: items.first(where: { $0.id == task.sourceItemId })?.source,
                    dueEndAt: state?.planningDate == nil ? task.dueEndAt : nil,
                    status: state?.status ?? task.status ?? "open",
                    planningDate: state?.planningDate,
                    schoolDueAt: effective.schoolDueAt,
                    schoolDueAllDay: effective.schoolAllDay,
                    identityStable: task.stableIdentity ?? true,
                    calendarEventId: calendarLinks[task.id] ?? task.calendarEventId,
                    effectiveDueAt: state?.planningDate == nil ? task.effectiveDueAt : nil,
                    effectiveDueDateOrigin: state?.planningDate == nil ? task.effectiveDueDateOrigin : nil,
                    sources: (task.sources ?? []).map { SchoolTaskSourceLink(itemId: $0.itemId, title: $0.title, date: $0.date) }
                )
            }
        } else {
            sourceTasks = items.flatMap { item in
                (item.tasks ?? []).compactMap { task -> SchoolHubTask? in
                    guard let title = (task.title ?? task.action), !title.isEmpty else { return nil }
                    guard let key = task.key, !key.isEmpty else { return nil }
                    return SchoolHubTask(id: "\(item.id):\(key)", title: title, action: task.action, dueAt: task.dueAt, allDay: task.allDay ?? true, importance: task.importance, target: task.target, confidence: task.confidence, reason: task.reason, sourceItemId: item.id, sourceType: item.type, sourceExternalId: item.externalId)
                }
            }
        }
        let familyTasks = actionTasks.filter { $0.kind == "family" }.map { task in
            let effective = SchoolHubLogic.effectiveDue(dueAt: task.schoolDueAt, allDay: task.schoolDueAt == nil, planningDate: task.planningDate)
            return SchoolHubTask(id: "family:\(task.id)", title: task.title, action: task.description.isEmpty ? nil : task.description, dueAt: effective.dueAt, allDay: effective.allDay, importance: nil, target: nil, confidence: 1, reason: "Створено родиною в Orbit", sourceItemId: task.sourceItemId ?? "", kind: "family", actionID: task.id, status: task.status, planningDate: task.planningDate, schoolDueAt: effective.schoolDueAt, schoolDueAllDay: effective.schoolAllDay)
        }
        return sourceTasks + familyTasks
    }

    var openHubTasks: [SchoolHubTask] { hubTasks.filter { $0.status != "completed" } }

    var sourceDates: [String: Date] {
        Dictionary(items.compactMap { item in (item.sourceTimestamp ?? item.importedAt).map { (item.id, $0) } }, uniquingKeysWith: { first, _ in first })
    }

    func item(id: String) -> OrbitSchoolItem? { items.first { $0.id == id } }
    func calendarEvent(uid: String) -> OrbitSchulmanagerCalendarEvent? { events.first { $0.uid == uid } }

    func load() async {
        #if DEBUG
        if fixture != nil { return }
        #endif
        guard gate.token() != nil else { return }
        // The newest load supersedes older in-flight ones: a cancelled/stale request must not overwrite fresher state.
        gate.advance()
        guard let token = gate.token() else { return }
        itemsPhase = .loading
        calendarPhase = .loading
        tasksPhase = .loading
        actionTasksReadForCurrentLoad = false
        async let itemsResult: Void = loadItems(token)
        async let calendarResult: Void = loadCalendar(token)
        async let tasksResult: Void = loadTasks(token)
        async let actionTasksResult: Void = loadActionTasks(token)
        async let namesResult: Void = loadNames(token)
        async let classResult: Void = loadStudentClass(token)
        _ = await (itemsResult, calendarResult, tasksResult, actionTasksResult, namesResult, classResult)
    }

    private func loadItems(_ token: Int) async {
        do {
            let result = try await MainProductAPI.shared.schoolItems(filter: "all").items
            guard gate.accepts(token) else { return }
            items = result
            itemsLoadedOnce = true
            itemsPhase = .loaded
        } catch where SchoolHubErrors.isCancellation(error) {
            guard gate.accepts(token) else { return }
            itemsPhase = itemsLoadedOnce ? .loaded : .idle
        } catch {
            guard gate.accepts(token) else { return }
            itemsPhase = .failed
        }
    }

    private func loadCalendar(_ token: Int) async {
        let now = Date()
        do {
            let result = try await MainProductAPI.shared.schulmanagerCalendar(
                scope: "all",
                from: now.addingTimeInterval(-30 * 86400),
                to: now.addingTimeInterval(120 * 86400)
            )
            guard gate.accepts(token) else { return }
            events = result
            calendarLoadedOnce = true
            calendarPhase = .loaded
        } catch where SchoolHubErrors.isCancellation(error) {
            guard gate.accepts(token) else { return }
            calendarPhase = calendarLoadedOnce ? .loaded : .idle
        } catch {
            guard gate.accepts(token) else { return }
            calendarPhase = .failed
        }
    }

    private func loadTasks(_ token: Int) async {
        do {
            let result = try await MainProductAPI.shared.schoolTasks(coverage: "all")
            guard gate.accepts(token) else { return }
            canonicalTasks = result.tasks
            taskCoverage = result.coverage
            taskCoverageTruncated = result.truncated ?? false
            tasksLoadedOnce = true
            tasksPhase = .loaded
        } catch where SchoolHubErrors.isCancellation(error) {
            guard gate.accepts(token) else { return }
            tasksPhase = tasksLoadedOnce ? .loaded : .idle
        } catch {
            guard gate.accepts(token) else { return }
            // The letter payload still supplies a read-only fallback.  We keep
            // that state visible rather than pretending that the task endpoint
            // returned an empty list.
            tasksPhase = .failed
        }
    }

    private func loadNames(_ token: Int) async {
        if let profiles = try? await MainProductAPI.shared.familyProfiles(), gate.accepts(token) {
            studentNames = profiles.filter(\.isMinor).map(\.displayName)
        }
    }

    private func loadStudentClass(_ token: Int) async {
        let start = SchoolHubLogic.dayKey(of: Date())
        let end = SchoolHubLogic.addDays(7, to: start) ?? start
        guard let response = try? await MainProductAPI.shared.schoolOverview(start: start, end: end), gate.accepts(token) else { return }
        studentClass = response.overview.schoolClass
    }

    private func loadActionTasks(_ token: Int) async {
        do {
            let result = try await MainProductAPI.shared.schoolActionTasks(preserveHTTPStatus: true)
            guard gate.accepts(token) else { return }
            actionTasks = result.tasks
            // Readable is not writable: a read-only profile (child) sees the list without edit controls.
            actionCapability = SchoolActionsCapability.afterReadSucceeded(canWrite: OrbitPermissionStore.shared.allows(.schoolWrite))
            actionTasksPhase = .loaded
            actionTasksLoadedOnce = true
            actionTasksReadForCurrentLoad = true
        } catch where SchoolHubErrors.isCancellation(error) {
            guard gate.accepts(token) else { return }
            actionTasksPhase = actionTasksLoadedOnce ? .loaded : .idle
        } catch {
            guard gate.accepts(token) else { return }
            // A transient failure must not revoke what the last successful read established (write access, loaded list).
            let failure = Self.capability(for: error)
            actionTasksPhase = SchoolHubLogic.keepsLastActionList(after: failure, loadedOnce: actionTasksLoadedOnce) ? .loaded : .failed
            actionCapability = SchoolActionsCapability.afterFailure(current: actionCapability, error: failure)
        }
    }

    private static func capability(for error: Error) -> SchoolActionsCapability {
        if let authError = error as? OrbitChatAPIError, case .notPaired = authError {
            return .unauthorized
        }
        return SchoolActionsCapability.from(error: error)
    }

    func setTaskStatus(_ task: SchoolHubTask, completed: Bool) async throws {
        guard actionTasksPhase == .loaded else { throw SchoolHubActionError.unavailable }
        guard task.identityStable else { throw SchoolHubActionError.unstableIdentity }
        guard !updatingTaskIDs.contains(task.id) else { return }
        guard let mutationScope = gate.scopeKey, let mutationToken = gate.token() else { throw SchoolHubActionError.unavailable }
        updatingTaskIDs.insert(task.id)
        defer { updatingTaskIDs.remove(task.id) }
        do {
            let updated: OrbitSchoolActionTask
            if task.kind == "family", let actionID = task.actionID {
                updated = completed ? try await MainProductAPI.shared.completeSchoolActionTask(id: actionID) : try await MainProductAPI.shared.reopenSchoolActionTask(id: actionID)
            } else {
                guard !task.sourceItemId.isEmpty else { return }
                updated = completed ? try await MainProductAPI.shared.completeSourceSchoolTask(itemId: task.sourceItemId, taskKey: task.sourceTaskKey) : try await MainProductAPI.shared.reopenSourceSchoolTask(itemId: task.sourceItemId, taskKey: task.sourceTaskKey)
            }
            guard gate.scopeKey == mutationScope else { return }
            guard gate.accepts(mutationToken) else { return }
            actionTasks.removeAll { $0.id == updated.id }
            actionTasks.append(updated)
        } catch {
            // The outcome of a failed request is unknown; re-read the confirmed state instead of guessing.
            if let token = gate.token() { await loadActionTasks(token) }
            throw error
        }
    }

    /// Sets/changes the family's planned date (`YYYY-MM-DD`). Orbit-owned: the school's deadline and the source task are untouched.
    func setPlanningDate(_ task: SchoolHubTask, dayKey: String) async throws {
        guard actionTasksPhase == .loaded else { throw SchoolHubActionError.unavailable }
        guard task.identityStable else { throw SchoolHubActionError.unstableIdentity }
        guard SchoolHubLogic.date(fromDayKey: dayKey) != nil else { return }
        guard !updatingTaskIDs.contains(task.id) else { return }
        guard let mutationScope = gate.scopeKey, let mutationToken = gate.token() else { throw SchoolHubActionError.unavailable }
        updatingTaskIDs.insert(task.id)
        defer { updatingTaskIDs.remove(task.id) }
        do {
            let updated: OrbitSchoolActionTask
            let revision = task.actionID.flatMap { id in actionTasks.first { $0.id == id }?.revision }
            if task.kind == "family", let actionID = task.actionID {
                updated = try await MainProductAPI.shared.updateSchoolActionTask(id: actionID, planningDate: dayKey, revision: revision)
            } else {
                guard !task.sourceItemId.isEmpty else { return }
                updated = try await MainProductAPI.shared.planSourceSchoolTask(itemId: task.sourceItemId, taskKey: task.sourceTaskKey, planningDate: dayKey, revision: revision)
            }
            guard gate.scopeKey == mutationScope else { return }
            guard gate.accepts(mutationToken) else { return }
            actionTasks.removeAll { $0.id == updated.id }
            actionTasks.append(updated)
        } catch {
            // Unknown outcome: re-read the confirmed state instead of guessing.
            if let token = gate.token() { await loadActionTasks(token) }
            throw error
        }
    }

    func isUpdating(_ task: SchoolHubTask) -> Bool { updatingTaskIDs.contains(task.id) }

    func recordCalendarLink(taskID: String, eventID: String?) {
        calendarLinks[taskID] = eventID ?? "created"
    }

    func refreshActionCapability() async {
        guard gate.token() != nil else { return }
        actionTasksReadForCurrentLoad = false
        await loadActionTasks(gate.token() ?? 0)
    }

    func createFamilyTask(title: String, description: String, planningDate: String?) async throws {
        guard let mutationScope = gate.scopeKey, let mutationToken = gate.token() else { throw SchoolHubActionError.unavailable }
        _ = try await MainProductAPI.shared.createSchoolActionTask(title: title, description: description, planningDate: planningDate)
        guard gate.scopeKey == mutationScope else { return }
        let refreshedTasks = try await MainProductAPI.shared.schoolActionTasks().tasks
        guard gate.scopeKey == mutationScope else { return }
        guard gate.accepts(mutationToken) else { return }
        actionTasks = refreshedTasks
        actionTasksLoadedOnce = true
        actionTasksPhase = .loaded
        actionTasksReadForCurrentLoad = true
    }
}

// MARK: - School Hub v2

fileprivate enum SchoolV2Section: Hashable { case overview, exams, timetable }

private struct SchoolHubV2View: View {
    let studentLabel: String?
    let initialSection: SchoolV2Section
#if DEBUG
    private let debugFixture: Routes05SchoolFixture?
#endif
    @State private var store = SchoolHubV2Store()
    @State private var tab = 0
    @State private var gradeExam: OrbitSchoolHubV2Exam?
    @State private var didScrollToNextExam = false

    init(studentLabel: String?, initialSection: SchoolV2Section = .overview) {
        self.studentLabel = studentLabel
        self.initialSection = initialSection
#if DEBUG
        self.debugFixture = nil
#endif
        _tab = State(initialValue: initialSection == .exams ? 1 : initialSection == .timetable ? 2 : 0)
    }

#if DEBUG
    init(studentLabel: String?, initialSection: SchoolV2Section = .overview, fixture: Routes05SchoolFixture) {
        self.studentLabel = studentLabel
        self.initialSection = initialSection
        self.debugFixture = fixture
        _store = State(initialValue: SchoolHubV2Store(fixture: fixture))
        _tab = State(initialValue: initialSection == .exams ? 1 : initialSection == .timetable ? 2 : 0)
    }
#endif

    var body: some View {
        Group {
            switch store.phase {
            case .loading, .idle: ProgressView("Завантажуємо шкільні дані…")
            case .unauthorized: SchoolV2StateView(title: "Потрібна авторизація", message: "Активуйте цей iPhone для перегляду шкільних даних.", icon: "lock", retry: nil)
            case .forbidden: SchoolV2StateView(title: "Доступ обмежено", message: "Цей профіль не має доступу до шкільного простору.", icon: "hand.raised", retry: nil)
            case .unavailable: SchoolV2StateView(title: "Школа тимчасово недоступна", message: "Спробуйте ще раз пізніше. Синхронізація з провайдером із цього екрана не запускається.", icon: "cloud.slash", retry: reload)
            case .failed: SchoolV2StateView(title: "Не вдалося завантажити", message: "Перевірте з’єднання й повторіть спробу." + (store.errorText.map { " (\($0))" } ?? ""), icon: "exclamationmark.triangle", retry: reload)
            case .notSynced: content
            case .stale: content
            case .empty: content
            case .ready: content
            }
        }
        .navigationTitle("")
        .navigationBarTitleDisplayMode(.inline)
        .task(id: store.weekStart) {
#if DEBUG
            if debugFixture == nil { store.startLoad() }
#else
            store.startLoad()
#endif
        }
        .refreshable { await store.refreshFromProvider(); await store.load() }
#if DEBUG
        .task(id: "exams-\(store.phase)-\(store.exams.count)") {
            guard initialSection == .exams, store.phase == .ready, !store.exams.isEmpty else { return }
            await Task.yield()
            Routes05DebugCapture.markReady(route: "exams", contentCount: store.exams.count)
        }
#endif
    }

    private var content: some View {
        VStack(spacing: 0) {
            Routes05ContextHeader(
                section: "school",
                eyebrow: tab == 1 ? "SCHOOL / UPCOMING" : "WEEK / TIMETABLE",
                title: tab == 1 ? "Контрольні.\nСпокійно." : timetableTitle,
                detail: "Підтверджуйте інформацію джерелом; стан покриття відображається нижче.",
                accent: initialSection == .exams ? Routes05Tokens.lilac : Routes05Tokens.mint
            )
            if tab != 1 { weekToolbar }
            Picker("Розділ", selection: $tab) {
                Text("Огляд").tag(0)
                Text("Іспити").tag(1)
                Text("Розклад").tag(2)
            }
            .pickerStyle(.segmented)
            .padding(.horizontal, 16).padding(.vertical, 10)
            if let refreshStatus = store.refreshStatus {
                Text(refreshStatus).font(.caption2.monospaced()).foregroundStyle(.secondary).padding(.horizontal, 16)
            }
            if let freshness = store.freshness {
                HStack(spacing: 6) {
                    let state = tab == 2 ? store.timetableCoverageState : store.coverageState
                    Image(systemName: state == "READY_WITH_DATA" ? "checkmark.circle.fill" : state == "READY_EMPTY" ? "checkmark.circle" : "clock.badge.exclamationmark")
                    Text(state == "READY_WITH_DATA" && tab == 2 && store.visibleTimetable.isEmpty ? "Не отримано уроків для вибраного тижня" : state == "READY_WITH_DATA" ? "Дані за тиждень оновлено" : state == "READY_EMPTY" ? "Тиждень перевірено: даних немає" : state == "NOT_SYNCED" ? "Тиждень ще не синхронізовано" : state == "STALE" ? "Дані можуть бути застарілими" : "Дані тимчасово недоступні")
                    if let label = OrbitFreshness.label(from: freshness.observedAt) { Text("· \(label)") }
                    if store.outOfRangeTimetableCount > 0 {
                        Text("· \(store.outOfRangeTimetableCount) поза тижнем не показано")
                    }
                    Spacer()
                }
                .font(.caption).foregroundStyle(.secondary).padding(.horizontal, 16).padding(.bottom, 4)
            }
            switch tab {
            case 1: examsView
            case 2: timetableView
            default: overviewView
            }
        }
        .background(Routes05Tokens.canvas.ignoresSafeArea())
    }

    private var timetableTitle: String {
        guard let value = store.overview?.schoolClass?.trimmingCharacters(in: .whitespacesAndNewlines), !value.isEmpty else { return "Розклад." }
        return "Розклад\n\(value)."
    }

    private var weekToolbar: some View {
        HStack {
            Button { store.shiftWeek(-7) } label: { Image(systemName: "chevron.left") }
                .accessibilityLabel("Попередній тиждень")
            Spacer()
            Text("\(SchoolHubFormat.shortDay(store.weekStart)) – \(SchoolHubFormat.shortDay(SchoolHubLogic.addDays(6, to: store.weekStart) ?? store.weekStart))")
                .font(.subheadline.weight(.semibold))
            Spacer()
            Button { store.shiftWeek(7) } label: { Image(systemName: "chevron.right") }
                .accessibilityLabel("Наступний тиждень")
        }
        .frame(minHeight: 40).padding(.horizontal, 16)
    }

    private var overviewView: some View {
        List {
            Section {
                Routes05ContextHeader(section: "school", eyebrow: "SCHOOL / OVERVIEW", title: "Школа.\nНа зв’язку.", detail: "Підтверджені дані тижня для активного учнівського профілю.", accent: Routes05Tokens.mint)
            }
            Section {
                VStack(alignment: .leading, spacing: 5) {
                    Text("Шкільний простір").font(.title3.weight(.semibold))
                    Text(studentLabel ?? "Поточний учень")
                        .font(.subheadline).foregroundStyle(.secondary)
                }.padding(.vertical, 6)
            }
            Section("Найближчі іспити") {
                if store.coverageState == "NOT_SYNCED" { Text("Дані за цей тиждень ще не завантажені.").foregroundStyle(.secondary) }
                else if ["PARTIAL", "UNAVAILABLE", "ERROR"].contains(store.coverageState) { Text("Дані за цей тиждень тимчасово недоступні.").foregroundStyle(.secondary) }
                else if store.exams.isEmpty { Text("Іспитів за цей період немає.").foregroundStyle(.secondary) }
                else { ForEach(store.exams) { examRow($0) } }
            }
            Section("Розклад") {
                Button { tab = 2 } label: { Label("Відкрити розклад (\(store.timetable.count) уроків)", systemImage: "calendar") }
            }
            if !(store.overview?.projects.isEmpty ?? true) {
                Section("Проєкти") { Text("Проєкти доступні в окремому оновленні.").foregroundStyle(.secondary) }
            }
        }.listStyle(.insetGrouped)
    }

    private var examsView: some View {
        ScrollViewReader { proxy in
        ScrollView {
            LazyVStack(alignment: .leading, spacing: 12) {
            if let failure = store.examsFailure { ContentUnavailableView { Label("Не вдалося завантажити іспити", systemImage: "exclamationmark.triangle") } description: { Text("Це помилка запиту, а не відсутність іспитів.") } actions: { if failure != .unauthorized && failure != .forbidden { Button("Повторити") { Task { await store.load() } }.buttonStyle(.bordered) } } }
            else if store.coverageState == "NOT_SYNCED" { ContentUnavailableView("Дані за цей тиждень ще не завантажені", systemImage: "clock.badge.exclamationmark", description: Text("Для вибраного тижня ще немає підтвердженої синхронізації.")) }
            else if ["PARTIAL", "UNAVAILABLE", "ERROR"].contains(store.coverageState) { ContentUnavailableView("Дані тимчасово недоступні", systemImage: "cloud.slash", description: Text("Стан синхронізації не підтверджено для цього тижня.")) }
            else if store.exams.isEmpty { ContentUnavailableView("Іспитів немає", systemImage: "checkmark.circle", description: Text("За вибраний період іспитів не знайдено.")) }
            else { ForEach(store.examWeeks, id: \.week) { week in
                Text("ТИЖДЕНЬ \(week.week)").font(.system(size: 10, weight: .black, design: .monospaced)).tracking(1.3).foregroundStyle(Routes05Tokens.secondary).frame(maxWidth: .infinity, alignment: .leading).padding(.horizontal, 16)
                ForEach(week.days, id: \.date) { day in
                    VStack(alignment: .leading, spacing: 6) {
                        HStack(alignment: .firstTextBaseline, spacing: 8) {
                            Text(SchoolHubFormat.long(day.date)).font(.headline.weight(.black)).foregroundStyle(Routes05Tokens.ink)
                            if day.date == nextExamDayKey, SchoolHubLogic.isUpcomingExamDay(day.date, todayKey: SchoolHubLogic.dayKey(of: Date())) {
                                Text("Наступний").font(.caption2.weight(.black)).padding(.horizontal, 7).padding(.vertical, 3).background(Routes05Tokens.mint.opacity(0.6), in: Capsule())
                            }
                        }
                        ForEach(day.exams) { exam in examRow(exam) }
                    }
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .padding(14)
                    .background(Routes05Tokens.surface)
                    .overlay(RoundedRectangle(cornerRadius: 4).stroke(Routes05Tokens.rule, lineWidth: 1))
                    .padding(.horizontal, 16)
                    .id(day.date)
                }
            } }
            if let end = store.examCoverageEnd { Text("Покриття іспитів: до \(SchoolHubFormat.long(end))").font(.caption).foregroundStyle(Routes05Tokens.secondary).padding(.horizontal, 16) }
            }
            .padding(.vertical, 8)
        }
        .novaDockAwareScrollContent()
        .onAppear { scrollToNextExam(proxy) }
        .onChange(of: store.exams.map(\.id)) { _, _ in scrollToNextExam(proxy) }
        .onDisappear { didScrollToNextExam = false }
        }
        .sheet(item: $gradeExam) { exam in
            ExamGradeSheet(exam: exam) { grade in try await store.setExamGrade(exam, grade: grade) }
        }
    }

    /// The exam day the page opens at: today or the first later one (the latest past one when nothing is ahead).
    private var nextExamDayKey: String? {
        SchoolHubLogic.examScrollTarget(dayKeys: store.exams.filter { !$0.isMovedOrRemoved }.map(\.dayKey), todayKey: SchoolHubLogic.dayKey(of: Date()))
    }

    private func scrollToNextExam(_ proxy: ScrollViewProxy) {
        guard !didScrollToNextExam, !store.exams.isEmpty, let target = nextExamDayKey else { return }
        didScrollToNextExam = true
        // Let the lazy list lay out before jumping (same pattern as the chat list).
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.25) { proxy.scrollTo(target, anchor: .top) }
    }

    private var timetableView: some View {
        if store.timetableFailure != nil {
            return AnyView(ContentUnavailableView { Label("Не вдалося завантажити розклад", systemImage: "exclamationmark.triangle") } description: { Text("Це помилка запиту, а не відсутність розкладу.") } actions: { Button("Повторити") { Task { await store.load() } }.buttonStyle(.bordered) })
        }
        let days = (0..<5).compactMap { SchoolHubLogic.addDays($0, to: store.weekStart) }
        let entries = store.visibleTimetable
        if entries.isEmpty {
            let state = store.timetableCoverageState
            let unsynced = state == "NOT_SYNCED"
            let unavailable = ["PARTIAL", "UNAVAILABLE", "ERROR", "READY_WITH_DATA"].contains(state)
            let title = unsynced ? "Дані за цей тиждень ще не завантажені" : unavailable ? "Дані розкладу не підтверджені для цього тижня" : state == "STALE" ? "Дані можуть бути застарілими" : "На цей тиждень уроків немає"
            let message = unsynced ? "Для вибраного тижня ще немає підтвердженої синхронізації." : unavailable ? "Не отримано уроків, що відповідають вибраному тижню. Перевірте джерело або оновіть дані." : state == "STALE" ? "Покриття може не відповідати актуальному розкладу." : "Джерело підтвердило, що за вибраний період уроків немає."
            return AnyView(ContentUnavailableView(title, systemImage: "calendar.badge.exclamationmark", description: Text(message)))
        }

        let lessonIndexes = Array(Set(entries.map(\.lessonIndex))).sorted()
        return AnyView(GeometryReader { proxy in
            let axisWidth: CGFloat = 38
            let gap: CGFloat = 3
            let columnWidth = SchoolHubLogic.timetableColumnWidth(totalWidth: proxy.size.width, axisWidth: axisWidth, gap: gap)
            ScrollView(.vertical) {
                VStack(alignment: .leading, spacing: 8) {
                    HStack(spacing: gap) {
                        Text("№").font(.caption2.weight(.black).monospaced()).frame(width: axisWidth, alignment: .leading)
                        ForEach(days, id: \.self) { day in
                            Text("\(SchoolHubFormat.weekdayShort(day).uppercased()) \(SchoolHubFormat.dayNumber(day))")
                                .font(.system(size: 9, weight: .black, design: .monospaced))
                                .lineLimit(1).minimumScaleFactor(0.7)
                                .frame(width: columnWidth, alignment: .center)
                        }
                    }
                    ForEach(lessonIndexes, id: \.self) { lessonIndex in
                        let rowHeight = max(72, CGFloat(days.map { day in
                            entries.filter { $0.localDate == day && $0.lessonIndex == lessonIndex }.count
                        }.max() ?? 0) * 56)
                        HStack(alignment: .top, spacing: gap) {
                            Text(String(format: "%02d", lessonIndex))
                                .font(.caption.weight(.bold).monospacedDigit())
                                .frame(width: axisWidth, height: rowHeight, alignment: .topLeading)
                            ForEach(days, id: \.self) { day in
                                let dayEntries = entries.filter { $0.localDate == day && $0.lessonIndex == lessonIndex }
                                if !dayEntries.isEmpty {
                                    Routes05TimetableCell(entries: dayEntries, lessonIndex: lessonIndex, width: columnWidth, height: rowHeight)
                                } else {
                                    RoundedRectangle(cornerRadius: 3)
                                        .stroke(Routes05Tokens.ink.opacity(0.18), lineWidth: 1)
                                        .frame(width: columnWidth, height: rowHeight)
                                        .overlay(Text("—").foregroundStyle(.secondary))
                                }
                            }
                        }
                    }
                }
                .padding(.horizontal, 16)
                .padding(.vertical, 12)
                .frame(maxWidth: .infinity, alignment: .leading)
            }
            .scrollIndicators(.visible)
            .accessibilityElement(children: .contain)
        })
    }

    private func examRow(_ exam: OrbitSchoolHubV2Exam) -> some View {
        VStack(alignment: .leading, spacing: 8) {
        VStack(alignment: .leading, spacing: 5) {
            HStack(alignment: .firstTextBaseline) {
                VStack(alignment: .leading, spacing: 2) {
                    Text(exam.subjectNameUk ?? exam.subject).font(.headline.weight(.bold))
                    if let full = exam.subjectNameUk, !full.isEmpty, full != exam.subject {
                        Text(exam.subject).font(.caption.weight(.semibold)).foregroundStyle(Routes05Tokens.secondary)
                    }
                }
                Spacer(minLength: 8)
                if let type = exam.typeName, !type.isEmpty {
                    Text(type).font(.caption.weight(.bold)).padding(.horizontal, 8).padding(.vertical, 4).background(Routes05Tokens.lilac.opacity(0.55), in: Capsule())
                }
                if exam.isMovedOrRemoved {
                    Text("Перенесено або скасовано").font(.caption.weight(.bold)).padding(.horizontal, 8).padding(.vertical, 4).background(Color.orange.opacity(0.28), in: Capsule())
                        .accessibilityLabel("Іспит більше не в Schulmanager: перенесено або скасовано")
                }
            }
            let details = [exam.room, exam.teacher].compactMap { $0 }.filter { !$0.isEmpty }
            if !details.isEmpty { Text(details.joined(separator: " · ")).font(.subheadline).foregroundStyle(Routes05Tokens.secondary) }
        }
        .accessibilityElement(children: .combine)
        HStack(spacing: 8) {
            if let grade = exam.grade {
                Text("Оцінка \(SchoolExamGrade.display(grade))").font(.caption.weight(.bold)).padding(.horizontal, 8).padding(.vertical, 4)
                    .background(Routes05Tokens.mint.opacity(0.55), in: Capsule())
                    .accessibilityLabel("Оцінка \(SchoolExamGrade.display(grade))")
            }
            Spacer(minLength: 0)
            if !(exam.isMovedOrRemoved && exam.grade == nil) { Button { gradeExam = exam } label: {
                Label(exam.grade == nil ? "Додати оцінку" : "Змінити", systemImage: exam.grade == nil ? "plus.circle" : "pencil").font(.caption.weight(.semibold))
            }
            .buttonStyle(.bordered).controlSize(.small)
            .accessibilityLabel(exam.grade == nil ? "Додати оцінку" : "Змінити оцінку")
            .orbitRequires(.schoolWrite) }
        }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }

    private func reload() { Task { await store.load() } }
}

/// Parent-entered grade for one exam (German scale). Saving goes through the store, which updates the list in place.
private struct ExamGradeSheet: View {
    let exam: OrbitSchoolHubV2Exam
    let save: (String?) async throws -> Void
    @Environment(\.dismiss) private var dismiss
    @State private var selection: String
    @State private var saving = false
    @State private var errorText: String?

    init(exam: OrbitSchoolHubV2Exam, save: @escaping (String?) async throws -> Void) {
        self.exam = exam
        self.save = save
        _selection = State(initialValue: exam.grade ?? "")
    }

    var body: some View {
        NavigationStack {
            Form {
                Section {
                    Text(exam.subjectNameUk ?? exam.subject).font(.headline)
                    Text(SchoolHubFormat.long(exam.dayKey)).foregroundStyle(.secondary)
                }
                if let errorText { Section { Text(errorText).foregroundStyle(.red) } }
                Section("Оцінка (шкала 1+ … 6)") {
                    Picker("Оцінка", selection: $selection) {
                        Text("Без оцінки").tag("")
                        ForEach(SchoolExamGrade.scale, id: \.self) { grade in Text(SchoolExamGrade.display(grade)).tag(grade) }
                    }
                    .pickerStyle(.wheel)
                }
            }
            .navigationTitle("Оцінка")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) { Button("Скасувати") { dismiss() } }
                ToolbarItem(placement: .confirmationAction) {
                    Button("Зберегти") { Task { await submit() } }.disabled(saving || selection == (exam.grade ?? ""))
                }
            }
            .disabled(saving)
        }
        .presentationDetents([.medium, .large])
    }

    private func submit() async {
        saving = true; errorText = nil
        do {
            try await save(selection.isEmpty ? nil : selection)
            dismiss()
        } catch {
            errorText = (error as? LocalizedError)?.errorDescription ?? "Не вдалося зберегти оцінку. Спробуйте ще раз."
        }
        saving = false
    }
}

private struct SchoolV2StateView: View {
    let title: String; let message: String; let icon: String; let retry: (() -> Void)?
    var body: some View {
        ScrollView {
            VStack(spacing: 16) {
                Routes05ContextHeader(
                    section: "school",
                    eyebrow: "SCHOOL / COVERAGE",
                    title: "Дані школи.\nПід контролем.",
                    detail: "Стан джерела відображається чесно; зовнішні записи залишаються лише для читання.",
                    accent: Routes05Tokens.mint
                )
                ContentUnavailableView { Label(title, systemImage: icon) } description: { Text(message) } actions: {
                    if let retry { Button("Повторити", action: retry).buttonStyle(.bordered) }
                }
                .padding(.vertical, 32)
            }
        }
        .background(Routes05Tokens.canvas)
    }
}

private struct SchoolActionsUnavailableView: View {
    let capability: SchoolActionsCapability
    let retry: () -> Void

    var body: some View {
        ContentUnavailableView {
            Label("Сімейні дії недоступні", systemImage: capability == .unavailable ? "lock.slash" : "exclamationmark.triangle")
        } description: {
            Text(capability.message)
        } actions: {
            Button("Перевірити знову", action: retry)
                .buttonStyle(.bordered)
        }
    }
}

private struct SchoolActionHistoryView: View {
    let store: SchoolHubStore
    @State private var phase: SchoolHubStore.Phase = .loading
    @State private var entries: [OrbitSchoolActionHistoryEntry] = []

    var body: some View {
        Group {
            if !store.actionCapability.canMutate {
                List {
                    Section {
                        Routes05ContextHeader(section: "discovery", eyebrow: "AUDIT / FAMILY ACTIONS", title: "Що\nзмінилось?", detail: "Історія лише Orbit-власних дій і підтверджених сервером результатів.", accent: Routes05Tokens.mint)
                    }
                    Section {
                        SchoolActionsUnavailableView(capability: store.actionCapability) { Task { await store.refreshActionCapability() } }
                    }
                }
                .listStyle(.plain)
            } else {
                historyList
            }
        }
        .navigationTitle("")
        .navigationBarTitleDisplayMode(.inline)
        .task { if store.actionCapability.canMutate { await reload() } }
        .refreshable { if store.actionCapability.canMutate { await reload() } }
    }

    private var historyList: some View {
        List {
            Section {
                Routes05ContextHeader(section: "discovery", eyebrow: "AUDIT / FAMILY ACTIONS", title: "Що\nзмінилось?", detail: "Історія лише Orbit-власних дій і підтверджених сервером результатів.", accent: Routes05Tokens.mint)
            }
            if phase == .failed {
                SchoolNotice(text: "Історія змін тимчасово недоступна. Спробуйте ще раз.", systemImage: "exclamationmark.triangle")
                Button("Повторити") { load() }.frame(minHeight: OrbitSpacing.minTarget)
            } else if phase == .loading {
                ProgressView().frame(maxWidth: .infinity)
            } else if entries.isEmpty {
                ContentUnavailableView("Історія порожня", systemImage: "clock.arrow.circlepath", description: Text("Тут з’являться зміни сімейних справ, чеклістів і нотаток."))
            } else {
                ForEach(entries) { entry in
                    VStack(alignment: .leading, spacing: 4) {
                        Text(historyTitle(entry)).font(.subheadline.weight(.semibold))
                        Text(entry.createdAt.formatted(date: .abbreviated, time: .shortened)).font(.caption).foregroundStyle(.secondary)
                    }
                    .frame(minHeight: OrbitSpacing.minTarget, alignment: .leading)
                }
            }
        }
    }

    private func load() { Task { await reload() } }

    private func reload() async {
        phase = .loading
        do {
            entries = try await MainProductAPI.shared.schoolActionHistory().history
            phase = .loaded
        } catch {
            phase = .failed
        }
    }

    private func historyTitle(_ entry: OrbitSchoolActionHistoryEntry) -> String {
        let action: String
        switch entry.action {
        case "created": action = "Створено"
        case "completed": action = "Позначено виконаним"
        case "reopened": action = "Повернуто у відкриті"
        case "updated": action = "Оновлено"
        case "archived": action = "Приховано"
        default: action = entry.action
        }
        return "\(action) · \(entry.entityType)"
    }
}

// MARK: - Formatting

private enum SchoolHubFormat {
    static func formatter(_ pattern: String) -> DateFormatter {
        let value = DateFormatter()
        value.locale = SchoolHubLogic.interfaceLocale
        value.timeZone = SchoolHubLogic.schoolTimeZone
        value.dateFormat = pattern
        return value
    }
    static func long(_ key: String) -> String {
        return SchoolHubLogic.localizedLongDay(key) ?? key
    }
    static func weekday(_ key: String) -> String {
        guard let date = SchoolHubLogic.date(fromDayKey: key) else { return "" }
        return formatter("EEEEE").string(from: date).uppercased()
    }
    static func dayNumber(_ key: String) -> String { String(Int(key.suffix(2)) ?? 0) }
    static func weekdayShort(_ key: String) -> String {
        guard let date = SchoolHubLogic.date(fromDayKey: key) else { return "" }
        return formatter("EE").string(from: date).capitalized
    }
    static func shortDay(_ key: String) -> String {
        guard let date = SchoolHubLogic.date(fromDayKey: key) else { return key }
        return formatter("d MMM").string(from: date)
    }
    static func month(_ key: String) -> String {
        guard let date = SchoolHubLogic.date(fromDayKey: key) else { return "" }
        return formatter("LLL").string(from: date)
    }
    static func daysFrom(_ today: String, to key: String) -> Int? {
        guard let a = SchoolHubLogic.date(fromDayKey: today), let b = SchoolHubLogic.date(fromDayKey: key) else { return nil }
        return Int((b.timeIntervalSince(a) / 86400).rounded())
    }
    static func relative(_ days: Int) -> String {
        switch days {
        case 0: "сьогодні"
        case 1: "завтра"
        case ..<0: "\(-days) д тому"
        default: "за \(days) д"
        }
    }
    static func time(_ event: SchoolHubEvent) -> String {
        if event.allDay { return "Увесь день" }
        guard let start = event.startsAt, let date = OrbitSchoolDateDecoding.date(from: start) else { return "Час не визначено" }
        var text = formatter("HH:mm").string(from: date)
        if let end = event.endsAt, let endDate = OrbitSchoolDateDecoding.date(from: end), endDate != date { text += "–" + formatter("HH:mm").string(from: endDate) }
        return text
    }
    static func due(_ task: SchoolHubTask) -> String? {
        guard let key = SchoolHubLogic.dayKey(for: task.dueAt, allDay: task.allDay) else { return nil }
        return long(key)
    }
}

private struct Routes05TimetableCell: View {
    let entries: [OrbitSchoolHubV2TimetableEntry]
    let lessonIndex: Int
    let width: CGFloat
    let height: CGFloat

    private var fill: Color {
        [Routes05Tokens.blue, Routes05Tokens.mint, Routes05Tokens.lilac, Routes05Tokens.yellow, Routes05Tokens.orange][(lessonIndex - 1) % 5]
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 5) {
            ForEach(entries) { entry in
                VStack(alignment: .leading, spacing: 5) {
                    Text(entry.subject)
                        .font(.subheadline.weight(.bold))
                        .foregroundStyle(Routes05Tokens.accentInk)
                        .lineLimit(2)
                    Text([entry.startsAtLocal ?? entry.startsAt, entry.room, entry.teacher].compactMap { $0 }.filter { !$0.isEmpty }.joined(separator: " · "))
                        .font(.caption2.monospacedDigit())
                        .foregroundStyle(Routes05Tokens.accentInk.opacity(0.78))
                        .lineLimit(3)
                    if entry.isCancelled {
                        Label("Скасовано", systemImage: "xmark.circle")
                            .font(.caption2.weight(.bold))
                            .foregroundStyle(Routes05Tokens.accentInk)
                    }
                }
            }
        }
        .padding(10)
        .frame(width: width, height: height, alignment: .topLeading)
        .background(fill)
        .overlay(Rectangle().stroke(Routes05Tokens.ink, lineWidth: 1))
        .accessibilityElement(children: .combine)
        .accessibilityLabel("Урок \(lessonIndex), \(entries.map(\.subject).joined(separator: ", "))")
    }
}

// MARK: - Shared components

private struct SchoolEvidenceBadge: View {
    let evidence: SchoolEvidence
    var body: some View {
        Label(evidence.title, systemImage: evidence.systemImage)
            .font(.caption2.weight(.semibold))
            .foregroundStyle(schoolEvidenceColor(evidence))
            .padding(.horizontal, 7).padding(.vertical, 3)
            .background(schoolEvidenceColor(evidence).opacity(0.14), in: Capsule())
            .accessibilityLabel("Довіра: \(evidence.title)")
    }
}

private func schoolEvidenceColor(_ evidence: SchoolEvidence) -> Color {
    switch evidence {
    case .sourceRecord: Color(red: 0.12, green: 0.56, blue: 0.30)
    case .interpretation: .accentColor
    case .needsVerification: Color(red: 0.70, green: 0.42, blue: 0.0)
    }
}

private struct SchoolTrustGlyph: View {
    let evidence: SchoolEvidence
    var body: some View {
        Image(systemName: evidence.systemImage)
            .font(.caption.weight(.semibold))
            .foregroundStyle(schoolEvidenceColor(evidence))
            .accessibilityLabel("Довіра: \(evidence.title)")
    }
}

private struct SchoolClassDot: View {
    let relevance: SchoolEventRelevance
    var body: some View {
        Group {
            switch relevance {
            case .ours: Circle().fill(Color.accentColor)
            case .likely: Circle().fill(Color.accentColor.opacity(0.35)).overlay(Circle().stroke(Color.accentColor, lineWidth: 1.5))
            case .uncertain, .unclassified: Circle().strokeBorder(Color.secondary, style: StrokeStyle(lineWidth: 1.5, dash: [2, 2]))
            case .unrelated, .staffOnly: RoundedRectangle(cornerRadius: 2).fill(Color.secondary.opacity(0.6))
            }
        }
        .frame(width: 9, height: 9)
        .accessibilityHidden(true)
    }
}

private struct SchoolRelevanceMarker: View {
    let relevance: SchoolEventRelevance
    var body: some View {
        HStack(spacing: 5) {
            SchoolClassDot(relevance: relevance)
            Text(relevance.title).font(.caption.weight(.medium)).foregroundStyle(relevance == .ours ? Color.accentColor : Color.secondary)
        }
        .accessibilityElement(children: .combine)
    }
}

private struct SchoolSectionHeader: View {
    let title: String
    var systemImage: String?
    var count: Int?
    var linkTitle: String?
    var link: (() -> Void)?
    var body: some View {
        HStack(spacing: 6) {
            Text(title.uppercased() + (count.map { " · \($0)" } ?? ""))
                .font(.caption.weight(.semibold)).foregroundStyle(.secondary)
                .accessibilityAddTraits(.isHeader)
            Spacer(minLength: 8)
            if let linkTitle, let link {
                Button(linkTitle, action: link).font(.caption.weight(.semibold)).textCase(nil)
            }
        }
        .textCase(nil)
    }
}

private struct SchoolNotice: View {
    let text: String
    let systemImage: String
    var body: some View {
        Label(text, systemImage: systemImage).font(.footnote).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
    }
}

private extension SchoolHubSection {
    var systemImage: String {
        switch self {
        case .overview: "house"
        case .letters: "envelope"
        case .calendar: "calendar"
        case .tasks: "checklist"
        }
    }
}

private func schoolDigestLines(store: SchoolHubStore) -> [String] {
    let now = Date()
    let today = SchoolHubLogic.dayKey(of: now)
    let tomorrow = SchoolHubLogic.addDays(1, to: today) ?? today
    let tasks = store.hubTasks
    let events = store.hubEvents
    let groups = SchoolHubLogic.groupTasks(tasks, today: today, sourceDates: store.sourceDates, now: now)
    let tomorrowCount = SchoolHubLogic.events(events, on: tomorrow).filter(SchoolHubLogic.isDayRelevant).count + SchoolHubLogic.tasks(tasks, dueOn: tomorrow).count
    return SchoolHubLogic.digest(.init(
        unreadLetters: store.letters.filter(\.unread).count, tomorrowEvents: tomorrowCount,
        overdueTasks: groups.overdue.count, datedTasks: groups.dated.count,
        undatedTasks: groups.undated.count + groups.undatedOlder.count,
        unclassifiedEvents: SchoolHubLogic.counts(events)[.unclassified] ?? 0
    ))
}

private struct SchoolDigestSheet: View {
    let store: SchoolHubStore
    @Environment(\.dismiss) private var dismiss
    var body: some View {
        let lines = schoolDigestLines(store: store)
        NavigationStack {
            List {
                Section {
                    if lines.isEmpty {
                        SchoolNotice(text: store.itemsLoadedOnce ? "У завантажених даних немає нового, що вимагає уваги." : "Дані ще не завантажено.", systemImage: "list.bullet.clipboard")
                    } else {
                        ForEach(lines, id: \.self) { Text($0).font(.subheadline) }
                    }
                } header: { SchoolSectionHeader(title: "Коротко") } footer: { Text("Складено з завантажених даних без AI.") }
                Section {
                    ForEach([SchoolEvidence.sourceRecord, .interpretation, .needsVerification], id: \.self) { evidence in
                        Label { Text(evidence.title).font(.subheadline) } icon: { SchoolTrustGlyph(evidence: evidence) }
                    }
                } header: { SchoolSectionHeader(title: "Рівні довіри") } footer: { Text("Позначки показують, чи дані взято з джерела, чи це інтерпретація Orbit, чи їх треба перевірити за оригіналом.") }
                Section {
                    NavigationLink { SchoolBrainView() } label: { Label("Запитати про школу", systemImage: "sparkles") }.frame(minHeight: OrbitSpacing.minTarget)
                }
            }
            .listSectionSpacing(.compact)
            .navigationTitle("Коротко")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar { ToolbarItem(placement: .confirmationAction) { Button("Готово") { dismiss() } } }
        }
        .presentationDetents([.medium, .large])
    }
}

// MARK: - Hub

private struct LegacySchoolHubView: View {
    @State private var store = SchoolHubStore()
    @State private var section: SchoolHubSection = .overview
    @State private var search = ""
    @State private var searching = false
    @State private var showDigest = false
    @FocusState private var searchFocused: Bool
    @EnvironmentObject private var authentication: OrbitAuthentication

    private var scopeKey: String {
        SchoolHubLoadGate.scopeKey(personId: authentication.personId, impersonating: authentication.impersonating)
    }

    var body: some View {
        Group {
            if store.scopeKey == scopeKey {
                hub
            } else {
                ProgressView("Завантаження школи…").frame(maxWidth: .infinity, maxHeight: .infinity).background(OrbitColors.canvas)
            }
        }
        .task(id: scopeKey) {
            if store.scopeKey != scopeKey {
                section = .overview
                search = ""
                searching = false
                showDigest = false
                store.reset(to: scopeKey)
            }
            await store.load()
        }
    }

    private var hub: some View {
        NavigationStack {
            VStack(spacing: 0) {
                breadcrumb
                schoolNav
                header
                if searching { searchField }
                content
            }
            .background(NovaTodayTokens.canvas)
            .toolbar(.hidden, for: .navigationBar)
            .sheet(isPresented: $showDigest) { SchoolDigestSheet(store: store) }
        }
    }

    private var breadcrumb: some View {
        HStack(spacing: 7) {
            ZStack {
                Circle().stroke(Color.accentColor, lineWidth: 1.5)
                Text("·").font(.caption.weight(.bold)).foregroundStyle(Color.accentColor)
            }
            .frame(width: 15, height: 15)
            Text("ШКОЛА · ЛИШЕ ЧИТАННЯ").fontWeight(.bold).tracking(1.1).foregroundStyle(NovaTodayTokens.teal)
            Spacer()
        }
        .font(.caption2)
        .frame(height: 28)
        .padding(.horizontal, OrbitSpacing.large)
        .accessibilityElement(children: .combine)
        .accessibilityLabel("Orbit, Школа")
    }

    private var header: some View {
        HStack(spacing: 10) {
            VStack(alignment: .leading, spacing: 3) {
                Routes05HeadingText("Шкільний простір", weight: .bold, tracking: 0)
                Text("Джерела, дати й справи без запису в Schulmanager").font(.caption).foregroundStyle(.secondary)
            }
            Spacer()
            Button {
                withAnimation(.easeOut(duration: 0.15)) {
                    searching.toggle()
                    if searching { searchFocused = true } else { search = ""; searchFocused = false }
                }
            } label: { Image(systemName: searching ? "xmark" : "magnifyingglass").frame(width: OrbitSpacing.minTarget, height: OrbitSpacing.minTarget) }
                .accessibilityLabel(searching ? "Закрити пошук" : "Пошук")
            Button { showDigest = true } label: { Image(systemName: "text.alignleft").frame(width: OrbitSpacing.minTarget, height: OrbitSpacing.minTarget) }
                .accessibilityLabel("Коротко і рівні довіри")
        }
        .padding(.horizontal, OrbitSpacing.large)
        .padding(.bottom, 8)
    }

    private var searchField: some View {
        HStack(spacing: 8) {
            Image(systemName: "magnifyingglass").foregroundStyle(.secondary)
            TextField("Шукати в завантаженому", text: $search)
                .focused($searchFocused)
                .submitLabel(.search)
                .autocorrectionDisabled()
            if !search.isEmpty {
                Button { search = "" } label: { Image(systemName: "xmark.circle.fill").foregroundStyle(.secondary) }.accessibilityLabel("Очистити")
            }
        }
        .padding(.horizontal, 12).frame(minHeight: 40)
        .background(OrbitColors.card, in: RoundedRectangle(cornerRadius: 12))
        .padding(.horizontal, OrbitSpacing.large).padding(.bottom, 5)
    }

    private var schoolNav: some View {
        let unread = store.letters.filter(\.unread).count
        let today = SchoolHubLogic.dayKey(of: Date())
        let groups = SchoolHubLogic.groupTasks(store.hubTasks, today: today, sourceDates: store.sourceDates, now: Date())
        let open = groups.overdue.count + groups.dated.count + groups.undated.count + groups.undatedOlder.count
        return HStack(spacing: 2) {
            ForEach(SchoolHubSection.allCases) { item in
                let badge = item == .letters ? unread : (item == .tasks ? open : 0)
                let selected = item == section
                Button {
                    withAnimation(.easeOut(duration: 0.15)) { section = item }
                } label: {
                    HStack(spacing: 4) {
                        Image(systemName: item.systemImage).font(.footnote)
                        Text(item.title).font(.footnote.weight(.semibold)).lineLimit(1).minimumScaleFactor(0.8)
                        if badge > 0 {
                            Text("\(badge)").font(.caption2.weight(.bold)).padding(.horizontal, 5).padding(.vertical, 1)
                                .background(selected ? Color.accentColor : Color.secondary.opacity(0.25), in: Capsule())
                                .foregroundStyle(selected ? Color.white : Color.primary)
                        }
                    }
                    .frame(maxWidth: .infinity, minHeight: 36)
                    .foregroundStyle(selected ? Color.accentColor : Color.secondary)
                    .background(selected ? OrbitColors.card : .clear, in: RoundedRectangle(cornerRadius: 9))
                }
                .buttonStyle(.plain)
                .accessibilityLabel(badge > 0 ? "\(item.title), \(badge)" : item.title)
                .accessibilityAddTraits(selected ? .isSelected : [])
            }
        }
        .padding(2)
        .background(NovaTodayTokens.surface, in: RoundedRectangle(cornerRadius: 14, style: .continuous))
        .overlay { RoundedRectangle(cornerRadius: 14, style: .continuous).stroke(NovaTodayTokens.teal.opacity(0.18), lineWidth: 1) }
        .padding(.horizontal, OrbitSpacing.large).padding(.bottom, 6)
        .sensoryFeedback(.selection, trigger: section)
    }

    @ViewBuilder private var content: some View {
        if !search.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
            SchoolSearchResultsView(store: store, query: search)
        } else {
            switch section {
            case .overview: SchoolOverviewView(store: store) { section = $0 }
            case .letters: SchoolInboxView(embeddedInNavigation: true, hubMode: true)
            case .calendar: SchoolWeekCalendarView(store: store)
            case .tasks: SchoolTaskListView(store: store)
            }
        }
    }
}

// MARK: - School Hub 3

/// Parent-focused School command center. It owns only presentation and routes;
/// all school records continue to come from the existing authorized API client.
@MainActor @Observable
final class SchoolHubV2Store {
    enum Phase: Equatable { case idle, loading, ready, empty, notSynced, stale, unavailable, unauthorized, forbidden, failed }
    var phase: Phase = .idle
    var overview: OrbitSchoolHubV2Overview?
    var exams: [OrbitSchoolHubV2Exam] = []
    var timetable: [OrbitSchoolHubV2TimetableEntry] = []
    var freshness: OrbitSchoolHubV2Freshness?
    var coverageState: String = "NOT_SYNCED"
    var timetableCoverageState: String = "NOT_SYNCED"
    var weekStart: String = SchoolHubV2Store.currentWeekStart()
    var errorText: String?
    var examCoverageEnd: String?
    var weekEnd: String { SchoolHubLogic.addDays(7, to: weekStart) ?? weekStart }
    var outOfRangeTimetableCount: Int {
        let days = Set((0..<5).compactMap { SchoolHubLogic.addDays($0, to: weekStart) })
        return timetable.filter { !days.contains($0.localDate) }.count
    }
    var visibleTimetable: [OrbitSchoolHubV2TimetableEntry] {
        SchoolHubLogic.timetableEntries(timetable, weekStart: weekStart, localDate: { $0.localDate })
    }
    var examWeeks: [ExamWeek] {
        Dictionary(grouping: exams.filter { SchoolHubLogic.date(fromDayKey: $0.dayKey) != nil }, by: { SchoolHubLogic.isoWeek(of: $0.dayKey) })
            .sorted { $0.key < $1.key }
            .map { week, values in
                ExamWeek(week: week, days: Dictionary(grouping: values, by: \.dayKey).sorted { SchoolHubLogic.schoolDayPrecedes($0.key, $1.key) }.map { ExamDay(date: $0.key, exams: $0.value.sorted { $0.id < $1.id }) })
            }
    }

    struct ExamWeek: Identifiable { let week: String; let days: [ExamDay]; var id: String { week } }
    struct ExamDay: Identifiable { let date: String; let exams: [OrbitSchoolHubV2Exam]; var id: String { date } }

    init() {}

#if DEBUG
    init(fixture: Routes05SchoolFixture) {
        let observed = Date()
        let freshness = OrbitSchoolHubV2Freshness(state: "READY_WITH_DATA", sourceStates: ["schulmanager": "READY"], observedAt: observed, source: "schulmanager", fingerprint: "routes05")
        let fixtureWeekStart = SchoolHubV2Store.currentWeekStart()
        let fixtureWeekEnd = SchoolHubLogic.addDays(7, to: fixtureWeekStart) ?? fixtureWeekStart
        let coverage = OrbitSchoolHubV2Coverage(state: "READY_WITH_DATA", rowCount: 6, sourceStatus: "READY", sourceFingerprint: "routes05", successfulSyncAt: observed, observedAt: observed, errorCode: nil, startDayKey: fixtureWeekStart, endDayKey: fixtureWeekEnd)
        let exam = OrbitSchoolHubV2Exam(id: "routes05-exam", subject: "Deutsch", dayKey: "2026-10-24", lessonStart: 3, lessonEnd: 4, startsAt: "2026-10-24T10:00:00+02:00", room: "5F", teacher: "M. Bauer", group: nil, groupName: nil, startClassHourNumber: 3, typeName: "Klassenarbeit", typeColor: "#C9B8FF", typeVisibleForStudents: true, comment: "Projektwoche", status: "upcoming", source: "schulmanager", sourceFingerprint: "routes05", observedAt: observed)
        let examNextWeek = OrbitSchoolHubV2Exam(id: "routes05-exam-next", subject: "Mathematik", dayKey: "2026-10-30", lessonStart: nil, lessonEnd: nil, startsAt: nil, room: nil, teacher: "M. Bauer", group: nil, groupName: nil, startClassHourNumber: nil, typeName: "Test", typeColor: "#C9B8FF", typeVisibleForStudents: true, comment: nil, status: "upcoming", source: "schulmanager", sourceFingerprint: "routes05", observedAt: observed)
        let examFollowingWeek = OrbitSchoolHubV2Exam(id: "routes05-exam-following", subject: "Englisch", dayKey: "2026-11-05", lessonStart: nil, lessonEnd: nil, startsAt: nil, room: "B12", teacher: nil, group: nil, groupName: nil, startClassHourNumber: nil, typeName: nil, typeColor: nil, typeVisibleForStudents: true, comment: nil, status: "upcoming", source: "schulmanager", sourceFingerprint: "routes05", observedAt: observed)
        let fixtureExams = [exam, examNextWeek, examFollowingWeek]
        let lessonDays = (0..<5).compactMap { SchoolHubLogic.addDays($0, to: fixtureWeekStart) }
        let subjects = ["Deutsch", "Mathematik", "Sport", "Englisch", "Biologie"]
        let lessons = lessonDays.enumerated().map { index, day in
            OrbitSchoolHubV2TimetableEntry(id: "routes05-lesson-\(index)", dayKey: day, localDate: day, lessonIndex: index + 1, subject: subjects[index], teacher: "M. Bauer", room: "5F", group: nil, groupName: nil, startsAt: "\(day)T08:00:00+02:00", endsAt: "\(day)T08:45:00+02:00", startsAtLocal: String(format: "%02d:00", 8 + index), endsAtLocal: String(format: "%02d:45", 8 + index), classHourNumber: index + 1, isCancelled: false, originalLessonCount: 1, teachers: [OrbitSchoolHubV2Teacher(abbreviation: "MB")], groups: [OrbitSchoolHubV2Group(name: "5F")], status: "scheduled", kind: "lesson", source: "schulmanager", sourceFingerprint: "routes05", observedAt: observed)
        }
        let extraMondayLesson = OrbitSchoolHubV2TimetableEntry(id: "routes05-lesson-monday-extra", dayKey: fixtureWeekStart, localDate: fixtureWeekStart, lessonIndex: 6, subject: "Französisch", teacher: "M. Bauer", room: "5F", group: nil, groupName: nil, startsAt: "\(fixtureWeekStart)T13:00:00+02:00", endsAt: "\(fixtureWeekStart)T13:45:00+02:00", startsAtLocal: "13:00", endsAtLocal: "13:45", classHourNumber: 6, isCancelled: false, originalLessonCount: 1, teachers: [OrbitSchoolHubV2Teacher(abbreviation: "MB")], groups: [OrbitSchoolHubV2Group(name: "5F")], status: "scheduled", kind: "lesson", source: "schulmanager", sourceFingerprint: "routes05", observedAt: observed)
        overview = OrbitSchoolHubV2Overview(state: "READY", freshness: freshness, sourceStates: ["schulmanager": "READY"], profileTitle: fixture.studentNames.first, todayDayKey: "2026-10-24", upcomingExams: fixtureExams, projects: [], coverage: ["timetable": coverage, "exams": coverage])
        exams = fixtureExams
        timetable = lessons + [extraMondayLesson]
        self.freshness = freshness
        coverageState = "READY_WITH_DATA"
        timetableCoverageState = "READY_WITH_DATA"
        phase = .ready
    }
#endif

    var timetableFailure: Phase?
    var examsFailure: Phase?
    var overviewFailure: Phase?

    private static func status(of error: Error?) -> Int? {
        guard let error else { return nil }
        return (error as? OrbitHTTPResponseFailure)?.status ?? 0
    }

    static func failurePhase(for error: Error) -> Phase {
        guard let failure = error as? OrbitHTTPResponseFailure else { return .failed }
        switch failure.status { case 401: return .unauthorized; case 403: return .forbidden; case 503: return .unavailable; default: return .failed }
    }

    /// Saves (or clears with nil) the grade of an exam and applies the server's answer to the list in place.
    func setExamGrade(_ exam: OrbitSchoolHubV2Exam, grade: String?) async throws {
        let result = try await MainProductAPI.shared.setSchoolExamGrade(examId: exam.id, grade: grade)
        guard let index = exams.firstIndex(where: { $0.id == exam.id }) else { return }
        exams[index] = exams[index].withGrade(result.grade, value: result.gradeValue, at: result.gradedAt)
    }

    private func fetchExams() async throws -> (exams: [OrbitSchoolHubV2Exam], to: String, states: [String]) {
        // Whole school year in one request (issue #375). An older server rejects windows over 31 days with HTTP 400: fall back to the chunked horizon.
        if let year = SchoolHubLogic.schoolYearWindow(containing: weekStart) {
            do {
                let response = try await MainProductAPI.shared.schoolExams(from: year.from, to: year.to)
                return (response.exams, response.to, response.coverage.map { [$0.state] } ?? [])
            } catch let failure as OrbitHTTPResponseFailure where failure.status == 400 {
                // fall through to the chunked request below
            }
        }
        var exams: [OrbitSchoolHubV2Exam] = []; var to = weekEnd; var states: [String] = []
        for window in SchoolHubLogic.windows(from: weekStart, days: 56) {
            let response = try await MainProductAPI.shared.schoolExams(from: window.from, to: window.to)
            exams += response.exams; to = response.to
            if let state = response.coverage?.state { states.append(state) }
        }
        return (exams, to, states)
    }

    /// Pull-to-refresh: a server-side sync first (throttled; a failure or 409 just means the stored data is shown).
    /// Shown under the freshness line so a pull-to-refresh can be diagnosed without device logs.
    var refreshStatus: String?
    func refreshFromProvider() async {
        refreshStatus = "Оновлення: надсилаю запит…"
        do {
            let response = try await withSchoolRefreshTimeout { try await MainProductAPI.shared.refreshSchoolHub() }
            refreshStatus = "Оновлення: відповідь сервера OK (синхронізовано \(response.synced ?? 0), пропущено \(response.skipped ?? 0), помилок \(response.failed ?? 0))"
        } catch let error as OrbitHTTPResponseFailure {
            refreshStatus = "Оновлення: помилка HTTP \(error.status) \(error.code ?? "")"
        } catch {
            refreshStatus = "Оновлення: помилка \(String(describing: error).prefix(160))"
        }
    }

    func load() async {
        phase = .loading; errorText = nil; timetableFailure = nil; examsFailure = nil; overviewFailure = nil
        let start = weekStart, end = weekEnd
        async let overviewResult = MainProductAPI.shared.schoolOverview(start: start, end: end)
        async let examsResult = fetchExams()
        async let timetableResult = MainProductAPI.shared.schoolTimetable(from: start, to: end)
        var firstError: Error?
        var overviewError: Error?, examsError: Error?, timetableError: Error?
        var states: [String] = []
        do {
            let response = try await overviewResult
            overview = response.overview; freshness = response.overview.freshness
        } catch where SchoolHubErrors.isCancellation(error) { markCancelled(); return }
        catch { overviewFailure = Self.failurePhase(for: error); overviewError = error; firstError = error }
        do {
            let response = try await examsResult
            exams = SchoolHubLogic.chronologicalExams(Dictionary(grouping: response.exams, by: \.id).compactMap { $0.value.first }, dayKey: { $0.dayKey }, id: { $0.id })
            examCoverageEnd = response.to; states += response.states
        } catch where SchoolHubErrors.isCancellation(error) { markCancelled(); return }
        catch { examsFailure = Self.failurePhase(for: error); examsError = error; firstError = firstError ?? error }
        do {
            let response = try await timetableResult
            timetable = response.timetable.entries.sorted { lhs, rhs in
                if lhs.localDate != rhs.localDate { return SchoolHubLogic.schoolDayPrecedes(lhs.localDate, rhs.localDate) }
                if lhs.lessonIndex != rhs.lessonIndex { return lhs.lessonIndex < rhs.lessonIndex }
                return lhs.id < rhs.id
            }
            timetableCoverageState = SchoolHubLogic.timetableCoverageState(response.timetable.coverage?.state, responseState: response.timetable.state, entryCount: timetable.count)
            if let state = response.timetable.coverage?.state { states.append(state) }
        } catch where SchoolHubErrors.isCancellation(error) { markCancelled(); return }
        catch {
            timetableFailure = Self.failurePhase(for: error); timetableError = error; firstError = firstError ?? error
            timetableCoverageState = "UNAVAILABLE"
            timetable = timetable.filter { $0.localDate >= start && $0.localDate < end }
        }
        if !states.isEmpty || firstError == nil {
            coverageState = states.first(where: { ["PARTIAL", "UNAVAILABLE", "ERROR"].contains($0) }) ?? (states.contains("STALE") ? "STALE" : states.contains("READY_WITH_DATA") ? "READY_WITH_DATA" : states.contains("READY_EMPTY") ? "READY_EMPTY" : "NOT_SYNCED")
        }
        if let firstError {
            errorText = (firstError as? OrbitHTTPResponseFailure)?.code ?? firstError.localizedDescription
            if SchoolHubLogic.isHubWideFailure(overview: Self.status(of: overviewError), exams: Self.status(of: examsError), timetable: Self.status(of: timetableError)) {
                let blocking = [overviewError, examsError, timetableError].compactMap { $0 }.first { [401, 403].contains(Self.status(of: $0)) } ?? firstError
                phase = Self.failurePhase(for: blocking)
                return
            }
            if states.isEmpty { coverageState = "UNAVAILABLE" }
        }
        switch coverageState {
        case "NOT_SYNCED": phase = .notSynced
        case "STALE": phase = .stale
        case "READY_EMPTY": phase = .empty
        default: phase = .ready
        }
    }

    /// Loads run in a task the store owns, so a SwiftUI redraw (which cancels a view's .task) no longer cancels them.
    /// A load that is still cancelled keeps data it already has; otherwise it shows the failed state with Retry.
    private var loadTask: Task<Void, Never>?
    /// Diagnostic: how many times a load was requested through startLoad (shown on the task list).
    var startCount = 0
    func startLoad() {
        startCount += 1
        if phase == .loading, loadTask?.isCancelled == false { return }
        loadTask = Task { await load() }
    }

    func markCancelled() {
        guard phase == .loading || phase == .idle else { return }
        if overview != nil { phase = .ready; return }
        errorText = "Завантаження перервано. Повторіть."
        phase = .failed
    }

    func shiftWeek(_ days: Int) { weekStart = SchoolHubLogic.addDays(days, to: weekStart) ?? weekStart }

    static func currentWeekStart() -> String {
        let calendar = Calendar(identifier: .iso8601)
        let today = SchoolHubLogic.dayKey(of: Date())
        guard let date = SchoolHubLogic.date(fromDayKey: today), let monday = calendar.dateInterval(of: .weekOfYear, for: date)?.start else { return today }
        return SchoolHubLogic.dayKey(of: monday)
    }
}

struct SchoolHubView: View {
    fileprivate enum Route: Hashable { case inbox, tasks, homework, calendar, timeline, search, briefing, brain, teams, history, email, notes(String, String), v2(SchoolV2Section), letter(String), task(String), event(String) }

    @Binding private var widgetDeepLink: SchoolTasksWidgetDeepLink?
    @State private var store = SchoolHubStore()
    @State private var path: [Route] = []
    @Environment(\.scenePhase) private var scenePhase
    @EnvironmentObject private var authentication: OrbitAuthentication

    #if DEBUG
    private let fixture: Routes05SchoolFixture?
    private let initialDebugRoute: String?
    init(fixture: Routes05SchoolFixture? = nil, initialDebugRoute: String? = nil, widgetDeepLink: Binding<SchoolTasksWidgetDeepLink?> = .constant(nil)) {
        _widgetDeepLink = widgetDeepLink
        self.fixture = fixture
        self.initialDebugRoute = initialDebugRoute
        _store = State(initialValue: SchoolHubStore(fixture: fixture))
        _path = State(initialValue: Self.debugPath(initialDebugRoute))
    }

    private static func debugPath(_ value: String?) -> [Route] {
        switch value {
        case "inbox": return [.inbox]
        case "letter": return [.letter("routes05-letter")]
        case "message-detail": return [.letter("routes05-message-swim")]
        case "source-task-detail": return [.task("prepare")]
        case "family-task-detail": return [.task("routes05-family-task")]
        case "tasks": return [.tasks]
        case "timetable": return [.v2(.timetable)]
        case "exams": return [.v2(.exams)]
        case "brain": return [.brain]
        case "calendar": return [.calendar]
        case "search": return [.search]
        case "timeline": return [.timeline]
        case "briefing": return [.briefing]
        case "notes": return [.notes("task", "routes05-task")]
        case "history": return [.history]
        default: return []
        }
    }
    #else
    init(widgetDeepLink: Binding<SchoolTasksWidgetDeepLink?> = .constant(nil)) {
        _widgetDeepLink = widgetDeepLink
    }
    #endif

    private var scopeKey: String {
        SchoolHubLoadGate.scopeKey(personId: authentication.personId, impersonating: authentication.impersonating)
    }

    var body: some View {
        NavigationStack(path: $path) {
            Group {
                #if DEBUG
                if fixture != nil || store.scopeKey == scopeKey {
                    SchoolCommandCenter(store: store, open: { path.append($0) })
                } else {
                    ProgressView("Завантаження школи…")
                        .frame(maxWidth: .infinity, maxHeight: .infinity)
                        .background(NovaTodayTokens.canvas)
                }
                #else
                if store.scopeKey == scopeKey {
                    SchoolCommandCenter(store: store, open: { path.append($0) })
                } else {
                    ProgressView("Завантаження школи…")
                        .frame(maxWidth: .infinity, maxHeight: .infinity)
                        .background(NovaTodayTokens.canvas)
                }
                #endif
            }
            .routes05NativeSwipeBack()
            .navigationDestination(for: Route.self) { route in
                switch route {
                // SchoolHubView owns the navigation stack for this route. The inbox
                // must render its list directly so its letter links stay in the same
                // Route path and SwiftUI never compares nested path element types.
                case .inbox:
                    #if DEBUG
                    SchoolInboxView(embeddedInNavigation: true, hubMode: true, fixture: fixture).routes05ContextSurface()
                    #else
                    SchoolInboxView(embeddedInNavigation: true, hubMode: true).routes05ContextSurface()
                    #endif
                case .tasks: Routes05SchoolTasksProductionView(store: store).routes05ContextSurface()
                case .homework: SchoolHomeworkView(profilePersonId: authentication.personId, openBrain: { path.append(.brain) }).routes05ContextSurface()
                case .calendar: SchoolWeekCalendarView(store: store).routes05ContextSurface()
                case .timeline: SchoolTimelineView(store: store).routes05ContextSurface()
                case .search: SchoolUnifiedSearchView(store: store).routes05ContextSurface()
#if DEBUG
                case .briefing: SchoolTasksView(fixture: fixture ?? Routes05DebugFixtures.school).routes05ContextSurface()
                case .brain: SchoolBrainView(fixture: fixture ?? Routes05DebugFixtures.school).routes05ContextSurface()
#else
                case .briefing: SchoolTasksView().routes05ContextSurface()
                case .brain: SchoolBrainView().routes05ContextSurface()
#endif
                case .teams: SchoolTeamsFutureView()
                case .history: SchoolActionHistoryView(store: store).routes05ContextSurface()
                case .email: SchoolEmailView().routes05ContextSurface()
                case let .notes(entityType, entityId): SchoolNotesView(store: store, entityType: entityType, entityId: entityId).routes05ContextSurface()
                case let .v2(section):
                    if section == .timetable {
#if DEBUG
                        if let fixture { Routes05SchoolTimetableProductionView(studentLabel: store.studentNames.first, fixture: fixture, onOpenOverview: { path.append(.v2(.overview)) }, onOpenExams: { path.append(.v2(.exams)) }).routes05ContextSurface() }
                        else { Routes05SchoolTimetableProductionView(studentLabel: store.studentNames.first, onOpenOverview: { path.append(.v2(.overview)) }, onOpenExams: { path.append(.v2(.exams)) }).routes05ContextSurface() }
#else
                        Routes05SchoolTimetableProductionView(studentLabel: store.studentNames.first, onOpenOverview: { path.append(.v2(.overview)) }, onOpenExams: { path.append(.v2(.exams)) }).routes05ContextSurface()
#endif
                    } else {
#if DEBUG
                        if let fixture { SchoolHubV2View(studentLabel: store.studentNames.first, initialSection: section, fixture: fixture).routes05ContextSurface() }
                        else { SchoolHubV2View(studentLabel: store.studentNames.first, initialSection: section).routes05ContextSurface() }
#else
                        SchoolHubV2View(studentLabel: store.studentNames.first, initialSection: section).routes05ContextSurface()
#endif
                    }
                case let .letter(id):
                    #if DEBUG
                    if let item = fixture?.items.first(where: { $0.id == id }) { SchoolDetailView(item: item) }
                    else { SchoolDetailLoaderView(itemID: id) }
                    #else
                    SchoolDetailLoaderView(itemID: id)
                    #endif
                case let .task(id):
                    #if DEBUG
                    if let task = store.hubTasks.first(where: { $0.id == id || $0.sourceTaskKey == id || $0.actionID == id }) {
                        SchoolTaskDetailView(store: store, task: task)
                    } else if id == "routes05-family-task" {
                        SchoolTaskDetailView(store: store, task: SchoolHubTask(id: "family:routes05-family-task", title: "Підготувати спортивну сумку", action: "Перевірити речі до заняття", dueAt: nil, allDay: true, importance: "normal", target: "Учнівський профіль", confidence: 1, reason: "Сімейне планування Orbit", sourceItemId: "", kind: "family", actionID: "routes05-family-task"))
                    } else { ContentUnavailableView("Справу недоступно", systemImage: "exclamationmark.triangle") }
                    #else
                    if store.scopeKey == scopeKey,
                       store.tasksPhase == .loaded,
                       store.actionTasksPhase == .loaded,
                       let task = store.hubTasks.first(where: { $0.id == id || $0.sourceTaskKey == id || $0.actionID == id }) {
                        SchoolTaskDetailView(store: store, task: task)
                    } else {
                        ContentUnavailableView("Справу недоступно", systemImage: "exclamationmark.triangle")
                    }
                    #endif
                case let .event(id):
                    if let event = store.calendarEvent(uid: id) { SchoolEventDetailView(event: event) }
                    else { ContentUnavailableView("Подія недоступна", systemImage: "calendar.badge.exclamationmark") }
                }
            }
        }
        .task(id: scopeKey) {
            #if DEBUG
            if fixture != nil { return }
            #endif
            if store.scopeKey != scopeKey { store.reset(to: scopeKey) }
            await store.load()
            openWidgetDestinationIfRequested()
        }
        .onChange(of: widgetDeepLink?.requestID) { _, _ in
            guard store.tasksLoadedOnce else { return }
            openWidgetDestinationIfRequested()
        }
        // The tab stays alive in the background: reload when the app returns (a Shortcut or the Reminders mirror may have changed tasks)
        // and right after a mirror run that changed tasks in Orbit.
        .onChange(of: scenePhase) { _, phase in
            guard phase == .active, store.scopeKey == scopeKey, store.tasksLoadedOnce else { return }
            Task { await store.load() }
        }
        .onReceive(NotificationCenter.default.publisher(for: .orbitSchoolMirrorApplied)) { _ in
            guard store.scopeKey == scopeKey else { return }
            Task { await store.load() }
        }
    }

    private func openWidgetDestinationIfRequested() {
        guard let request = widgetDeepLink else { return }
        path = [.tasks]
        if store.scopeKey == scopeKey,
           store.tasksPhase == .loaded,
           store.actionTasksPhase == .loaded,
           let taskID = request.taskID,
           let task = store.hubTasks.first(where: { $0.id == taskID || $0.sourceTaskKey == taskID || $0.actionID == taskID }) {
            // The detail view reuses the existing confirmation and permission gates.
            path.append(.task(task.id))
        }
        // Missing, revoked, or stale task IDs safely remain on the authorized list.
        widgetDeepLink = nil
    }
}

private struct SchoolCommandCenter: View {
    let store: SchoolHubStore
    let open: (SchoolHubView.Route) -> Void

    private var now: Date { .now }
    private var today: String { SchoolHubLogic.dayKey(of: now) }
    private var unread: Int { store.letters.filter(\.unread).count }
    private var priorities: [SchoolHomePriority] {
        SchoolHubLogic.homePriorities(
            tasks: store.openHubTasks,
            letters: store.letters,
            events: store.hubEvents,
            today: today,
            sourceDates: store.sourceDates,
            now: now,
            actionsAvailable: store.actionCapability.canMutate
        )
    }
    private var recentMessages: [SchoolHubLetter] { SchoolHubLogic.recentUnreadLetters(store.letters) }
    private var upcomingEvents: [SchoolHubEvent] { SchoolHubLogic.homeUpcomingEvents(store.hubEvents, today: today) }
    private var hasOverduePriority: Bool { priorities.contains { $0.detail.hasPrefix("Прострочено") } }

    var body: some View {
            ScrollViewReader { proxy in
                ScrollView {
                    LazyVStack(alignment: .leading, spacing: 16) {
                Routes05Mast(section: "school") { open(.search) }
                routesHeader
                if let refreshStatus = store.refreshStatus {
                    Text(refreshStatus).font(.caption2.monospaced()).foregroundStyle(.secondary).padding(.horizontal, 16)
                }
                if store.itemsPhase == .failed || store.calendarPhase == .failed || store.tasksPhase == .failed { availabilityNotice }
                routesGrid
                routesAttention
                routesUpcoming
                        routesAsk
                routesEmailSource
                    }
                    .padding(.top, 8)
                    .padding(.bottom, 120)
                }
                .safeAreaPadding(.bottom, 96)
                .onAppear {
                    guard Routes05DebugCapture.scrollToBottom else { return }
                    DispatchQueue.main.async {
                        proxy.scrollTo("routes05-school-brain", anchor: .center)
                    }
                }
        }
        .background(Routes05Tokens.canvas.ignoresSafeArea())
        .toolbar(.hidden, for: .navigationBar)
        .refreshable { await store.refreshFromProvider(); await store.load() }
    }

    private var routesHeader: some View {
        Routes05RootHeader(
            "SOURCE / SCHULMANAGER · READ ONLY",
            title: "Школа.\nНа зв’язку.",
            detail: store.studentNames.isEmpty ? "Профіль учня · події, листи й підготовка." : "\(store.studentNames.joined(separator: " · ")) · події, листи й підготовка."
        ) {
            Routes05SchoolBadge(classLabel: store.studentClass)
        }
    }

    private var routesGrid: some View {
        return LazyVGrid(columns: [GridItem(.flexible(), spacing: 9), GridItem(.flexible(), spacing: 9)], spacing: 9) {
            Routes05FilledTile(title: "Вхідні", detail: unread == 0 ? "Усе прочитано" : "\(unread) нові", icon: "arrow.down.left", tint: Routes05Tokens.blue) { open(.inbox) }
            Routes05FilledTile(title: "Справи", detail: tasksQuickDetail, icon: "square", tint: Routes05Tokens.orange) { open(.tasks) }
            Routes05FilledTile(title: "Домашні завдання", detail: "Щоденник і поступ учня", icon: "books.vertical", tint: Routes05Tokens.mint) { open(.homework) }
            Routes05FilledTile(title: "Розклад", detail: "Відкрити огляд", icon: "list.bullet.rectangle", tint: Routes05Tokens.mint) { open(.v2(.timetable)) }
            Routes05FilledTile(title: "Іспити", detail: "Відкрити огляд", icon: "circle", tint: Routes05Tokens.lilac) { open(.v2(.exams)) }
        }
        .padding(.horizontal, 16)
    }

    private var routesAttention: some View {
        VStack(alignment: .leading, spacing: 8) {
            Routes05SectionHeader("Потребує уваги", action: "Усі справи") { open(.tasks) }
            if let item = priorities.first {
                Button { open(priority: item) } label: {
                    HStack(spacing: 0) {
                        Text("!").font(.system(size: 38, weight: .black)).foregroundStyle(Routes05Tokens.accentInk).frame(width: 88).frame(minHeight: 86).background(Routes05Tokens.yellow)
                        VStack(alignment: .leading, spacing: 4) {
                            Text(item.title).font(.headline.weight(.black)).lineLimit(2)
                            Text(priorityDetail(item)).font(.caption).foregroundStyle(Routes05Tokens.secondary).lineLimit(2)
                            Text(item.detail.hasPrefix("Прострочено") ? "ДЛЯ РОДИНИ" : "УВАГА")
                                .font(.caption2.weight(.black)).padding(.horizontal, 8).padding(.vertical, 4).background(Routes05Tokens.orange)
                        }.padding(10)
                        Spacer(minLength: 0)
                    }
                    .background(Routes05Tokens.surface).overlay(RoundedRectangle(cornerRadius: 3).stroke(Routes05Tokens.ink, lineWidth: 1))
                }.buttonStyle(.plain)
            } else { Routes05StateRow(text: "Немає термінових справ або нових важливих повідомлень.", tint: Routes05Tokens.yellow) }
        }.padding(.horizontal, 16)
    }

    private var routesUpcoming: some View {
        VStack(alignment: .leading, spacing: 8) {
            Routes05SectionHeader("Найближче", action: "Всі дати") { open(.calendar) }
            if upcomingEvents.isEmpty { Routes05StateRow(text: "Найближчих шкільних подій немає.", tint: Routes05Tokens.mint) }
            else {
                ForEach(Array(upcomingEvents.prefix(3).enumerated()), id: \.element.uid) { index, event in
                    Routes05IndexedRow(index: eventDay(event), tint: index.isMultiple(of: 2) ? Routes05Tokens.orange : Routes05Tokens.mint) {
                        VStack(alignment: .leading, spacing: 3) {
                            Text(event.title).font(.subheadline.weight(.bold)).lineLimit(2)
                            Text(eventSummary(event)).font(.caption).foregroundStyle(Routes05Tokens.secondary)
                        }
                    }
                }
            }
        }.padding(.horizontal, 16)
    }

    /// Entry to the forwarded-email channel (adults only: the server refuses children and the row is hidden for read-only profiles).
    private var routesEmailSource: some View {
        Button { open(.email) } label: {
            HStack(spacing: 12) {
                Image(systemName: "envelope.badge").font(.title3.weight(.bold))
                VStack(alignment: .leading, spacing: 2) {
                    Text("Email від вчителів").font(.headline.weight(.black))
                    Text("Відправники, листи в очікуванні, дозволи").font(.caption).foregroundStyle(Routes05Tokens.secondary)
                }
                Spacer()
                Image(systemName: "chevron.right").font(.caption.weight(.bold))
            }
            .foregroundStyle(Routes05Tokens.ink).frame(minHeight: 52).padding(.horizontal, 16)
        }
        .buttonStyle(.plain)
        .accessibilityLabel("Email від вчителів: відправники й дозволи")
        .orbitRequires(.schoolWrite)
    }

    private var routesAsk: some View {
        Button { open(.brain) } label: {
            HStack { Text("Запитати про школу").font(.headline.weight(.black)); Spacer(); Text("Пошук і хронологія →").font(.caption.weight(.bold)).foregroundStyle(Routes05Tokens.blue) }
                .foregroundStyle(Routes05Tokens.ink).frame(minHeight: 52).padding(.horizontal, 16)
        }
        .buttonStyle(.plain)
        .id("routes05-school-brain")
        .accessibilityIdentifier("routes05-school-brain")
    }

    private var schoolHubV2Section: some View {
        Button { open(.v2(.overview)) } label: {
            HStack(spacing: 12) {
                Image(systemName: "graduationcap.fill").font(.title3).foregroundStyle(NovaTodayTokens.teal)
                VStack(alignment: .leading, spacing: 3) {
                    Text("Школа · огляд, іспити й розклад").font(.subheadline.weight(.semibold))
                    Text("Дані Schulmanager v2").font(.caption).foregroundStyle(.secondary)
                }
                Spacer(); Image(systemName: "chevron.right").font(.caption.weight(.bold)).foregroundStyle(.secondary)
            }
            .padding(14).background(NovaTodayTokens.surface, in: RoundedRectangle(cornerRadius: 16, style: .continuous))
        }
        .buttonStyle(.plain)
        .accessibilityHint("Відкрити огляд шкільних даних")
    }

    private var header: some View {
        VStack(alignment: .leading, spacing: 4) {
            Routes05Chapter("SCHOOL / SOURCE", title: "Школа.", detail: "Schulmanager · лише читання", accent: Routes05Tokens.mint)
            if !store.studentNames.isEmpty {
                Text(store.studentNames.count == 1 ? store.studentNames[0] : store.studentNames.joined(separator: " · "))
                    .font(.subheadline.weight(.medium)).foregroundStyle(.secondary)
            }
        }
        .accessibilityElement(children: .combine)
    }

    @ViewBuilder private var availabilityNotice: some View {
        HStack(alignment: .top, spacing: 8) {
            Image(systemName: "clock.badge.exclamationmark").foregroundStyle(.orange)
            Text("Частину шкільних даних не вдалося оновити. Показано те, що вже завантажено.")
                .font(.footnote).foregroundStyle(.secondary)
            Spacer(minLength: 4)
            Button("Повторити") { Task { await store.load() } }.font(.footnote.weight(.semibold))
        }
        .accessibilityElement(children: .combine)
    }

    private var prioritySection: some View {
        VStack(alignment: .leading, spacing: 10) {
            sectionHeader("Потребує уваги")
            if priorities.isEmpty && isInitiallyLoading {
                compactLoading("Завантажуємо важливі шкільні справи…")
            } else if priorities.isEmpty {
                Label("Немає термінових справ або нових важливих повідомлень.", systemImage: "checkmark.circle")
                    .font(.subheadline).foregroundStyle(.secondary)
                    .frame(minHeight: OrbitSpacing.minTarget, alignment: .leading)
            } else {
                NovaSurface(tint: hasOverduePriority ? NovaTodayTokens.coral : NovaTodayTokens.teal) {
                    VStack(alignment: .leading, spacing: 0) {
                        ForEach(Array(priorities.enumerated()), id: \.element.id) { index, item in
                            Button { open(priority: item) } label: { priorityRow(item) }
                                .buttonStyle(.plain)
                            if index < priorities.count - 1 { Divider().padding(.vertical, 8) }
                        }
                    }
                }
            }
        }
    }

    private var quickAccessSection: some View {
        VStack(alignment: .leading, spacing: 10) {
            sectionHeader("Швидкий доступ")
            HStack(spacing: 10) {
                quickAccess("Вхідні", detail: inboxQuickDetail, icon: "envelope", route: .inbox)
                quickAccess("Завдання", detail: tasksQuickDetail, icon: "checklist", route: .tasks)
                quickAccess("Календар", detail: calendarQuickDetail, icon: "calendar", route: .calendar)
            }
            if !store.actionCapability.canMutate, store.actionCapability != .unknown {
                Text(store.actionCapability.message)
                    .font(.caption).foregroundStyle(.secondary)
            }
        }
    }

    private var messagesSection: some View {
        VStack(alignment: .leading, spacing: 10) {
            sectionHeader("Нові повідомлення", actionTitle: "Усі повідомлення") { open(.inbox) }
            if recentMessages.isEmpty && store.itemsPhase == .loading && !store.itemsLoadedOnce {
                compactLoading("Завантажуємо повідомлення…")
            } else if recentMessages.isEmpty {
                compactEmpty("Нових повідомлень немає.", icon: "envelope.open")
            } else {
                VStack(spacing: 0) {
                    ForEach(Array(recentMessages.enumerated()), id: \.element.id) { index, message in
                        Button { open(.letter(message.id)) } label: { messageRow(message) }
                            .buttonStyle(.plain)
                        if index < recentMessages.count - 1 { Divider().padding(.leading, 34) }
                    }
                }
                .padding(.horizontal, 14)
                .background(NovaTodayTokens.surface, in: RoundedRectangle(cornerRadius: 16, style: .continuous))
            }
        }
    }

    private var eventsSection: some View {
        VStack(alignment: .leading, spacing: 10) {
            sectionHeader("Найближчі події", actionTitle: "Календар") { open(.calendar) }
            if upcomingEvents.isEmpty && store.calendarPhase == .loading && !store.calendarLoadedOnce {
                compactLoading("Завантажуємо події…")
            } else if upcomingEvents.isEmpty {
                compactEmpty("Найближчих шкільних подій немає.", icon: "calendar.badge.checkmark")
            } else {
                VStack(spacing: 0) {
                    ForEach(Array(upcomingEvents.enumerated()), id: \.element.uid) { index, event in
                        Button { open(.event(event.uid)) } label: { eventRow(event) }
                            .buttonStyle(.plain)
                        if index < upcomingEvents.count - 1 { Divider().padding(.leading, 42) }
                    }
                }
                .padding(.horizontal, 14)
                .background(NovaTodayTokens.surface, in: RoundedRectangle(cornerRadius: 16, style: .continuous))
            }
        }
    }

    private var assistantEntry: some View {
        Button { open(.brain) } label: {
            HStack(spacing: 10) {
                Image(systemName: "bubble.left.and.text.bubble.right").foregroundStyle(NovaTodayTokens.indigo)
                Text("Запитати Orbit про школу").font(.subheadline.weight(.semibold))
                Spacer()
                Image(systemName: "chevron.right").font(.caption.weight(.semibold)).foregroundStyle(.tertiary)
            }
            .frame(minHeight: OrbitSpacing.minTarget)
        }
        .buttonStyle(.plain)
        .accessibilityLabel("Запитати Orbit про школу")
    }

    private func quickAccess(_ title: String, detail: String, icon: String, route: SchoolHubView.Route) -> some View {
        Button { open(route) } label: {
            VStack(alignment: .leading, spacing: 6) {
                Image(systemName: icon).font(.subheadline.weight(.semibold)).foregroundStyle(NovaTodayTokens.teal)
                Text(title).font(.footnote.weight(.bold)).foregroundStyle(.primary)
                Text(detail).font(.caption2).foregroundStyle(.secondary).lineLimit(2)
            }
            .frame(maxWidth: .infinity, minHeight: 84, alignment: .leading).padding(10)
            .background(NovaTodayTokens.surface, in: RoundedRectangle(cornerRadius: 14, style: .continuous))
        }
        .buttonStyle(.plain)
    }

    private func priorityRow(_ item: SchoolHomePriority) -> some View {
        HStack(alignment: .top, spacing: 10) {
            Image(systemName: priorityIcon(item)).foregroundStyle(priorityTint(item)).frame(width: 22)
            VStack(alignment: .leading, spacing: 3) {
                Text(item.title).font(.subheadline.weight(.semibold)).lineLimit(2)
                Text(priorityDetail(item)).font(.caption).foregroundStyle(.secondary).lineLimit(2)
            }
            Spacer(minLength: 8)
            Image(systemName: "chevron.right").font(.caption.weight(.semibold)).foregroundStyle(.tertiary)
        }
        .frame(minHeight: OrbitSpacing.minTarget, alignment: .leading)
        .accessibilityElement(children: .combine)
    }

    private func messageRow(_ message: SchoolHubLetter) -> some View {
        HStack(alignment: .top, spacing: 10) {
            Image(systemName: message.type == "letter" ? "envelope.fill" : "bubble.left.fill")
                .foregroundStyle(NovaTodayTokens.teal).frame(width: 24)
            VStack(alignment: .leading, spacing: 3) {
                Text(message.title.isEmpty ? "Повідомлення зі школи" : message.title).font(.subheadline.weight(.semibold)).lineLimit(2)
                Text([message.sender, message.date.map { SchoolHubFormat.shortDay(SchoolHubLogic.dayKey(of: $0)) }].compactMap { $0 }.joined(separator: " · "))
                    .font(.caption).foregroundStyle(.secondary).lineLimit(1)
                if let preview = messagePreview(message), !preview.isEmpty {
                    Text(preview).font(.caption).foregroundStyle(.secondary).lineLimit(2)
                }
            }
            Spacer(minLength: 8)
            Image(systemName: "chevron.right").font(.caption.weight(.semibold)).foregroundStyle(.tertiary)
        }
        .padding(.vertical, 12)
        .frame(minHeight: OrbitSpacing.minTarget, alignment: .leading)
        .accessibilityElement(children: .combine)
        .accessibilityLabel("Нове повідомлення: \(message.title)")
    }

    private func eventRow(_ event: SchoolHubEvent) -> some View {
        HStack(alignment: .top, spacing: 10) {
            VStack(spacing: 2) {
                Text(eventDay(event)).font(.headline.weight(.bold))
                Text(eventMonth(event)).font(.caption2.weight(.bold)).foregroundStyle(NovaTodayTokens.indigo)
            }
            .frame(width: 30)
            VStack(alignment: .leading, spacing: 3) {
                Text(event.title).font(.subheadline.weight(.semibold)).lineLimit(2)
                Text(eventSummary(event)).font(.caption).foregroundStyle(.secondary).lineLimit(1)
            }
            Spacer(minLength: 8)
            Image(systemName: "chevron.right").font(.caption.weight(.semibold)).foregroundStyle(.tertiary)
        }
        .padding(.vertical, 12)
        .frame(minHeight: OrbitSpacing.minTarget, alignment: .leading)
        .accessibilityElement(children: .combine)
    }

    private var calendarQuickDetail: String {
        if store.calendarPhase == .loading && !store.calendarLoadedOnce { return "Завантаження…" }
        if store.calendarPhase == .failed && !store.calendarLoadedOnce { return "Дані недоступні" }
        guard let event = upcomingEvents.first, let key = eventKey(event) else { return "Немає подій" }
        return SchoolHubFormat.shortDay(key)
    }

    private var inboxQuickDetail: String {
        if store.itemsPhase == .loading && !store.itemsLoadedOnce { return "Завантаження…" }
        if store.itemsPhase == .failed && !store.itemsLoadedOnce { return "Дані недоступні" }
        return unread == 0 ? "Усе прочитано" : "\(unread) нових"
    }

    private var tasksQuickDetail: String {
        let openCount = SchoolHubLogic.taskCounts(store.hubTasks).open
        if openCount > 0 { return "\(openCount) відкритих" }
        if store.tasksPhase == .loading && !store.tasksLoadedOnce && store.itemsPhase == .loading && !store.itemsLoadedOnce { return "Завантаження…" }
        if store.tasksPhase == .failed && !store.itemsLoadedOnce { return "Дані недоступні" }
        return "Немає відкритих"
    }

    private var isInitiallyLoading: Bool {
        store.itemsPhase == .loading && !store.itemsLoadedOnce &&
        store.calendarPhase == .loading && !store.calendarLoadedOnce &&
        store.tasksPhase == .loading && !store.tasksLoadedOnce
    }

    private func sectionHeader(_ title: String, actionTitle: String? = nil, action: (() -> Void)? = nil) -> some View {
        HStack(alignment: .firstTextBaseline) {
            Text(title).font(.title3.weight(.bold)).accessibilityAddTraits(.isHeader)
            Spacer(minLength: 8)
            if let actionTitle, let action { Button(actionTitle, action: action).font(.footnote.weight(.semibold)) }
        }
    }

    private func compactEmpty(_ title: String, icon: String) -> some View {
        Label(title, systemImage: icon)
            .font(.subheadline).foregroundStyle(.secondary)
            .frame(maxWidth: .infinity, minHeight: OrbitSpacing.minTarget, alignment: .leading)
    }

    private func compactLoading(_ title: String) -> some View {
        HStack(spacing: 8) {
            ProgressView()
            Text(title)
        }
        .font(.subheadline)
        .foregroundStyle(.secondary)
        .frame(maxWidth: .infinity, minHeight: OrbitSpacing.minTarget, alignment: .leading)
    }

    private func open(priority: SchoolHomePriority) {
        switch priority.kind {
        case .task: open(.tasks)
        case .message: if let id = priority.messageID { open(.letter(id)) }
        case .event: if let id = priority.eventUID { open(.event(id)) }
        }
    }

    private func priorityIcon(_ item: SchoolHomePriority) -> String {
        switch item.kind {
        case .task: item.detail.hasPrefix("Прострочено") ? "exclamationmark.circle.fill" : "checklist"
        case .message: "envelope.badge"
        case .event: "calendar"
        }
    }

    private func priorityTint(_ item: SchoolHomePriority) -> Color {
        item.detail.hasPrefix("Прострочено") ? NovaTodayTokens.coral : NovaTodayTokens.teal
    }

    private func priorityDetail(_ item: SchoolHomePriority) -> String {
        let pieces = item.detail.split(separator: "·", maxSplits: 1).map { String($0).trimmingCharacters(in: .whitespaces) }
        guard item.kind == .task, let value = pieces.first else { return item.detail }
        if value.hasPrefix("Термін:"), let key = value.split(separator: ":", maxSplits: 1).last.map({ String($0).trimmingCharacters(in: .whitespaces) }) {
            let source = pieces.count > 1 ? " · \(pieces[1])" : ""
            return "Термін: \(SchoolHubFormat.shortDay(key))\(source)"
        }
        return item.detail
    }

    private func messagePreview(_ message: SchoolHubLetter) -> String? {
        let text = message.translation ?? message.originalText
        let compact = text.split(whereSeparator: \.isWhitespace).joined(separator: " ")
        return compact.isEmpty ? nil : compact
    }

    private func eventKey(_ event: SchoolHubEvent) -> String? { SchoolHubLogic.dayKey(for: event.startsAt, allDay: event.allDay) }
    private func eventDay(_ event: SchoolHubEvent) -> String { eventKey(event).map(SchoolHubFormat.dayNumber) ?? "—" }
    private func eventMonth(_ event: SchoolHubEvent) -> String { eventKey(event).map(SchoolHubFormat.month) ?? "" }
    private func eventSummary(_ event: SchoolHubEvent) -> String {
        guard let start = eventKey(event) else { return SchoolHubFormat.time(event) }
        if event.allDay, let end = SchoolHubLogic.dayKey(for: event.endsAt, allDay: event.allDay), end != start {
            return "\(SchoolHubFormat.shortDay(start)) – \(SchoolHubFormat.shortDay(end)) · увесь день"
        }
        return SchoolHubFormat.time(event)
    }
}

private struct SchoolTeamsFutureView: View {
    var body: some View {
        ScrollView { VStack(alignment: .leading, spacing: 18) {
            NovaDestinationHeader(eyebrow: "МАЙБУТНЄ ДЖЕРЕЛО", title: "Microsoft Teams", detail: "Підключення ще не налаштоване для цієї сім’ї.", tint: NovaTodayTokens.indigo, symbol: "person.2.badge.gearshape")
            NovaSurface(tint: NovaTodayTokens.indigo) { Text("Коли безпечна інтеграція буде доступна, тут можуть з’явитися завдання, матеріали, оголошення й календар Teams. Orbit не підключатиме обліковий запис і не запитуватиме доступ без окремого підтвердження.").font(.subheadline).foregroundStyle(.secondary) }
        }.padding(16) }.background(NovaTodayTokens.canvas.ignoresSafeArea()).navigationTitle("Джерела")
    }
}

// MARK: - Overview

private struct SchoolOverviewView: View {
    let store: SchoolHubStore
    let navigate: (SchoolHubSection) -> Void
    private var now: Date { Date() }
    private var today: String { SchoolHubLogic.dayKey(of: now) }
    private var tomorrow: String { SchoolHubLogic.addDays(1, to: today) ?? today }

    var body: some View {
        let tasks = store.hubTasks
        let groups = SchoolHubLogic.groupTasks(tasks, today: today, sourceDates: store.sourceDates, now: now)
        let events = store.hubEvents
        let tomorrowEvents = SchoolHubLogic.events(events, on: tomorrow).filter(SchoolHubLogic.isDayRelevant)
        let tomorrowTasks = SchoolHubLogic.tasks(tasks, dueOn: tomorrow)
        let prep = SchoolHubLogic.preparation(for: tomorrow, tasks: tasks)
        List {
            statusSection
            tomorrowSection(events: tomorrowEvents, tasks: tomorrowTasks, prep: prep)
            attentionSection(groups: groups)
            taskPreviewSection(tasks: tasks)
            newSection
            upcomingSection(events: events)
            sourcesSection
            Section {
                NavigationLink { SchoolBrainView() } label: { Label("Запитати про школу", systemImage: "sparkles") }.frame(minHeight: OrbitSpacing.minTarget)
            }
        }
        .listStyle(.plain)
        .listSectionSpacing(.compact)
        .refreshable { await store.load() }
    }

    @ViewBuilder private var statusSection: some View {
        if store.itemsPhase == .failed || store.calendarPhase == .failed || store.tasksPhase == .failed || store.actionTasksPhase == .failed {
            Section {
                SchoolNotice(text: staleText, systemImage: "exclamationmark.triangle.fill")
                Button("Повторити") { Task { await store.load() } }.frame(minHeight: OrbitSpacing.minTarget)
            }
        } else if store.itemsPhase == .loading && !store.itemsLoadedOnce {
            Section { ProgressView("Завантажуємо школу…").frame(maxWidth: .infinity) }
        } else if store.taskCoverageTruncated {
            Section { SchoolNotice(text: "Показано перші 2 000 шкільних справ; відкрийте пошук або історію пізніше для решти записів.", systemImage: "exclamationmark.triangle") }
        } else if store.taskCoverage != nil && store.taskCoverage != "all" {
            Section { SchoolNotice(text: "Показано обмежене вікно шкільних справ; частина далеких або безстрокових записів може бути поза ним.", systemImage: "calendar.badge.exclamationmark") }
        }
    }

    private var staleText: String {
        let hasData = store.itemsLoadedOnce || store.calendarLoadedOnce
        let failed = [store.itemsPhase == .failed ? "листи й справи" : nil, store.calendarPhase == .failed ? "календар" : nil].compactMap { $0 }.joined(separator: ", ")
        return hasData ? "Не вдалося оновити: \(failed). Показано раніше завантажені дані — вони можуть бути застарілими." : "Не вдалося завантажити: \(failed). Відсутність записів нижче не означає, що нічого немає."
    }

    private func tomorrowSection(events: [SchoolHubEvent], tasks: [SchoolHubTask], prep: [SchoolHubTask]) -> some View {
        Section {
            if events.isEmpty && tasks.isEmpty {
                SchoolNotice(text: store.calendarPhase == .loaded && store.itemsPhase == .loaded ? "У завантажених даних на завтра подій і справ немає." : "Дані на завтра недоступні — календар або справи не завантажено.", systemImage: "moon.zzz")
                    .listRowBackground(Color.accentColor.opacity(0.10))
            }
            ForEach(events) { event in
                if let source = store.calendarEvent(uid: event.uid) {
                    NavigationLink { SchoolEventDetailView(event: source) } label: { SchoolEventRow(event: event) }
                        .listRowBackground(Color.accentColor.opacity(0.10))
                }
            }
            ForEach(tasks) { SchoolTaskRow(store: store, task: $0, today: today).listRowBackground(Color.accentColor.opacity(0.10)) }
            if !prep.isEmpty {
                VStack(alignment: .leading, spacing: 3) {
                    Text("Підготуватись (за текстами джерел)").font(.footnote.weight(.semibold))
                    ForEach(prep) { Label($0.action ?? $0.title, systemImage: "circle.dotted").font(.footnote) }
                }
                .accessibilityElement(children: .combine)
                .listRowBackground(Color.accentColor.opacity(0.10))
            }
        } header: { SchoolSectionHeader(title: "Завтра · \(SchoolHubFormat.long(tomorrow))", systemImage: "sunrise") }
    }

    private func attentionSection(groups: SchoolTaskGroups) -> some View {
        let weekHorizon = SchoolHubLogic.addDays(7, to: today) ?? today
        let soon = groups.dated.filter { task in
            guard let key = SchoolHubLogic.dayKey(for: task.dueAt, allDay: task.allDay) else { return false }
            return key <= weekHorizon
        }
        let urgent = groups.overdue + soon + groups.undated
        let shown = Array(urgent.prefix(4))
        let rest = urgent.count - shown.count
        return Section {
            if urgent.isEmpty && groups.undatedOlder.isEmpty {
                SchoolNotice(text: store.itemsPhase == .loaded ? "Відкритих справ без дати чи прострочених у завантажених листах немає." : "Справи не завантажено.", systemImage: "checkmark.circle")
            }
            ForEach(shown) { SchoolTaskRow(store: store, task: $0, overdue: groups.overdue.contains($0), today: today) }
            if rest > 0 {
                Button { navigate(.tasks) } label: { Text("Ще \(rest) · усі справи").font(.footnote.weight(.semibold)) }.frame(minHeight: OrbitSpacing.minTarget)
            }
            if !groups.undatedOlder.isEmpty {
                DisclosureGroup("Старіші без дати (\(groups.undatedOlder.count)) · лишаються відкритими") {
                    ForEach(groups.undatedOlder) { SchoolTaskRow(store: store, task: $0, today: today) }
                }.font(.footnote).frame(minHeight: OrbitSpacing.minTarget)
            }
        } header: {
            SchoolSectionHeader(title: "Потребує уваги", count: urgent.count + groups.undatedOlder.count, linkTitle: "Усі справи") { navigate(.tasks) }
        }
    }

    private func taskPreviewSection(tasks: [SchoolHubTask]) -> some View {
        let openTasks = tasks.filter { $0.status != "completed" }
        let preview = openTasks.sorted { lhs, rhs in
            let left = SchoolHubLogic.dayKey(for: lhs.dueAt, allDay: lhs.allDay) ?? "9999-99-99"
            let right = SchoolHubLogic.dayKey(for: rhs.dueAt, allDay: rhs.allDay) ?? "9999-99-99"
            return left != right ? left < right : lhs.id < rhs.id
        }.prefix(3)
        return Section {
            if store.tasksPhase == .failed && !store.tasksLoadedOnce {
                SchoolNotice(text: "Справи не вдалося завантажити — нуль не означає, що справ немає.", systemImage: "exclamationmark.triangle")
            } else if preview.isEmpty {
                SchoolNotice(text: store.tasksPhase == .loaded ? "Відкритих справ немає." : "Справи ще завантажуються.", systemImage: "checkmark.circle")
            } else {
                ForEach(Array(preview)) { task in
                    SchoolTaskRow(store: store, task: task, today: today)
                }
            }
        } header: {
            SchoolSectionHeader(title: "Шкільні справи", count: openTasks.count, linkTitle: "Усі справи") { navigate(.tasks) }
        }
    }

    private var newSection: some View {
        let allUnread = store.items.filter(\.unread)
        let unread = allUnread.prefix(3)
        return Section {
            if unread.isEmpty { SchoolNotice(text: store.itemsPhase == .loaded ? "Непрочитаних у Orbit немає." : "Листи не завантажено.", systemImage: "envelope.open") }
            ForEach(Array(unread)) { item in
                NavigationLink { SchoolDetailView(item: item, store: store) } label: { SchoolLetterRow(item: item) }
            }
        } header: {
            SchoolSectionHeader(title: "Нове від школи", count: allUnread.count, linkTitle: "Усе") { navigate(.letters) }
        }
    }

    private func upcomingSection(events: [SchoolHubEvent]) -> some View {
        let horizon = SchoolHubLogic.addDays(14, to: today) ?? today
        let upcoming = events.filter { event in
            guard SchoolHubLogic.isDayRelevant(event), let key = SchoolHubLogic.dayKey(for: event.startsAt, allDay: event.allDay) else { return false }
            return key > tomorrow && key <= horizon
        }.sorted { ($0.startsAt ?? "") < ($1.startsAt ?? "") }.prefix(3)
        return Section {
            if upcoming.isEmpty { SchoolNotice(text: store.calendarPhase == .loaded ? "У завантаженому календарі найближчих 14 днів подій немає." : "Календар не завантажено.", systemImage: "calendar") }
            ForEach(Array(upcoming)) { event in
                if let source = store.calendarEvent(uid: event.uid) {
                    NavigationLink { SchoolEventDetailView(event: source) } label: { SchoolEventRow(event: event, showDay: true) }
                }
            }
        } header: {
            SchoolSectionHeader(title: "Найближчі події", linkTitle: "Календар") { navigate(.calendar) }
        }
    }

    private var sourcesSection: some View {
        Section {
            LabeledContent("Schulmanager") {
                Label("Лише читання", systemImage: "checkmark.circle.fill").foregroundStyle(NovaTodayTokens.teal)
            }
            Text("Листи, дати й вкладення показані з авторизованого джерела. Orbit не надсилає відповіді й не змінює Schulmanager.")
                .font(.footnote).foregroundStyle(.secondary)
            LabeledContent("Microsoft Teams") {
                Label("Не підключено", systemImage: "minus.circle").foregroundStyle(.secondary)
            }
            NavigationLink { SchoolEmailView() } label: { Label("Email від вчителів", systemImage: "envelope.badge") }
                .frame(minHeight: OrbitSpacing.minTarget)
                .orbitRequires(.schoolWrite)
        } header: { SchoolSectionHeader(title: "Джерела") }
    }
}

// MARK: - Rows

private struct SchoolLetterRow: View {
    let item: OrbitSchoolItem
    var body: some View {
        let title = item.displayTitle.isEmpty ? (item.type == "letter" ? "Лист" : "Повідомлення") : item.displayTitle
        let sender = item.sender.isEmpty ? (item.type == "letter" ? "Лист" : "Повідомлення") : item.sender
        var meta = [sender]
        if let date = item.sourceTimestamp ?? item.importedAt { meta.append(SchoolHubFormat.formatter("d MMM").string(from: date)) }
        if let count = item.tasks?.count, count > 0 { meta.append("\(count) справ") }
        return HStack(alignment: .top, spacing: 10) {
            Circle().fill(item.unread ? Color.accentColor : .clear).frame(width: 8, height: 8).padding(.top, 6).accessibilityHidden(true)
            VStack(alignment: .leading, spacing: 2) {
                Text(title).font(.callout.weight(item.unread ? .semibold : .regular)).lineLimit(2)
                Text(meta.joined(separator: " · ")).font(.caption).foregroundStyle(.secondary).lineLimit(1)
            }
        }
        .frame(minHeight: OrbitSpacing.minTarget, alignment: .leading)
        .accessibilityElement(children: .combine)
        .accessibilityValue(item.unread ? "Непрочитано" : "")
    }
}

private struct SchoolEventRow: View {
    let event: SchoolHubEvent
    var showDay = false
    var body: some View {
        let relevance = SchoolHubLogic.relevance(of: event)
        let key = SchoolHubLogic.dayKey(for: event.startsAt, allDay: event.allDay)
        HStack(alignment: .top, spacing: 12) {
            Group {
                if showDay, let key {
                    VStack(spacing: 0) {
                        Text(SchoolHubFormat.dayNumber(key)).font(.title3.weight(.bold)).foregroundStyle(Color.accentColor)
                        Text(SchoolHubFormat.month(key)).font(.caption2).foregroundStyle(.secondary)
                    }
                } else {
                    Text(SchoolHubFormat.time(event)).font(.caption.weight(.semibold).monospacedDigit()).foregroundStyle(Color.accentColor).lineLimit(2).minimumScaleFactor(0.8)
                }
            }
            .frame(width: 46)
            VStack(alignment: .leading, spacing: 3) {
                Text(event.title).font(.callout.weight(.medium)).lineLimit(3).fixedSize(horizontal: false, vertical: true)
                HStack(spacing: 6) {
                    SchoolRelevanceMarker(relevance: relevance)
                    if showDay { Text("· \(SchoolHubFormat.time(event))").font(.caption).foregroundStyle(.secondary) }
                    if !event.location.isEmpty { Text("· \(event.location)").font(.caption).foregroundStyle(.secondary).lineLimit(1) }
                }
            }
        }
        .frame(minHeight: OrbitSpacing.minTarget, alignment: .leading)
        .accessibilityElement(children: .combine)
    }
}

private struct SchoolTaskRow: View {
    let store: SchoolHubStore
    let task: SchoolHubTask
    var overdue = false
    var today = SchoolHubLogic.dayKey(of: Date())
    @State private var actionError: String?
    @State private var showCalendar = false
    @State private var pendingStatusChange: SchoolTaskStatusConfirmation?

    var body: some View {
        let item = store.item(id: task.sourceItemId)
        let evidence = SchoolHubLogic.evidence(forTask: task, sourceLoaded: item != nil, activeNames: store.studentNames, sourceText: item?.originalPlainText ?? item?.originalGerman ?? "")
        let dueKey = SchoolHubLogic.effectiveTaskDay(task, sourceDates: store.sourceDates)
        let fromLetter = SchoolHubLogic.usesSourceDate(task, sourceDates: store.sourceDates)
        let actuallyOverdue = task.status != "completed" && (dueKey.map { SchoolHubLogic.isOverdue(day: $0, today: today) } ?? false)
        let days = dueKey.flatMap { SchoolHubFormat.daysFrom(today, to: $0) }
        let warn = actuallyOverdue || (days.map { $0 <= 2 } ?? false)
        let updating = store.isUpdating(task)
        let row = HStack(alignment: .center, spacing: 10) {
            Button {
                toggleStatus()
            } label: {
                Image(systemName: task.status == "completed" ? "checkmark.circle.fill" : "circle")
                    .font(.title3)
                    .foregroundStyle(task.status == "completed" ? NovaTodayTokens.teal : Color.secondary.opacity(0.8))
                    .frame(width: 44, height: 44)
                    .overlay { if updating { ProgressView().tint(NovaTodayTokens.teal) } }
            }
            .buttonStyle(.plain)
            .disabled(updating || !task.identityStable || !store.actionCapability.canMutate)
            .accessibilityLabel(task.status == "completed" ? "Повернути справу у відкриті" : "Позначити справу виконаною")
            .accessibilityValue(updating ? "Зберігається" : (task.status == "completed" ? "Виконано" : "Відкрито"))
            .accessibilityHint("Подвійне натискання змінює стан справи")
            NavigationLink { SchoolTaskDetailView(store: store, task: task) } label: {
                HStack(alignment: .center, spacing: 10) {
                    VStack(alignment: .leading, spacing: 2) {
                        HStack(alignment: .firstTextBaseline, spacing: 5) {
                            Text(task.title).font(.callout.weight(.medium)).lineLimit(2)
                            SchoolTrustGlyph(evidence: evidence)
                        }
                        metaLine(dueKey: dueKey, days: days, warn: warn, overdue: actuallyOverdue, fromLetter: fromLetter, item: item, evidence: evidence)
                            .frame(maxWidth: .infinity, alignment: .leading)
                    }
                }
                .frame(maxWidth: .infinity, alignment: .leading)
            }
            .buttonStyle(.plain)
            .accessibilityLabel(task.title)
            .accessibilityValue("\(task.status == "completed" ? "Виконано" : "Відкрито")\(task.calendarEventId != nil ? ", є в календарі" : "")")
        }
        .frame(minHeight: 56, alignment: .leading)
        row
            .swipeActions(edge: .trailing, allowsFullSwipe: false) {
                if store.actionTasksPhase == .loaded && task.identityStable {
                Button {
                    toggleStatus()
                } label: {
                    Label(task.status == "completed" ? "Відкрити" : "Готово", systemImage: task.status == "completed" ? "arrow.uturn.backward" : "checkmark")
                }.tint(task.status == "completed" ? .orange : NovaTodayTokens.teal)
                }
            }
            .swipeActions(edge: .leading, allowsFullSwipe: false) {
                if task.canAddToCalendar && task.calendarEventId == nil {
                    Button { showCalendar = true } label: { Label("До календаря", systemImage: "calendar.badge.plus") }.tint(NovaTodayTokens.indigo)
                }
            }
            .contextMenu {
                if task.canAddToCalendar && task.calendarEventId == nil {
                    Button { showCalendar = true } label: { Label("Додати до календаря", systemImage: "calendar.badge.plus") }.orbitRequires(.calendarWrite)
                }
            }
            .sheet(isPresented: $showCalendar) { SchoolTaskCalendarSheet(store: store, task: task) }
            .confirmationDialog(
                pendingStatusChange?.title ?? "Змінити стан справи?",
                isPresented: Binding(get: { pendingStatusChange != nil }, set: { if !$0 { pendingStatusChange = nil } }),
                titleVisibility: .visible
            ) {
                if let pendingStatusChange {
                    Button(pendingStatusChange.actionTitle) { confirmStatusChange(pendingStatusChange) }
                }
                Button("Скасувати", role: .cancel) { pendingStatusChange = nil }
            } message: {
                Text(task.title)
            }
            .alert("Стан справи", isPresented: Binding(get: { actionError != nil }, set: { if !$0 { actionError = nil } })) {
            Button("Гаразд") { actionError = nil }
        } message: {
            Text(actionError ?? "")
        }
    }

    private func toggleStatus() {
        guard !store.isUpdating(task), task.identityStable, store.actionCapability.canMutate else { return }
        pendingStatusChange = SchoolTaskStatusConfirmation(completed: task.status == "completed")
    }

    private func confirmStatusChange(_ confirmation: SchoolTaskStatusConfirmation) {
        guard !store.isUpdating(task), task.identityStable, store.actionCapability.canMutate else { return }
        pendingStatusChange = nil
        let completed = confirmation == .complete
        Task {
            do { try await store.setTaskStatus(task, completed: completed) }
            catch { actionError = "Не вдалося зберегти стан справи. Перевірте з’єднання й повторіть." }
        }
    }

    private func metaLine(dueKey: String?, days: Int?, warn: Bool, overdue: Bool, fromLetter: Bool, item: OrbitSchoolItem?, evidence: SchoolEvidence) -> some View {
        var due = "Без дати"
        if let dueKey {
            due = SchoolHubFormat.shortDay(dueKey)
            if let days { due += " · " + SchoolHubFormat.relative(days) }
        }
        var rest: [String] = [task.provenanceLabel]
        if task.isHighPriority { rest.append("важливо") }
        if let target = task.target, !target.isEmpty { rest.append(target) }
        if task.calendarEventId != nil { rest.append("у календарі") }
        if evidence == .needsVerification { rest.append("перевірити") }
        let dueColor: Color = overdue ? .red : (fromLetter ? .orange : (warn ? Color(red: 0.70, green: 0.42, blue: 0.0) : .secondary))
        return VStack(alignment: .leading, spacing: 2) {
            HStack(alignment: .firstTextBaseline, spacing: 4) {
                Image(systemName: dueKey == nil ? "calendar.badge.questionmark" : (overdue ? "clock.badge.exclamationmark" : "calendar"))
                    .foregroundStyle(dueColor)
                    .accessibilityHidden(true)
                Text(due)
                    .foregroundStyle(dueColor)
                    .fontWeight(warn || fromLetter ? .semibold : .regular)
                    .lineLimit(1)
                    .fixedSize(horizontal: true, vertical: false)
                if fromLetter {
                    Text("дата листа")
                        .font(.caption2.weight(.semibold))
                        .foregroundStyle(.orange)
                }
                if overdue {
                    Text("Прострочено")
                        .font(.caption2.weight(.semibold))
                        .foregroundStyle(.red)
                }
            }
            if !rest.isEmpty {
                Text(rest.joined(separator: " · "))
                    .foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
            }
        }
        .font(.caption2)
        .fixedSize(horizontal: false, vertical: true)
    }
}

struct SchoolTaskDetailView: View {
    let store: SchoolHubStore
    let task: SchoolHubTask
    @Environment(\.dismiss) private var dismiss
    @State private var updating = false
    @State private var error: String?
    @State private var showCalendar = false
    @State private var showPlanSheet = false
    @State private var pendingStatusChange: SchoolTaskStatusConfirmation?
    @State private var history: [OrbitSchoolActionHistoryEntry] = []
    @State private var pendingFamilyDelete = false

    private var currentTask: SchoolHubTask { store.hubTasks.first { $0.id == task.id } ?? task }
    private var taskIsCompleted: Bool { currentTask.status == "completed" }
    private var source: OrbitSchoolItem? { store.item(id: task.sourceItemId) }
    /// "Title · 17 листопада": the letter's own title plus its date, so the links of a merged task are distinguishable.
    private func sourceLinkTitle(_ link: SchoolTaskSourceLink, item: OrbitSchoolItem) -> String {
        let name = item.displayTitle.isEmpty ? (link.title ?? "Лист") : item.displayTitle
        guard let raw = link.date, let date = ISO8601DateFormatter().date(from: raw) ?? { let f = ISO8601DateFormatter(); f.formatOptions = [.withInternetDateTime, .withFractionalSeconds]; return f.date(from: raw) }() else { return name }
        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: "uk_UA")
        formatter.timeZone = SchoolHubLogic.schoolTimeZone
        formatter.dateFormat = "d MMMM"
        return "\(name) · \(formatter.string(from: date))"
    }
    private var dueKey: String? { SchoolHubLogic.dayKey(for: task.schoolDeadlineAt, allDay: task.schoolDeadlineAllDay) }
    /// Owner removes a family task by hand (copies made from School items). Removal is final on the server.
    private func deleteFamilyTask() async {
        guard let id = currentTask.actionID, !id.isEmpty else { return }
        updating = true; defer { updating = false }
        do { try await MainProductAPI.shared.deleteSchoolFamilyTask(id: id); dismiss() }
        catch { self.error = "Не вдалося видалити справу: \(String(describing: error).prefix(200))" }
    }
    private func loadHistory() async {
        guard let id = currentTask.actionID, !id.isEmpty else { history = []; return }
        if let result = try? await MainProductAPI.shared.schoolActionHistory(entityId: id) { history = result.history.sorted { $0.createdAt > $1.createdAt } }
    }
    private static let historyFormatter: DateFormatter = {
        let f = DateFormatter(); f.locale = Locale(identifier: "uk_UA"); f.timeZone = SchoolHubLogic.schoolTimeZone; f.dateFormat = "d MMM yyyy, HH:mm"; return f
    }()
    static func historyLine(_ entry: OrbitSchoolActionHistoryEntry) -> String {
        let what: String
        switch entry.action {
        case "created": what = "Створено"
        case "completed": what = "Виконано"
        case "reopened": what = "Повернуто у відкриті"
        case "updated": what = "Змінено"
        default: what = entry.action
        }
        let who = (entry.actorName ?? "").isEmpty ? "" : " · \(entry.actorName ?? "")"
        return "\(what): \(historyFormatter.string(from: entry.createdAt))\(who)"
    }
    private var canEditPlan: Bool { store.actionTasksPhase == .loaded && store.actionCapability.canMutate && task.identityStable }

    var body: some View {
        VStack(spacing: 0) {
        Routes05Mast(section: "school", backAction: { dismiss() }, backLabel: "Назад до справ")
        ScrollViewReader { proxy in
        ScrollView {
            VStack(alignment: .leading, spacing: 18) {
                HStack {
                    Spacer()
                    Text(task.kind == "family" ? "СІМЕЙНА СПРАВА" : "ДЖЕРЕЛО ШКОЛИ").font(.caption2.weight(.black).monospaced())
                }
                HStack(spacing: 8) {
                    detailTag(task.kind == "family" ? "ORBIT · FAMILY" : "SOURCE · SCHOOL", tint: task.kind == "family" ? Routes05Tokens.lilac : Routes05Tokens.mint)
                    detailTag(taskIsCompleted ? "ВИКОНАНО" : "ВІДКРИТО", tint: taskIsCompleted ? Routes05Tokens.mint : Routes05Tokens.yellow)
                }
                if let last = history.first(where: { $0.action == (taskIsCompleted ? "completed" : "reopened") }) {
                    Text(Self.historyLine(last)).font(.caption).foregroundStyle(Routes05Tokens.secondary).fixedSize(horizontal: false, vertical: true)
                }
                HStack(alignment: .top, spacing: 12) {
                    Routes05HeadingText(task.title, tracking: -0.8, basePoints: 30, lineLimit: 3).textSelection(.enabled)
                    Spacer(minLength: 0)
                    Image(systemName: task.kind == "family" ? "checklist" : "list.bullet.rectangle")
                        .font(.title2.weight(.black))
                        .foregroundStyle(Routes05Tokens.accentInk)
                        .frame(width: 48, height: 48)
                        .background(Routes05Tokens.orange, in: Circle())
                        .overlay(Circle().stroke(Routes05Tokens.accentInk, lineWidth: 1.5))
                        .accessibilityHidden(true)
                }
                if let action = task.action, action != task.title { Text(action).font(.body).fixedSize(horizontal: false, vertical: true).textSelection(.enabled) }
                detailCard {
                    Label(task.provenanceLabel, systemImage: task.kind == "family" ? "person.2" : "building.2.crop.circle")
                        .font(.callout.weight(.bold))
                    if let target = task.target, !target.isEmpty { Text("Кого стосується: \(target)").font(.caption).foregroundStyle(Routes05Tokens.secondary) }
                    if let importance = task.importance, !importance.isEmpty { Text("Позначка джерела: \(importance)").font(.caption).foregroundStyle(Routes05Tokens.secondary) }
                }
                mainActionCard(background: taskIsCompleted ? Routes05Tokens.mint : Routes05Tokens.orange) {
                    HStack {
                        Text("01  СТАН ORBIT").font(.caption.weight(.black).monospaced())
                        Spacer()
                        Text(taskIsCompleted ? "ВИКОНАНО" : "ВІДКРИТО").font(.caption2.weight(.black).monospaced())
                    }
                    if store.actionTasksPhase == .loaded && store.actionCapability.canMutate && task.identityStable {
                        Button { pendingStatusChange = SchoolTaskStatusConfirmation(completed: taskIsCompleted) } label: {
                            Label(taskIsCompleted ? "Повернути у відкриті" : "Позначити виконаною", systemImage: taskIsCompleted ? "arrow.uturn.backward.circle" : "checkmark.circle")
                                .font(.body.weight(.bold))
                                .frame(maxWidth: .infinity, minHeight: 44, alignment: .leading)
                                .padding(.horizontal, 12)
                                .foregroundStyle(Routes05Tokens.ink)
                                .background(Routes05Tokens.surface)
                                .overlay(RoundedRectangle(cornerRadius: 4).stroke(Routes05Tokens.accentInk, lineWidth: 1.2))
                        }.buttonStyle(.plain).disabled(updating)
                        Text(task.kind == "family" ? "Завершення збережеться у сімейних справах Orbit." : "Позначка лише в Orbit; школі відповідь автоматично не надсилається.").font(.caption)
                        if updating { ProgressView().tint(Routes05Tokens.accentInk) }
                    } else {
                        Label(!task.identityStable ? "Немає стабільного ідентифікатора." : (store.actionCapability.canMutate ? "Дія тимчасово недоступна." : store.actionCapability.message), systemImage: "info.circle")
                    }
                }
                detailCard {
                    Text("02  КОЛИ І КОГО СТОСУЄТЬСЯ").font(.caption.weight(.black).monospaced()).tracking(0.5)
                    Label(dueKey.map { "Термін зі школи: \(SchoolHubFormat.long($0))" } ?? "Термін джерела не вказано", systemImage: dueKey == nil ? "calendar.badge.questionmark" : "calendar.badge.clock")
                    let planKey = task.planningDayKey
                    Label(planKey.map { "Дата виконання: \(SchoolHubFormat.long($0))" } ?? "Дату виконання не задано", systemImage: planKey == nil ? "calendar.badge.plus" : "calendar.badge.clock")
                        .font(.callout.weight(.bold))
                    if canEditPlan {
                        Button { showPlanSheet = true } label: {
                            Label(planKey == nil ? "Задати дату виконання" : "Змінити дату виконання", systemImage: "calendar")
                                .font(.body.weight(.bold))
                                .frame(maxWidth: .infinity, minHeight: 44, alignment: .leading)
                        }
                        .foregroundStyle(Routes05Tokens.accentInk)
                        .padding(.horizontal, 10)
                        .background(Routes05Tokens.yellow, in: RoundedRectangle(cornerRadius: 4))
                        .overlay(RoundedRectangle(cornerRadius: 4).stroke(Routes05Tokens.accentInk, lineWidth: 1))
                        .buttonStyle(.plain)
                        .accessibilityIdentifier("routes05-task-plan-date")
                        Text("Дата зберігається лише в Orbit; шкільний термін не змінюється.").font(.caption).foregroundStyle(Routes05Tokens.secondary)
                    }
                    if task.canAddToCalendar {
                        if task.calendarEventId != nil { Label("Подію вже додано до календаря Orbit", systemImage: "calendar.badge.checkmark").foregroundStyle(NovaTodayTokens.teal) }
                        else {
                            Button { showCalendar = true } label: {
                                Label("Додати в календар", systemImage: "calendar.badge.plus")
                                    .font(.body.weight(.bold))
                                    .frame(maxWidth: .infinity, minHeight: 44, alignment: .leading)
                            }
                            .foregroundStyle(Routes05Tokens.accentInk)
                            .padding(.horizontal, 10)
                            .background(Routes05Tokens.mint, in: RoundedRectangle(cornerRadius: 4))
                            .overlay(RoundedRectangle(cornerRadius: 4).stroke(Routes05Tokens.accentInk, lineWidth: 1))
                            .buttonStyle(.plain)
                            .orbitRequires(.calendarWrite)
                        }
                    }
                }
                if let reason = task.reason, !reason.isEmpty { detailCard { Text("КОНТЕКСТ").font(.caption.weight(.black).monospaced()); Text(reason).fixedSize(horizontal: false, vertical: true).textSelection(.enabled) } }
                if task.kind == "source", task.sources.count > 1 {
                    detailCard {
                        Text("03  ПОВ’ЯЗАНІ ЛИСТИ (\(task.sources.count))").font(.caption.weight(.black).monospaced())
                        Text("Та сама справа згадується в кількох листах.").font(.footnote).foregroundStyle(.secondary)
                        ForEach(task.sources, id: \.itemId) { link in
                            if let item = store.item(id: link.itemId) {
                                NavigationLink { SchoolDetailView(item: item, store: store) } label: {
                                    Label(sourceLinkTitle(link, item: item), systemImage: item.type == "letter" ? "envelope.open" : "message")
                                }.foregroundStyle(Routes05Tokens.blue).frame(minHeight: 44, alignment: .leading)
                            } else {
                                Label(link.title ?? "Лист недоступний", systemImage: "exclamationmark.triangle").foregroundStyle(.secondary).frame(minHeight: 44, alignment: .leading)
                            }
                        }
                    }
                } else if task.kind == "source" {
                    detailCard {
                        Text("03  ПОВ’ЯЗАНИЙ ЛИСТ").font(.caption.weight(.black).monospaced())
                        if let source { NavigationLink { SchoolDetailView(item: source, store: store) } label: { Label("Відкрити лист або повідомлення", systemImage: source.type == "letter" ? "envelope.open" : "message") }.foregroundStyle(Routes05Tokens.blue).frame(minHeight: OrbitSpacing.minTarget) }
                        else { Label("Пов’язаний лист зараз недоступний", systemImage: "exclamationmark.triangle").foregroundStyle(.secondary) }
                    }
                }
                if store.actionCapability.canMutate {
                    SchoolTaskInlinePreparation(store: store, task: task)
                } else { detailCard { Label(store.actionCapability.message, systemImage: "lock.slash").foregroundStyle(.secondary) } }
                if currentTask.kind == "family", let actionID = currentTask.actionID, !actionID.isEmpty {
                    Button(role: .destructive) { pendingFamilyDelete = true } label: { Label("Видалити справу", systemImage: "trash").frame(maxWidth: .infinity) }
                        .buttonStyle(.bordered).disabled(updating)
                        .confirmationDialog("Видалити справу?", isPresented: $pendingFamilyDelete, titleVisibility: .visible) {
                            Button("Видалити", role: .destructive) { Task { await deleteFamilyTask() } }
                            Button("Скасувати", role: .cancel) {}
                        } message: { Text("Сімейну справу буде видалено назавжди. Лист у Schulmanager не змінюється.") }
                }
                if !history.isEmpty {
                    detailCard {
                        Text("ІСТОРІЯ ЗМІН").font(.caption.weight(.black).monospaced())
                        ForEach(history) { entry in
                            Text(Self.historyLine(entry)).font(.callout).fixedSize(horizontal: false, vertical: true)
                        }
                    }
                }
                HStack(spacing: 10) {
                    futureTile(title: "Доручити", detail: "Майбутня функція")
                    futureTile(title: "Нагадати", detail: "Майбутня функція")
                }
                detailCard { Label(task.provenanceLabel, systemImage: "checkmark.shield").font(.callout.weight(.semibold)); Text("Права й дані провайдера визначає авторизований Orbit, а не назва справи.").font(.caption).foregroundStyle(Routes05Tokens.secondary) }
            }
            .padding(.horizontal, 16).padding(.bottom, 38)
            Color.clear.frame(height: 1).id("routes05-school-task-detail-bottom")
        }
        .refreshable { await store.load(); await loadHistory() }
        .safeAreaPadding(.bottom, 96)
        .onAppear {
            guard Routes05DebugCapture.scrollToBottom else {
                Routes05DebugCapture.markReady(route: "school-task-detail")
                return
            }
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.35) {
                proxy.scrollTo("routes05-school-task-detail-bottom", anchor: .bottom)
                DispatchQueue.main.asyncAfter(deadline: .now() + 0.55) {
                    Routes05DebugCapture.markReady(route: "school-task-detail")
                }
            }
        }
        }
        .background(Routes05Tokens.canvas)
        .task(id: "\(currentTask.actionID ?? "")|\(currentTask.status)") { await loadHistory() }
        .confirmationDialog(pendingStatusChange?.title ?? "Змінити стан справи?", isPresented: Binding(get: { pendingStatusChange != nil }, set: { if !$0 { pendingStatusChange = nil } }), titleVisibility: .visible) {
            if let pendingStatusChange { Button(pendingStatusChange.actionTitle) { confirmStatusChange(pendingStatusChange) } }
            Button("Скасувати", role: .cancel) { pendingStatusChange = nil }
        } message: { Text(task.title) }
        .navigationTitle("Справа")
        .navigationBarTitleDisplayMode(.inline)
        .novaDockAwareScrollContent()
        .toolbar(.hidden, for: .navigationBar)
        .navigationBarBackButtonHidden(true)
        .sheet(isPresented: $showCalendar) { SchoolTaskCalendarSheet(store: store, task: task) }
        .sheet(isPresented: $showPlanSheet) {
            SchoolTaskPlanDateSheet(initialDayKey: task.planningDayKey ?? dueKey) { dayKey in try await store.setPlanningDate(task, dayKey: dayKey) }
        }
        .alert("Стан справи", isPresented: .constant(error != nil)) { Button("Гаразд") { error = nil } } message: { Text(error ?? "") }
        }
    }

    @ViewBuilder private func detailCard<Content: View>(@ViewBuilder _ content: () -> Content) -> some View {
        VStack(alignment: .leading, spacing: 10, content: content)
            .padding(14).frame(maxWidth: .infinity, alignment: .leading)
            .background(Routes05Tokens.surface)
            .overlay(RoundedRectangle(cornerRadius: 4).stroke(Routes05Tokens.rule, lineWidth: 1))
    }

    @ViewBuilder private func mainActionCard<Content: View>(background: Color = Routes05Tokens.orange, @ViewBuilder _ content: () -> Content) -> some View {
        VStack(alignment: .leading, spacing: 10, content: content)
            .padding(14).frame(maxWidth: .infinity, alignment: .leading)
            .foregroundStyle(Routes05Tokens.accentInk)
            .background {
                RoundedRectangle(cornerRadius: 4)
                    .fill(background)
                    .shadow(color: Routes05Tokens.accentInk, radius: 0, x: 3, y: 3)
            }
            .overlay(RoundedRectangle(cornerRadius: 4).stroke(Routes05Tokens.accentInk, lineWidth: 1.5))
    }

    private func detailTag(_ title: String, tint: Color) -> some View {
        Text(title).font(.caption2.weight(.black).monospaced()).foregroundStyle(Routes05Tokens.accentInk).padding(.horizontal, 10).padding(.vertical, 6).background(tint, in: Capsule())
    }

    private func futureTile(title: String, detail: String) -> some View {
        VStack(alignment: .leading, spacing: 7) { Image(systemName: "lock.fill"); Spacer(); Text(title).font(.callout.weight(.bold)); Text(detail).font(.caption).foregroundStyle(Routes05Tokens.secondary) }
            .padding(13).frame(maxWidth: .infinity, minHeight: 100, alignment: .leading).background(Routes05Tokens.surface).overlay(RoundedRectangle(cornerRadius: 4).stroke(Routes05Tokens.rule, lineWidth: 1)).opacity(0.55).accessibilityElement(children: .combine).accessibilityLabel("\(title): майбутня функція, недоступна")
    }

    private func confirmStatusChange(_ confirmation: SchoolTaskStatusConfirmation) {
        guard !updating, task.identityStable, store.actionCapability.canMutate else { return }
        pendingStatusChange = nil
        updating = true
        let completed = confirmation == .complete
        Task {
            defer { updating = false }
            do { try await store.setTaskStatus(task, completed: completed) }
            catch { self.error = "Не вдалося зберегти стан справи. Перевірте з’єднання й повторіть." }
        }
    }
}

/// Picks the family's planned execution date of a task (Orbit-owned; the school's deadline is never changed).
private struct SchoolTaskPlanDateSheet: View {
    let onSave: (String) async throws -> Void
    @Environment(\.dismiss) private var dismiss
    @State private var date: Date
    @State private var saving = false
    @State private var error: String?

    init(initialDayKey: String?, onSave: @escaping (String) async throws -> Void) {
        self.onSave = onSave
        _date = State(initialValue: initialDayKey.flatMap { SchoolHubLogic.date(fromDayKey: $0) } ?? Date())
    }

    var body: some View {
        NavigationStack {
            VStack(alignment: .leading, spacing: 14) {
                DatePicker("Дата виконання", selection: $date, displayedComponents: .date)
                    .datePickerStyle(.graphical)
                    .environment(\.locale, Locale(identifier: "uk_UA"))
                    .environment(\.timeZone, SchoolHubLogic.schoolTimeZone)
                Text("Дата зберігається лише в Orbit; шкільний термін не змінюється.").font(.caption).foregroundStyle(Routes05Tokens.secondary)
                if let error { Text(error).font(.footnote).foregroundStyle(.red) }
                Button { save() } label: {
                    Group { if saving { ProgressView() } else { Text("Зберегти дату").font(.body.weight(.bold)) } }
                        .frame(maxWidth: .infinity, minHeight: 44)
                }
                .foregroundStyle(Routes05Tokens.accentInk)
                .background(Routes05Tokens.yellow, in: RoundedRectangle(cornerRadius: 4))
                .overlay(RoundedRectangle(cornerRadius: 4).stroke(Routes05Tokens.accentInk, lineWidth: 1))
                .buttonStyle(.plain)
                .disabled(saving)
                Spacer(minLength: 0)
            }
            .padding(16)
            .navigationTitle("Дата виконання")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar { ToolbarItem(placement: .topBarLeading) { Button("Скасувати") { dismiss() }.disabled(saving) } }
        }
        .presentationDetents([.large])
    }

    private func save() {
        guard !saving else { return }
        saving = true; error = nil
        let key = SchoolHubLogic.dayKey(of: date)
        Task {
            defer { saving = false }
            do { try await onSave(key); dismiss() }
            catch { self.error = "Не вдалося зберегти дату. Перевірте з’єднання й повторіть." }
        }
    }
}

private struct SchoolTaskInlinePreparation: View {
    let store: SchoolHubStore
    let task: SchoolHubTask
    @State private var checklists: [OrbitSchoolActionChecklist] = []
    @State private var notes: [OrbitSchoolActionNote] = []
    @State private var draft = ""
    @State private var loading = true
    @State private var saving = false
    @State private var error: String?

    private var visibleChecklists: [OrbitSchoolActionChecklist] {
        checklists.filter { checklist in
            SchoolChecklistMatching.matches(
                checklistSourceItemId: checklist.sourceItemId,
                checklistSourceTaskId: checklist.sourceTaskId,
                sourceItemId: task.sourceItemId,
                sourceTaskId: task.actionID
            )
        }
    }
    private var entityID: String? { task.kind == "family" ? task.actionID : task.sourceNoteEntityId }
    private var visibleNotes: [OrbitSchoolActionNote] { notes.filter { $0.entityType == "task" && $0.entityId == entityID } }

    var body: some View {
        detailCard {
            Text("04  ПІДГОТОВКА").font(.caption.weight(.black).monospaced()).tracking(0.5)
            if loading {
                ProgressView("Завантажуємо Orbit-дані…").frame(maxWidth: .infinity, alignment: .leading).frame(minHeight: 44)
            } else if let error {
                Label(error, systemImage: "exclamationmark.triangle").font(.caption).foregroundStyle(Routes05Tokens.secondary)
                Button("Повторити") { Task { await load() } }.frame(minHeight: OrbitSpacing.minTarget)
            } else {
                checklistSurface
                notesSurface
                HStack(spacing: 12) {
                    NavigationLink {
                        SchoolChecklistView(store: store, sourceItemId: task.sourceItemId.isEmpty ? nil : task.sourceItemId, sourceTaskId: task.actionID)
                    } label: {
                        Label("Відкрити повний чекліст", systemImage: "arrow.up.right")
                            .font(.callout.weight(.bold))
                    }
                    .foregroundStyle(Routes05Tokens.blue)
                    .frame(minHeight: OrbitSpacing.minTarget)
                    if let entityID, !entityID.isEmpty {
                        NavigationLink {
                            SchoolNotesView(store: store, entityType: "task", entityId: entityID)
                        } label: {
                            Label("Усі нотатки", systemImage: "note.text")
                                .font(.callout.weight(.bold))
                        }
                        .foregroundStyle(Routes05Tokens.blue)
                        .frame(minHeight: OrbitSpacing.minTarget)
                    }
                }
            }
        }
        .task { await load() }
    }

    @ViewBuilder private var checklistSurface: some View {
        if let checklist = visibleChecklists.first {
            let done = checklist.items.filter { $0.completedAt != nil }.count
            VStack(alignment: .leading, spacing: 7) {
                HStack { Label("Чекліст", systemImage: "checklist"); Spacer(); Text("\(done)/\(checklist.items.count)").font(.caption.monospacedDigit()) }
                ProgressView(value: Double(done), total: Double(max(checklist.items.count, 1))).tint(Routes05Tokens.mint)
                ForEach(checklist.items.prefix(3)) { item in
                    Label(item.title, systemImage: item.completedAt == nil ? "square" : "checkmark.square.fill")
                        .font(.caption).foregroundStyle(item.completedAt == nil ? Routes05Tokens.ink : Routes05Tokens.secondary)
                }
                if checklist.items.count > 3 { Text("Ще \(checklist.items.count - 3) пунктів у повному чеклісті").font(.caption2).foregroundStyle(Routes05Tokens.secondary) }
            }
        } else {
            Label("Чекліста для цієї справи ще немає", systemImage: "checklist").font(.caption).foregroundStyle(Routes05Tokens.secondary)
        }
    }

    @ViewBuilder private var notesSurface: some View {
        if let entityID {
            VStack(alignment: .leading, spacing: 7) {
                Label("Сімейні нотатки", systemImage: "note.text").font(.callout.weight(.semibold))
                if let note = visibleNotes.first { Text(note.content).font(.caption).lineLimit(3).textSelection(.enabled) }
                else { Text("Нотаток ще немає").font(.caption).foregroundStyle(Routes05Tokens.secondary) }
                TextField("Додати нотатку…", text: $draft, axis: .vertical).lineLimit(1...3)
                Button { createNote(entityID: entityID) } label: { HStack { Text("Зберегти нотатку"); if saving { Spacer(); ProgressView() } } }
                    .foregroundStyle(Routes05Tokens.blue)
                    .disabled(saving || draft.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
                    .frame(minHeight: OrbitSpacing.minTarget)
            }
        } else {
            Label("Нотатки недоступні: немає стабільного Orbit identity.", systemImage: "lock.slash").font(.caption).foregroundStyle(Routes05Tokens.secondary)
        }
    }

    private func detailCard<Content: View>(@ViewBuilder _ content: () -> Content) -> some View {
        VStack(alignment: .leading, spacing: 10, content: content)
            .padding(14).frame(maxWidth: .infinity, alignment: .leading)
            .background(Routes05Tokens.surface)
            .overlay(RoundedRectangle(cornerRadius: 4).stroke(Routes05Tokens.rule, lineWidth: 1))
    }

    private func load() async {
#if DEBUG
        if store.scopeKey == "routes05-fixture" {
            let timestamp = Date(timeIntervalSince1970: 1_729_555_200)
            let checklistID = "routes05-checklist-\(task.kind)"
            let entityID = self.entityID ?? (task.kind == "family" ? "routes05-family-task" : task.sourceNoteEntityId ?? "routes05-letter:prepare")
            let itemTitles = task.kind == "family"
                ? ["Купальні речі", "Рушник і змінне взуття", "Вода і квиток"]
                : ["Перевірити новий час зустрічі", "Узгодити участь із Вікою", "Підтвердити участь у Schulmanager"]
            let completedCount = task.kind == "family" ? 1 : 2
            checklists = [OrbitSchoolActionChecklist(
                id: checklistID,
                title: "Підготовка",
                sourceItemId: task.kind == "source" ? task.sourceItemId : nil,
                sourceTaskId: task.kind == "family" ? task.actionID : nil,
                sourceEventUid: nil,
                archivedAt: nil,
                createdAt: timestamp,
                updatedAt: timestamp,
                revision: 1,
                items: itemTitles.enumerated().map { index, title in
                    OrbitSchoolActionChecklistItem(id: "\(checklistID)-\(index)", title: title, sourceKind: task.kind == "family" ? "family" : "source", completedAt: index < completedCount ? timestamp : nil, completedByPersonId: index < completedCount ? "routes05-person" : nil, archivedAt: nil, revision: 1, position: index, createdAt: timestamp, updatedAt: timestamp)
                }
            )]
            notes = [OrbitSchoolActionNote(id: "routes05-note-\(task.kind)", entityType: "task", entityId: entityID, content: task.kind == "family" ? "Рюкзак, рушник і пляшка вже підготовлені." : "Потрібно підтвердити участь до вівторка.", createdByPersonId: "routes05-person", updatedByPersonId: "routes05-person", createdAt: timestamp, updatedAt: timestamp, revision: 1, clientRequestId: nil)]
            loading = false
            return
        }
#endif
        loading = true; error = nil
        do {
            checklists = try await MainProductAPI.shared.schoolActionChecklists().checklists
            if let entityID { notes = try await MainProductAPI.shared.schoolActionNotes(entityType: "task", entityId: entityID).notes }
            loading = false
        } catch {
            loading = false
            self.error = "Підготовчі дані тимчасово недоступні."
        }
    }

    private func createNote(entityID: String) {
        let content = draft.trimmingCharacters(in: .whitespacesAndNewlines); guard !content.isEmpty else { return }
        saving = true
        Task {
            defer { saving = false }
            do { _ = try await MainProductAPI.shared.createSchoolActionNote(entityType: "task", entityId: entityID, content: content); draft = ""; await load() }
            catch { self.error = "Нотатку не збережено. Перевірте доступ і повторіть." }
        }
    }
}

private struct SchoolChecklistView: View {
    let store: SchoolHubStore
    let sourceItemId: String?
    let sourceTaskId: String?
    @State private var checklists: [OrbitSchoolActionChecklist] = []
    @State private var newTitle = ""
    @State private var newItem = ""
    @State private var loading = false
    @State private var error: String?

    private var visible: [OrbitSchoolActionChecklist] {
        checklists.filter { checklist in
            SchoolChecklistMatching.matches(
                checklistSourceItemId: checklist.sourceItemId,
                checklistSourceTaskId: checklist.sourceTaskId,
                sourceItemId: sourceItemId,
                sourceTaskId: sourceTaskId
            )
        }
    }

    var body: some View {
        Group {
            if !store.actionCapability.canMutate {
                SchoolActionsUnavailableView(capability: store.actionCapability) { Task { await store.refreshActionCapability() } }
            } else {
                checklistList
            }
        }
        .navigationTitle("Підготовка")
        .routes05UnsavedInput("school-preparation", when: !(newTitle + newItem).trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
        .navigationBarTitleDisplayMode(.inline)
        .task { if store.actionCapability.canMutate { await load() } }
        .refreshable { if store.actionCapability.canMutate { await load() } }
        .alert("Підготовка", isPresented: .constant(error != nil)) { Button("Гаразд") { error = nil } } message: { Text(error ?? "") }
    }

    private var checklistList: some View {
        List {
            Section {
                Routes05ContextHeader(section: "school", eyebrow: "ACTION CENTER / FAMILY", title: "Справи.\nПо черзі.", detail: "Стан Orbit-справ і джерел школи залишається розділеним.", accent: Routes05Tokens.orange)
            }
            Section {
                TextField("Нова підготовка", text: $newTitle)
                Button("Створити чекліст") { createChecklist() }.disabled(newTitle.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
            } header: { Text("Сімейна підготовка") } footer: { Text("Пункти чекліста належать родині Orbit і не змінюють шкільне джерело.") }
            if visible.isEmpty && !loading {
                ContentUnavailableView("Чеклістів ще немає", systemImage: "checklist", description: Text("Створіть перший список підготовки для цієї справи."))
            }
            ForEach(visible) { checklist in
                Section {
                    ForEach(checklist.items) { item in
                        Button {
                            Task { await update(item, completed: item.completedAt == nil) }
                        } label: {
                            HStack(spacing: 10) {
                                Image(systemName: item.completedAt == nil ? "circle" : "checkmark.circle.fill")
                                    .foregroundStyle(item.completedAt == nil ? .secondary : NovaTodayTokens.teal)
                                Text(item.title).strikethrough(item.completedAt != nil).foregroundStyle(item.completedAt == nil ? .primary : .secondary)
                                Spacer()
                            }
                        }.buttonStyle(.plain).frame(minHeight: OrbitSpacing.minTarget)
                    }
                    HStack {
                        TextField("Додати пункт", text: $newItem)
                        Button("Додати") { addItem(checklist) }.disabled(newItem.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
                    }
                } header: {
                    HStack { Text(checklist.title); Spacer(); Text(progress(checklist)).font(.caption).foregroundStyle(.secondary) }
                }
            }
            if loading { ProgressView().frame(maxWidth: .infinity) }
        }
        .novaDockAwareScrollContent()
    }

    private func load() async {
        loading = true; defer { loading = false }
        do { checklists = try await MainProductAPI.shared.schoolActionChecklists().checklists }
        catch { self.error = "Не вдалося завантажити чеклісти." }
    }
    private func createChecklist() {
        let title = newTitle.trimmingCharacters(in: .whitespacesAndNewlines); guard !title.isEmpty else { return }
        Task { do { _ = try await MainProductAPI.shared.createSchoolActionChecklist(title: title, sourceItemId: sourceItemId, sourceTaskId: sourceTaskId); newTitle = ""; await load() } catch { self.error = "Не вдалося створити чекліст." } }
    }
    private func addItem(_ checklist: OrbitSchoolActionChecklist) {
        let title = newItem.trimmingCharacters(in: .whitespacesAndNewlines); guard !title.isEmpty else { return }
        Task { do { _ = try await MainProductAPI.shared.addSchoolChecklistItem(checklistId: checklist.id, title: title); newItem = ""; await load() } catch { self.error = "Не вдалося додати пункт." } }
    }
    private func update(_ item: OrbitSchoolActionChecklistItem, completed: Bool) async {
        do { _ = try await MainProductAPI.shared.updateSchoolChecklistItem(id: item.id, completed: completed, revision: item.revision); await load() } catch { self.error = "Не вдалося оновити пункт. Можливо, список змінився — оновіть його." }
    }
    private func progress(_ checklist: OrbitSchoolActionChecklist) -> String {
        let done = checklist.items.filter { $0.completedAt != nil }.count
        return "\(done)/\(checklist.items.count)"
    }
}

private struct SchoolNotesView: View {
    let store: SchoolHubStore
    let entityType: String
    let entityId: String
    @State private var notes: [OrbitSchoolActionNote] = []
    @State private var draft = ""
    @State private var editing: OrbitSchoolActionNote?
    @State private var error: String?
    @State private var saving = false
    @State private var pendingRequestID: String?

    var body: some View {
        Group {
            if !store.actionCapability.canMutate {
                List {
                    Section {
                        Routes05ContextHeader(section: "discovery", eyebrow: "PRIVATE / NOTES", title: "Місце\nдля думок.", detail: "Приватні нотатки поточного Orbit-профілю, окремо від тексту школи.", accent: Routes05Tokens.lilac)
                    }
                    Section {
                        SchoolActionsUnavailableView(capability: store.actionCapability) { Task { await store.refreshActionCapability() } }
                    }
                }
                .listStyle(.plain)
            } else {
                notesList
            }
        }
        .navigationTitle("")
        .routes05UnsavedInput("school-notes", when: !draft.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
        .navigationBarTitleDisplayMode(.inline)
        .task { if store.actionCapability.canMutate { await load() } }
        .refreshable { if store.actionCapability.canMutate { await load() } }
        .sheet(item: $editing) { note in SchoolNoteEditor(note: note) { content in try await update(note, content: content) } }
        .alert("Нотатки", isPresented: .constant(error != nil)) { Button("Гаразд") { error = nil } } message: { Text(error ?? "") }
    }

    private var notesList: some View {
        List {
            Section {
                Routes05ContextHeader(section: "discovery", eyebrow: "PRIVATE / NOTES", title: "Місце\nдля думок.", detail: "Приватні нотатки поточного Orbit-профілю, окремо від тексту школи.", accent: Routes05Tokens.lilac)
            }
            Section {
                TextField("Нова нотатка", text: $draft, axis: .vertical).lineLimit(2...5)
                Button { create() } label: { HStack { Text("Зберегти нотатку"); if saving { Spacer(); ProgressView() } } }
                    .disabled(saving || draft.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
            } header: { Text("Мої нотатки") } footer: { Text("Нотатки приватні для поточного Orbit-профілю й чітко відокремлені від тексту школи.") }
            if notes.isEmpty { ContentUnavailableView("Нотаток ще немає", systemImage: "note.text", description: Text("Збережіть власне рішення або пояснення батьків.")) }
            ForEach(notes) { note in
                Button { editing = note } label: {
                    VStack(alignment: .leading, spacing: 4) {
                        Text(note.content).foregroundStyle(.primary).multilineTextAlignment(.leading)
                        Text(note.updatedAt, format: .dateTime.day().month(.abbreviated).hour().minute()).font(.caption).foregroundStyle(.secondary)
                    }.frame(maxWidth: .infinity, alignment: .leading).padding(.vertical, 4)
                }.buttonStyle(.plain)
            }
        }
        .novaDockAwareScrollContent()
    }

    private func load() async {
        do { notes = try await MainProductAPI.shared.schoolActionNotes(entityType: entityType, entityId: entityId).notes }
        catch { self.error = noteError(error, operation: "load") }
    }
    private func create() {
        let content = draft.trimmingCharacters(in: .whitespacesAndNewlines); guard !content.isEmpty else { return }
        let requestID = pendingRequestID ?? UUID().uuidString
        pendingRequestID = requestID
        saving = true
        Task {
            defer { saving = false }
            do {
                _ = try await MainProductAPI.shared.createSchoolActionNote(entityType: entityType, entityId: entityId, content: content, clientRequestId: requestID)
                draft = ""
                pendingRequestID = nil
                await load()
            } catch {
                await load()
                if notes.contains(where: { $0.clientRequestId == requestID }) {
                    draft = ""; pendingRequestID = nil
                } else { self.error = noteError(error, operation: "save") }
            }
        }
    }
    private func update(_ note: OrbitSchoolActionNote, content: String) async throws {
        _ = try await MainProductAPI.shared.updateSchoolActionNote(id: note.id, content: content, revision: note.revision)
        await load()
    }
    private func noteError(_ error: Error, operation: String) -> String {
        if let failure = error as? OrbitHTTPResponseFailure {
            switch failure.status {
            case 401, 403: return "Немає доступу до цієї нотатки або шкільної справи."
            case 404: return "Джерело справи більше недоступне. Оновіть список і спробуйте ще раз."
            case 409: return operation == "save" ? "Нотатку вже збережено або запит конфліктує. Оновіть список." : "Нотатку змінили в іншому місці. Відкрийте її знову перед редагуванням."
            default: return "Сервер тимчасово недоступний. Збережіть текст і повторіть спробу."
            }
        }
        return "Не вдалося \(operation == "load" ? "завантажити нотатки" : operation == "save" ? "зберегти нотатку" : "оновити нотатку"). Перевірте з’єднання й повторіть спробу."
    }
}

private struct SchoolNoteEditor: View {
    let note: OrbitSchoolActionNote
    let save: (String) async throws -> Void
    @Environment(\.dismiss) private var dismiss
    @State private var content: String

    @State private var saving = false
    @State private var error: String?
    init(note: OrbitSchoolActionNote, save: @escaping (String) async throws -> Void) { self.note = note; self.save = save; _content = State(initialValue: note.content) }

    var body: some View {
        NavigationStack {
            TextEditor(text: $content).padding(12).navigationTitle("Редагувати нотатку").navigationBarTitleDisplayMode(.inline).toolbar {
                ToolbarItem(placement: .cancellationAction) { Button("Скасувати") { dismiss() } }
                ToolbarItem(placement: .confirmationAction) { Button { saving = true; Task { do { try await save(content); dismiss() } catch { self.error = "Не вдалося оновити нотатку. Перевірте з’єднання або відкрийте нотатку знову."; saving = false } } } label: { if saving { ProgressView() } else { Text("Зберегти") } }.disabled(saving || content.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty) }
            }
        }
        .alert("Нотатки", isPresented: .constant(error != nil)) { Button("Гаразд") { error = nil } } message: { Text(error ?? "") }
    }

}

private struct SchoolFamilyTaskEditorView: View {
    let store: SchoolHubStore
    @Environment(\.dismiss) private var dismiss
    @State private var title = ""
    @State private var description = ""
    @State private var hasPlanningDate = false
    @State private var planningDate = Date()
    @State private var saving = false
    @State private var error: String?

    var body: some View {
        NavigationStack {
            Form {
                Section("Сімейна справа") {
                    TextField("Що потрібно зробити?", text: $title, axis: .vertical)
                        .lineLimit(1...3)
                    TextField("Деталі (необов’язково)", text: $description, axis: .vertical)
                        .lineLimit(2...5)
                }
                Section("Планування") {
                    Toggle("Додати особисту дату", isOn: $hasPlanningDate)
                    if hasPlanningDate { DatePicker("Підготувати до", selection: $planningDate, displayedComponents: .date) }
                }
                Section {
                    Text("Це запис родини Orbit, а не вимога Schulmanager. Його можна буде завершити або відкрити знову.")
                        .font(.footnote).foregroundStyle(.secondary)
                }
            }
            .navigationTitle("Нова справа")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) { Button("Скасувати") { dismiss() } }
                ToolbarItem(placement: .confirmationAction) {
                    Button("Створити") { save() }.disabled(title.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty || saving)
                }
            }
            .overlay { if saving { ProgressView("Зберігаємо…") } }
            .alert("Справу не створено", isPresented: .constant(error != nil)) { Button("Гаразд") { error = nil } } message: { Text(error ?? "") }
        }
    }

    private func save() {
        saving = true
        let trimmedTitle = title.trimmingCharacters(in: .whitespacesAndNewlines)
        let trimmedDescription = description.trimmingCharacters(in: .whitespacesAndNewlines)
        let date: String?
        if hasPlanningDate {
            let formatter = DateFormatter()
            formatter.calendar = Calendar(identifier: .gregorian)
            formatter.locale = Locale(identifier: "en_US_POSIX")
            formatter.dateFormat = "yyyy-MM-dd"
            date = formatter.string(from: planningDate)
        } else {
            date = nil
        }
        Task {
            defer { saving = false }
            do { try await store.createFamilyTask(title: trimmedTitle, description: trimmedDescription, planningDate: date); dismiss() }
            catch { self.error = "Не вдалося зберегти сімейну справу. Перевірте з’єднання й повторіть." }
        }
    }
}

struct LiveSchoolTaskCalendarService: SchoolTaskCalendarService {
    func createEvent(_ request: SchoolTaskCalendarRequest) async throws -> SchoolTaskCalendarOutcome {
        if let target = request.targetId {
            let result = try await MainProductAPI.shared.createSchoolTaskCalendarEventToProvider(request, targetId: target)
            switch result.state {
            case "accepted": return SchoolTaskCalendarOutcome(created: true, duplicate: false, eventID: nil)
            case "already_requested": return SchoolTaskCalendarOutcome(created: false, duplicate: true, eventID: nil)
            default: return SchoolTaskCalendarOutcome(created: false, duplicate: false, eventID: nil, failure: OrbitProviderWriteCopy.text(result))
            }
        }
        let result = try await MainProductAPI.shared.createSchoolTaskCalendarEvent(request)
        return SchoolTaskCalendarOutcome(created: result.created, duplicate: result.duplicate ?? false, eventID: result.eventId)
    }
}

struct SchoolTaskCalendarSheet: View {
    let store: SchoolHubStore
    let task: SchoolHubTask
    @Environment(\.dismiss) private var dismiss
    @State private var model: SchoolTaskCalendarModel

    init(store: SchoolHubStore, task: SchoolHubTask) {
        self.store = store
        self.task = task
        _model = State(initialValue: SchoolTaskCalendarModel(
            itemID: task.sourceItemId, taskKey: task.sourceTaskKey, title: task.title, notes: task.action == task.title ? "" : (task.action ?? ""),
            knownDeadline: SchoolHubLogic.calendarPrefillDay(for: task), knownTime: SchoolHubLogic.calendarPrefillTime(for: task), knownEndTime: SchoolHubLogic.calendarPrefillEndTime(for: task), service: LiveSchoolTaskCalendarService()
        ))
    }

    var body: some View {
        NavigationStack {
            Form {
                if case .saved(_, let duplicate) = model.state {
                    Section {
                        Label(duplicate ? "Ця справа вже є в календарі Orbit." : "Додано до календаря Orbit.", systemImage: "checkmark.circle.fill")
                            .foregroundStyle(NovaTodayTokens.teal)
                    }
                } else {
                    Section("Подія") {
                        TextField("Назва", text: $model.title, axis: .vertical)
                    }
                    Section {
                        if model.knownDeadline == nil {
                            Toggle("Вибрати дату", isOn: $model.hasDate)
                        }
                        if model.hasDate {
                            DatePicker("Дата", selection: $model.date, displayedComponents: .date)
                                .environment(\.timeZone, SchoolHubLogic.schoolTimeZone)
                            Toggle("Вказати час", isOn: $model.hasTime)
                            if model.hasTime {
                                DatePicker("Час", selection: $model.time, displayedComponents: .hourAndMinute)
                                    .environment(\.timeZone, SchoolHubLogic.schoolTimeZone)
                                Toggle("Вказати завершення", isOn: $model.hasEndTime)
                                if model.hasEndTime {
                                    DatePicker("Завершення", selection: $model.endTime, displayedComponents: .hourAndMinute)
                                        .environment(\.timeZone, SchoolHubLogic.schoolTimeZone)
                                    if !model.endIsValid { Text("Завершення має бути пізніше початку.").font(.footnote).foregroundStyle(.red) }
                                }
                            }
                        }
                    } header: { Text("Коли") } footer: {
                        if model.knownDeadline != nil {
                            Text(model.hasTime ? "Дату й час взято зі шкільного джерела." : "Це крайній термін зі шкільного джерела. Час не вигадується — додайте його, якщо потрібно.")
                        } else {
                            Text("У справи немає терміну — поставлено сьогодні. Змініть дату, якщо потрібно.")
                        }
                    }
                    Section("Нотатки") {
                        TextField("Нотатки (необов’язково)", text: $model.notes, axis: .vertical).lineLimit(2...6)
                    }
                    CalendarChoiceSections(targetId: $model.targetId, invitees: $model.invitees)
                    Section("Джерело") {
                        Label("Лист або повідомлення Schulmanager", systemImage: "envelope")
                        Text(model.targetId == "orbit_local" ? "Подія з’явиться в календарі Orbit вашої родини." : "Подію буде додано в обраний календар iCloud.").font(.footnote).foregroundStyle(.secondary)
                    }
                    if case .failed(let message) = model.state {
                        Section { SchoolNotice(text: message, systemImage: "exclamationmark.triangle.fill") }
                    }
                }
            }
            .navigationTitle("До календаря")
            .navigationBarTitleDisplayMode(.inline)
            .environment(\.locale, Locale(identifier: "uk_UA"))
            .toolbar {
                ToolbarItem(placement: .cancellationAction) { Button(model.isSaved ? "Закрити" : "Скасувати") { dismiss() } }
                if !model.isSaved {
                    ToolbarItem(placement: .confirmationAction) {
                        if model.isSaving { ProgressView() } else {
                            Button("Додати") {
                                Task {
                                    await model.save()
                                    if case .saved(let eventID, _) = model.state { store.recordCalendarLink(taskID: task.id, eventID: eventID) }
                                }
                            }
                            .disabled(!model.canSave)
                        }
                    }
                }
            }
            .onChange(of: model.title) { model.dismissError() }
        }
        .presentationDetents([.large])
    }
}

// MARK: - Tasks

private struct SchoolTaskListView: View {
    let store: SchoolHubStore
    @State private var query = ""
    @State private var filter: SchoolTaskFilter = .open
    @State private var showCreate = false
    /// Exams (Контрольні) for this and the next week come from the same school-exam feed as the Exams page, so they sync and show moves the same way.
    @State private var examStore = SchoolHubV2Store()

    var body: some View {
        let today = SchoolHubLogic.dayKey(of: Date())
        let searched = searchedTasks
        let counts = SchoolHubLogic.taskCounts(searched)
        let sections = SchoolHubLogic.taskSections(searched, filter: filter, today: today, sourceDates: store.sourceDates, now: Date())
        List {
            Section {
                Routes05ContextHeader(section: "school", eyebrow: "ACTION CENTER / FAMILY", title: "Справи.\nПо черзі.", detail: "Стан Orbit-справ і джерел школи залишається розділеним.", accent: Routes05Tokens.orange)
            }
            Section {
                Picker("Показати", selection: $filter) {
                    ForEach(SchoolTaskFilter.allCases) { item in
                        Text("\(item.title) \(count(for: item, counts))").tag(item)
                    }
                }
                .pickerStyle(.segmented)
                .listRowBackground(Color.clear)
                .listRowInsets(EdgeInsets(top: 4, leading: 0, bottom: 4, trailing: 0))
            }
            Section {
                Text("Діагностика іспитів: стан \(examStore.phase), іспитів \(examStore.exams.count), запусків \(examStore.startCount), помилка \(examStore.examsFailure.map { "\($0)" } ?? "-"), текст \(examStore.errorText ?? "-")")
                    .font(.caption.monospaced())
                    .foregroundStyle(.secondary)
            }
            .listRowBackground(Color.clear)
            statusSection
            group("Прострочені", tasks: sections.overdue, overdue: true, today: today)
            weekGroup("Цей тиждень", tasks: sections.thisWeek, exams: examsIn(examWindowStart, nextWeekStart), today: today)
            weekGroup("Наступний тиждень", tasks: sections.nextWeek, exams: examsIn(nextWeekStart, examWindowEnd), today: today)
            weekGroup("Далі", tasks: sections.later, exams: examsFrom(examWindowEnd), today: today)
            if store.tasksPhase == .loaded && sections.visibleCount == 0 {
                emptyState
            }
        }
        .listSectionSpacing(.compact)
        .searchable(text: $query, prompt: "Шукати справи")
        .toolbar {
            ToolbarItem(placement: .topBarTrailing) {
                if store.actionCapability.canMutate {
                    Button { showCreate = true } label: { Image(systemName: "plus") }
                        .accessibilityLabel("Створити сімейну справу")
                }
            }
        }
        .sheet(isPresented: $showCreate) {
            SchoolFamilyTaskEditorView(store: store)
        }
        .task {
            // The store owns the load, so a redraw of this list does not cancel it (see SchoolHubV2Store.startLoad).
            examStore.startLoad()
            // The list can appear before the session is ready: a load then returns without data. Try once more shortly after.
            try? await Task.sleep(nanoseconds: 2_000_000_000)
            if examStore.exams.isEmpty { examStore.startLoad() }
        }
        .refreshable { await examStore.refreshFromProvider(); await examStore.load(); await store.load() }
    }

    private var examWindowStart: String { SchoolHubV2Store.currentWeekStart() }
    private var nextWeekStart: String { SchoolHubLogic.addDays(7, to: examWindowStart) ?? examWindowStart }
    private var examWindowEnd: String { SchoolHubLogic.addDays(14, to: examWindowStart) ?? examWindowStart }
    /// Exams are tasks in their week group: this week, next week, later (Далі). Ordered by date.
    private func examsIn(_ from: String, _ to: String) -> [OrbitSchoolHubV2Exam] {
        examStore.exams.filter { $0.dayKey >= from && $0.dayKey < to }.sorted { $0.dayKey < $1.dayKey }
    }
    private func examsFrom(_ from: String) -> [OrbitSchoolHubV2Exam] {
        examStore.exams.filter { $0.dayKey >= from }.sorted { $0.dayKey < $1.dayKey }
    }

    /// A week group of the task list: its tasks plus its exams, the exams in their own color.
    @ViewBuilder private func weekGroup(_ title: String, tasks: [SchoolHubTask], exams: [OrbitSchoolHubV2Exam], today: String) -> some View {
        if !tasks.isEmpty || !exams.isEmpty {
            Section {
                ForEach(exams) { exam in
                    NavigationLink { SchoolHubV2View(studentLabel: store.studentNames.first, initialSection: .exams).routes05ContextSurface() } label: {
                        upcomingExamLabel(exam)
                    }
                    .listRowBackground(Routes05Tokens.lilac.opacity(0.35))
                }
                ForEach(tasks) { SchoolTaskRow(store: store, task: $0, today: today) }
            } header: { SchoolSectionHeader(title: title, count: tasks.count + exams.count) }
        }
    }

    private func upcomingExamLabel(_ exam: OrbitSchoolHubV2Exam) -> some View {
        VStack(alignment: .leading, spacing: 4) {
            HStack {
                Text(exam.subjectNameUk ?? exam.subject).font(.body.weight(.bold))
                Spacer()
                if let type = exam.typeName, !type.isEmpty { Text(type).font(.caption.weight(.bold)) }
            }
            Text(SchoolHubFormat.long(exam.dayKey)).font(.caption).foregroundStyle(.secondary)
            if exam.isMovedOrRemoved { Text("Перенесено або скасовано").font(.caption.weight(.bold)).foregroundStyle(.orange) }
        }
    }

    private func count(for filter: SchoolTaskFilter, _ counts: SchoolTaskCounts) -> Int {
        switch filter {
        case .open: counts.open
        case .completed: counts.completed
        case .all: counts.all
        }
    }

    private var searchedTasks: [SchoolHubTask] {
        let trimmed = query.trimmingCharacters(in: .whitespacesAndNewlines)
        return trimmed.isEmpty ? store.hubTasks : SchoolHubLogic.searchTasks(store.hubTasks, query: trimmed)
    }

    @ViewBuilder private var statusSection: some View {
        if store.tasksPhase == .failed {
            Section {
                SchoolNotice(
                    text: store.tasksLoadedOnce ? "Не вдалося оновити список справ. Показано останні завантажені дані." : (store.itemsLoadedOnce ? "Список справ оновити не вдалося. Показано справи з уже завантажених листів — він може бути неповним." : "Не вдалося завантажити справи."),
                    systemImage: "exclamationmark.triangle.fill"
                )
                Button("Повторити") { Task { await store.load() } }.frame(minHeight: OrbitSpacing.minTarget)
            }
        } else if store.tasksPhase == .loading && !store.tasksLoadedOnce {
            Section { ProgressView().frame(maxWidth: .infinity) }
        } else if store.taskCoverageTruncated {
            Section { SchoolNotice(text: "Показано не всі справи: список обмежено. Уточніть пошук.", systemImage: "info.circle") }
        }
        if !store.actionCapability.canMutate && store.actionCapability != .unknown {
            Section {
                Label(store.actionCapability.message, systemImage: "lock.slash").font(.footnote).foregroundStyle(.secondary)
                Button("Перевірити знову") { Task { await store.refreshActionCapability() } }.frame(minHeight: OrbitSpacing.minTarget)
            } footer: { Text("Справи доступні лише для перегляду.") }
        }
    }

    private var emptyState: some View {
        let searching = !query.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
        let title = searching ? "Справ не знайдено" : (filter == .completed ? "Виконаних справ немає" : "Відкритих справ немає")
        return ContentUnavailableView(title, systemImage: searching ? "magnifyingglass" : "checklist", description: searching ? Text("Спробуйте інший запит або фільтр.") : nil)
    }

    @ViewBuilder private func group(_ title: String, tasks: [SchoolHubTask], overdue: Bool = false, today: String) -> some View {
        if !tasks.isEmpty {
            Section { ForEach(tasks) { SchoolTaskRow(store: store, task: $0, overdue: overdue, today: today) } } header: { SchoolSectionHeader(title: title, count: tasks.count) }
        }
    }

    @ViewBuilder private func disclosure(_ title: String, tasks: [SchoolHubTask], today: String) -> some View {
        if !tasks.isEmpty {
            Section {
                DisclosureGroup("\(title) (\(tasks.count))") {
                    ForEach(tasks) { SchoolTaskRow(store: store, task: $0, today: today) }
                }
                .font(.footnote)
                .frame(minHeight: OrbitSpacing.minTarget)
            }
        }
    }
}

// MARK: - Calendar

private struct SchoolWeekCalendarView: View {
    let store: SchoolHubStore
    @State private var selected = SchoolHubLogic.dayKey(of: Date())
    @State private var filter: SchoolEventFilter = .all

    var body: some View {
        let events = store.hubEvents
        let week = SchoolHubLogic.weekDays(containing: selected)
        let filtered = SchoolHubLogic.filter(events, by: filter)
        let dayEvents = SchoolHubLogic.events(filtered, on: selected)
        let counts = SchoolHubLogic.counts(events)
        let later = filtered.filter { event in
            guard SchoolHubLogic.isDayRelevant(event), let key = SchoolHubLogic.dayKey(for: event.startsAt, allDay: event.allDay) else { return false }
            return key > selected
        }.sorted { ($0.startsAt ?? "") < ($1.startsAt ?? "") }.prefix(3)
        List {
            Section {
                Routes05ContextHeader(section: "school", eyebrow: "SOURCE / SCHOOL CALENDAR", title: "Щодалі\nу школі?", detail: "Події джерела; додавання до сімейного календаря — лише через підтвердження.", accent: Routes05Tokens.yellow)
            }
            Section {
                weekHeader(week: week)
                weekStrip(week: week, events: filtered)
                filterChips(events: events)
                if (counts[.unclassified] ?? 0) > 0 {
                    SchoolNotice(text: "Без класифікації: \(counts[.unclassified] ?? 0) — показано у «Усі» та «Можливо», вони не вважаються нерелевантними.", systemImage: "circle.dashed")
                }
            }
            if store.calendarPhase == .failed {
                Section { SchoolNotice(text: store.calendarLoadedOnce ? "Не вдалося оновити календар — дані можуть бути застарілими." : "Не вдалося завантажити календар.", systemImage: "exclamationmark.triangle.fill"); Button("Повторити") { Task { await store.load() } }.frame(minHeight: OrbitSpacing.minTarget) }
            }
            Section {
                if dayEvents.isEmpty {
                    SchoolNotice(text: store.calendarPhase == .loaded ? "У завантаженому календарі на цей день подій немає (фільтр: \(filter.title))." : "Календар недоступний або ще завантажується.", systemImage: "calendar")
                }
                ForEach(dayEvents) { event in
                    if let source = store.calendarEvent(uid: event.uid) { NavigationLink { SchoolEventDetailView(event: source) } label: { SchoolEventRow(event: event) } }
                }
            } header: { SchoolSectionHeader(title: SchoolHubFormat.long(selected), count: dayEvents.count) }
            if !later.isEmpty {
                Section {
                    ForEach(Array(later)) { event in
                        if let source = store.calendarEvent(uid: event.uid) { NavigationLink { SchoolEventDetailView(event: source) } label: { SchoolEventRow(event: event, showDay: true) } }
                    }
                } header: { SchoolSectionHeader(title: "Далі") }
            }
            let undated = SchoolHubLogic.undatedEvents(filtered)
            if !undated.isEmpty {
                Section { ForEach(undated) { event in if let source = store.calendarEvent(uid: event.uid) { NavigationLink { SchoolEventDetailView(event: source) } label: { SchoolEventRow(event: event) } } } } header: { SchoolSectionHeader(title: "Без дати", count: undated.count) }
            }
        }
        .listSectionSpacing(.compact)
        .refreshable { await store.load() }
    }

    private func weekHeader(week: [String]) -> some View {
        HStack {
            stepButton("chevron.left", label: "Попередній тиждень", days: -7)
            Spacer()
            Text("\(SchoolHubFormat.shortDay(week.first ?? selected)) — \(SchoolHubFormat.shortDay(week.last ?? selected)) · тиждень").font(.footnote.weight(.semibold))
            Spacer()
            stepButton("chevron.right", label: "Наступний тиждень", days: 7)
        }
        .buttonStyle(.plain)
    }

    private func weekStrip(week: [String], events: [SchoolHubEvent]) -> some View {
        HStack(spacing: 4) {
            ForEach(week, id: \.self) { day in
                let dayList = SchoolHubLogic.events(events, on: day)
                let count = dayList.count
                let isSelected = day == selected
                Button { withAnimation(.easeOut(duration: 0.15)) { selected = day } } label: {
                    VStack(spacing: 3) {
                        Text(SchoolHubFormat.weekdayShort(day)).font(.caption2.weight(.medium))
                        Text(SchoolHubFormat.dayNumber(day)).font(.callout.weight(.semibold))
                        HStack(spacing: 2) {
                            ForEach(0..<min(3, count), id: \.self) { _ in Circle().fill(isSelected ? Color.white : Color.accentColor).frame(width: 4, height: 4) }
                        }.frame(height: 4)
                    }
                    .frame(maxWidth: .infinity, minHeight: 62)
                    .foregroundStyle(isSelected ? Color.white : Color.primary)
                    .background(isSelected ? Color.accentColor : Color.secondary.opacity(0.08), in: RoundedRectangle(cornerRadius: 12))
                }
                .buttonStyle(.plain)
                .accessibilityLabel("\(SchoolHubFormat.long(day)), подій: \(count)")
                .accessibilityAddTraits(isSelected ? .isSelected : [])
            }
        }
        .sensoryFeedback(.selection, trigger: selected)
    }

    private func filterChips(events: [SchoolHubEvent]) -> some View {
        ScrollView(.horizontal, showsIndicators: false) {
            HStack(spacing: 8) {
                ForEach(SchoolEventFilter.allCases) { item in
                    let isSelected = item == filter
                    Button { withAnimation(.easeOut(duration: 0.15)) { filter = item } } label: {
                        Text("\(item.title) · \(SchoolHubLogic.filter(events, by: item).count)")
                            .font(.footnote.weight(.semibold))
                            .padding(.horizontal, 12).frame(minHeight: 34)
                            .foregroundStyle(isSelected ? Color.accentColor : Color.secondary)
                            .background(isSelected ? Color.accentColor.opacity(0.14) : Color.secondary.opacity(0.10), in: Capsule())
                    }
                    .buttonStyle(.plain)
                    .accessibilityAddTraits(isSelected ? .isSelected : [])
                }
            }
        }
    }

    private func stepButton(_ icon: String, label: String, days: Int) -> some View {
        Button { withAnimation(.easeOut(duration: 0.15)) { selected = SchoolHubLogic.addDays(days, to: selected) ?? selected } } label: {
            Image(systemName: icon).frame(width: 36, height: OrbitSpacing.minTarget)
        }
        .buttonStyle(.plain).foregroundStyle(Color.accentColor).accessibilityLabel(label)
    }
}

struct SchoolEventDetailView: View {
    let event: OrbitSchulmanagerCalendarEvent
    @State private var message: String?
    @State private var pending = false

    var body: some View {
        let hub = SchoolHubEvent(uid: event.uid, title: event.title, description: event.description, location: event.location, startsAt: event.startsAt, endsAt: event.endsAt, allDay: event.allDay, relevanceClass: event.relevanceClass, audienceClass: event.audienceClass, relevanceReason: event.relevanceReason)
        let relevance = SchoolHubLogic.relevance(of: hub)
        List {
            Section {
                Text(event.title).font(.title3.weight(.semibold)).fixedSize(horizontal: false, vertical: true).textSelection(.enabled)
                Text(event.allDay ? OrbitSchoolCivilDate.inclusiveRange(start: event.startsAt, end: event.endsAt) : [SchoolHubLogic.dayKey(for: event.startsAt, allDay: false).map(SchoolHubFormat.long), SchoolHubFormat.time(hub)].compactMap { $0 }.joined(separator: ", "))
                if !event.location.isEmpty { Label(event.location, systemImage: "mappin.and.ellipse") }
            }
            Section("Релевантність") {
                SchoolRelevanceMarker(relevance: relevance)
                SchoolEvidenceBadge(evidence: SchoolHubLogic.evidence(forEvent: hub))
                if let reason = event.relevanceReason, !reason.isEmpty { Text(reason).font(.subheadline).foregroundStyle(.secondary) }
                if relevance == .unclassified || relevance == .uncertain { Text("Orbit не визначив, чи це стосується вас. Перевірте опис події.").font(.footnote).foregroundStyle(.orange) }
            }
            if !event.description.isEmpty { Section("Опис у джерелі") { Text(event.description).textSelection(.enabled) } }
            Section("Джерело") {
                LabeledContent("Система", value: "Schulmanager (лише читання)")
                LabeledContent("UID", value: event.uid)
            }
            Section {
                Button("Додати до календаря…") { Task { await propose() } }.frame(minHeight: OrbitSpacing.minTarget)
            } footer: { Text("Оберіть календар (Orbit або iCloud) і, за потреби, кого запросити.") }
        }
        .navigationTitle("Подія")
        .navigationBarTitleDisplayMode(.inline)
        .novaDockAwareScrollContent()
        .alert("Календар школи", isPresented: Binding(get: { message != nil }, set: { if !$0 { message = nil } })) { Button("Гаразд") { message = nil } } message: { Text(message ?? "") }
        .sheet(isPresented: $pending) {
            SchoolCalendarChoiceSheet(schulmanagerEvent: event) { message = $0 }
        }
    }

    private func propose() async {
        do {
            let preview = try await MainProductAPI.shared.addSchoolCalendarEvent(uid: event.uid, confirm: false)
            if preview.duplicate == true { message = "Цю подію вже додано." } else if preview.requiresConfirmation == true { pending = true } else { message = "Не вдалося підготувати додавання події." }
        } catch { message = "Не вдалося підготувати додавання події." }
    }
}

// MARK: - School Life Manager views

private struct SchoolTimelineView: View {
    let store: SchoolHubStore
    @State private var horizon = 14

    private var today: String { SchoolHubLogic.dayKey(of: Date()) }
    private var through: String { SchoolHubLogic.addDays(horizon, to: today) ?? today }
    private var entries: [SchoolTimelineEntry] {
        SchoolHubLogic.timeline(letters: store.letters, tasks: store.hubTasks, events: store.hubEvents, from: today, through: through)
    }

    var body: some View {
        List {
            Section {
                Routes05ContextHeader(section: "discovery", eyebrow: "SCHOOL / TIMELINE", title: "Усе\nпо порядку.", accent: Routes05Tokens.yellow)
            }
            Section {
                SchoolNotice(text: "Хронологія об’єднує лише завантажені записи. Кожен рядок зберігає посилання на своє джерело.", systemImage: "link")
            }
            Picker("Період", selection: $horizon) {
                Text("14 днів").tag(14)
                Text("30 днів").tag(30)
                Text("90 днів").tag(90)
            }
            .pickerStyle(.segmented)
            if entries.isEmpty {
                ContentUnavailableView("Хронологія порожня", systemImage: "list.bullet.indent", description: Text("Немає датованих шкільних записів у вибраному періоді."))
            } else {
                ForEach(Dictionary(grouping: entries, by: \.day).keys.sorted(), id: \.self) { day in
                    Section(SchoolHubFormat.long(day)) {
                        ForEach(Dictionary(grouping: entries, by: \.day)[day] ?? []) { entry in
                            timelineLink(entry)
                        }
                    }
                }
            }
            let undated = store.hubTasks.filter { SchoolHubLogic.dayKey(for: $0.dueAt, allDay: $0.allDay) == nil }
            if !undated.isEmpty {
                Section("Без підтвердженої дати") {
                    Text("Ці справи залишаються видимими, але Orbit не призначає їм дату самостійно.")
                        .font(.footnote).foregroundStyle(.secondary)
                    ForEach(undated) { task in
                        NavigationLink { SchoolTaskDetailView(store: store, task: task) } label: {
                            Label(task.title, systemImage: "calendar.badge.questionmark")
                        }
                    }
                }
            }
        }
        .refreshable { await store.load() }
        .navigationTitle("")
        .navigationBarTitleDisplayMode(.inline)
    }

    @ViewBuilder private func timelineLink(_ entry: SchoolTimelineEntry) -> some View {
        switch entry.kind {
        case .letter:
            if let id = entry.sourceItemId, let item = store.item(id: id) {
                NavigationLink { SchoolDetailView(item: item, store: store) } label: { timelineRow(entry) }
            } else if let id = entry.sourceItemId {
                NavigationLink { SchoolDetailLoaderView(itemID: id) } label: { timelineRow(entry) }
            }
        case .task:
            if let task = store.hubTasks.first(where: { $0.id == String(entry.id.dropFirst(5)) }) {
                NavigationLink { SchoolTaskDetailView(store: store, task: task) } label: { timelineRow(entry) }
            } else { timelineRow(entry) }
        case .event:
            if let uid = entry.eventUID, let event = store.calendarEvent(uid: uid) {
                NavigationLink { SchoolEventDetailView(event: event) } label: { timelineRow(entry) }
            } else { timelineRow(entry) }
        }
    }

    private func timelineRow(_ entry: SchoolTimelineEntry) -> some View {
        HStack(alignment: .top, spacing: 10) {
            Image(systemName: entry.kind.systemImage).foregroundStyle(entry.kind == .task ? NovaTodayTokens.coral : (entry.kind == .event ? NovaTodayTokens.indigo : NovaTodayTokens.teal)).frame(width: 22)
            VStack(alignment: .leading, spacing: 3) {
                Text(entry.title).font(.subheadline.weight(.semibold)).lineLimit(2)
                Text(entry.detail).font(.caption).foregroundStyle(.secondary).lineLimit(2)
            }
        }
        .frame(minHeight: OrbitSpacing.minTarget, alignment: .leading)
    }
}

private struct SchoolUnifiedSearchView: View {
    let store: SchoolHubStore
    @State private var query = ""
    @State private var kind: SearchKind = .all

    private enum SearchKind: String, CaseIterable, Identifiable {
        case all, letters, tasks, events
        var id: String { rawValue }
        var title: String {
            switch self { case .all: "Усе"; case .letters: "Листи"; case .tasks: "Справи"; case .events: "Події" }
        }
    }

    private var letters: [SchoolHubLetter] { kind == .tasks || kind == .events ? [] : SchoolHubLogic.searchLetters(store.letters, query: query) }
    private var tasks: [SchoolHubTask] { kind == .letters || kind == .events ? [] : SchoolHubLogic.searchTasks(store.hubTasks, query: query) }
    private var events: [SchoolHubEvent] { kind == .letters || kind == .tasks ? [] : SchoolHubLogic.searchEvents(store.hubEvents, query: query) }

    var body: some View {
        List {
            Section {
                Routes05ContextHeader(section: "school", eyebrow: "SEARCH / VERIFIED SOURCES", title: "Знайти.\nШвидко.", detail: "Пошук лише серед авторизованих завантажених джерел.", accent: Routes05Tokens.lilac)
            }
            Section { SchoolNotice(text: SchoolHubLogic.searchScopeNote + ". Пошук не заявляє повну історію, якщо сервер не повернув її в завантаженому вікні.", systemImage: "magnifyingglass") }
            Picker("Тип", selection: $kind) { ForEach(SearchKind.allCases) { Text($0.title).tag($0) } }.pickerStyle(.segmented)
            if query.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                ContentUnavailableView("Пошук школи", systemImage: "magnifyingglass", description: Text("Знайдіть лист, справу або подію серед авторизованих даних."))
            } else if letters.isEmpty && tasks.isEmpty && events.isEmpty {
                ContentUnavailableView.search(text: query)
            } else {
                if !letters.isEmpty {
                    Section("Листи й повідомлення · \(letters.count)") {
                        ForEach(letters) { letter in
                            if let item = store.item(id: letter.id) { NavigationLink { SchoolDetailView(item: item, store: store) } label: { searchLetterRow(letter) } }
                        }
                    }
                }
                if !tasks.isEmpty {
                    Section("Справи · \(tasks.count)") {
                        ForEach(tasks) { task in NavigationLink { SchoolTaskDetailView(store: store, task: task) } label: { searchTaskRow(task) } }
                    }
                }
                if !events.isEmpty {
                    Section("Події · \(events.count)") {
                        ForEach(events) { event in
                            if let source = store.calendarEvent(uid: event.uid) { NavigationLink { SchoolEventDetailView(event: source) } label: { SchoolEventRow(event: event, showDay: true) } }
                        }
                    }
                }
            }
        }
        .refreshable { await store.load() }
        .navigationTitle("")
        .navigationBarTitleDisplayMode(.inline)
        .searchable(text: $query, prompt: "Листи, справи, події")
    }

    private func searchLetterRow(_ letter: SchoolHubLetter) -> some View {
        VStack(alignment: .leading, spacing: 3) {
            Text(letter.title.isEmpty ? (letter.type == "letter" ? "Лист" : "Повідомлення") : letter.title).font(.subheadline.weight(.semibold)).lineLimit(2)
            Text([letter.sender.isEmpty ? nil : letter.sender, letter.date?.formatted(date: .abbreviated, time: .omitted)].compactMap { $0 }.joined(separator: " · ")).font(.caption).foregroundStyle(.secondary)
        }.frame(minHeight: OrbitSpacing.minTarget, alignment: .leading)
    }

    private func searchTaskRow(_ task: SchoolHubTask) -> some View {
        HStack(spacing: 10) {
            Image(systemName: "checklist").foregroundStyle(NovaTodayTokens.coral)
            VStack(alignment: .leading, spacing: 2) {
                Text(task.title).font(.subheadline.weight(.semibold)).lineLimit(2)
                Text(task.dueAt.flatMap { SchoolHubLogic.dayKey(for: $0, allDay: task.allDay).map(SchoolHubFormat.shortDay) } ?? "Без підтвердженої дати").font(.caption).foregroundStyle(.secondary)
            }
        }.frame(minHeight: OrbitSpacing.minTarget, alignment: .leading)
    }
}

// MARK: - Search

private struct SchoolSearchResultsView: View {
    let store: SchoolHubStore
    let query: String
    var body: some View {
        let letters = SchoolHubLogic.searchLetters(store.letters, query: query)
        let events = SchoolHubLogic.searchEvents(store.hubEvents, query: query)
        let tasks = SchoolHubLogic.searchTasks(store.hubTasks, query: query)
        List {
            Section { SchoolNotice(text: SchoolHubLogic.searchScopeNote + ". Це не пошук по всій школі.", systemImage: "magnifyingglass") }
            if letters.isEmpty && events.isEmpty && tasks.isEmpty {
                ContentUnavailableView.search(text: query)
            }
            if !letters.isEmpty {
                Section { ForEach(letters) { letter in if let item = store.item(id: letter.id) { NavigationLink { SchoolDetailView(item: item, store: store) } label: { VStack(alignment: .leading, spacing: 3) { Text(letter.title.isEmpty ? (letter.type == "letter" ? "Лист" : "Повідомлення") : letter.title).font(.headline).lineLimit(2); Text(letter.translation ?? letter.originalText).font(.subheadline).foregroundStyle(.secondary).lineLimit(2) }.frame(minHeight: OrbitSpacing.minTarget, alignment: .leading) } } } } header: { SchoolSectionHeader(title: "Листи", systemImage: "envelope", count: letters.count) }
            }
            if !events.isEmpty {
                Section { ForEach(events) { event in if let source = store.calendarEvent(uid: event.uid) { NavigationLink { SchoolEventDetailView(event: source) } label: { SchoolEventRow(event: event, showDay: true) } } } } header: { SchoolSectionHeader(title: "Події", systemImage: "calendar", count: events.count) }
            }
            if !tasks.isEmpty {
                Section { ForEach(tasks) { SchoolTaskRow(store: store, task: $0) } } header: { SchoolSectionHeader(title: "Справи", systemImage: "checklist", count: tasks.count) }
            }
        }
        .refreshable { await store.load() }
    }
}

// MARK: - ROUTES 05 pixel-fidelity school surfaces

/// Production presentation for the ROUTES 05 task route.  The store, API,
/// confirmation semantics and detail destinations remain the existing ones.
private struct Routes05SchoolTasksProductionView: View {
    let store: SchoolHubStore
    @Environment(\.dismiss) private var dismiss
    @State private var filter: Routes05TaskFilter = Routes05TaskFilter.defaultFilter
    @State private var query = ""
    @State private var showSearch = false
    @State private var showCreate = false
    @State private var calendarTask: SchoolHubTask?
    @State private var pendingTask: SchoolHubTask?
    @State private var error: String?
    @State private var laterOpenExpanded = true
    @State private var laterCompletedExpanded = false
    /// Контрольні (this and next week) come from the same exam feed as the Exams page; the store owns the load.
    @State private var examStore = SchoolHubV2Store()

    private var tasks: [SchoolHubTask] {
        let q = query.trimmingCharacters(in: .whitespacesAndNewlines)
        let source = q.isEmpty ? store.hubTasks : SchoolHubLogic.searchTasks(store.hubTasks, query: q)
        return source.filter { task in
            switch filter {
            case .all: true
            case .open: !SchoolHubLogic.isCompleted(task)
            case .completed: SchoolHubLogic.isCompleted(task)
            }
        }
    }

    private var counts: SchoolTaskCounts { SchoolHubLogic.taskCounts(store.hubTasks) }
    private var today: String { SchoolHubLogic.dayKey(of: Date()) }
    private var openTaskCount: Int { store.openHubTasks.count }

    var body: some View {
        VStack(spacing: 0) {
            Routes05Mast(section: "school", backAction: { dismiss() }, backLabel: "Назад до школи")
            ScrollView {
                VStack(alignment: .leading, spacing: 0) {
                    intro
                    hero
                    filters
                    stateNotice
                    gymnasiumEventsStrip
                    if store.tasksPhase == .loading && !store.tasksLoadedOnce {
                        ProgressView("Завантаження справ…").frame(maxWidth: .infinity, minHeight: 120)
                    } else if tasks.isEmpty && examsThisAndNext.isEmpty {
                        ContentUnavailableView(query.isEmpty ? "Справ не знайдено" : "Нічого не знайдено", systemImage: "checklist", description: Text("Оберіть інший фільтр або оновіть дані."))
                            .padding(.vertical, 24)
                    } else {
                        // Four groups, ascending by the authoritative backend effective date (shared, tested logic).
                        let sections = SchoolHubLogic.taskSections(tasks, filter: .all, today: today, sourceDates: store.sourceDates, now: Date())
                        taskGroupView("Прострочені", tasks: sections.overdue)
                        taskGroupView("Цей тиждень", tasks: sections.thisWeek, completedCount: sections.thisWeek.filter(SchoolHubLogic.isCompleted).count, exams: examsInThisWeek)
                        taskGroupView("Наступний тиждень", tasks: sections.nextWeek, completedCount: sections.nextWeek.filter(SchoolHubLogic.isCompleted).count, exams: examsInNextWeek)
                        laterTaskGroup(openTasks: sections.laterOpen, completedTasks: sections.laterCompleted)
                    }
                    Text("Статус справ і дані зі шкільних джерел відображаються окремо. Зміни виконуються лише після перевірки прав та підтвердження.")
                        .font(.footnote).foregroundStyle(Routes05Tokens.secondary)
                        .padding(.horizontal, 16).padding(.top, 16).padding(.bottom, 30)
                }
            }
            .refreshable { await store.load(); await examStore.load() }
            .task {
                examStore.startLoad()
                // The screen can appear before the session is ready: a load then returns without data. Try once more shortly after.
                try? await Task.sleep(nanoseconds: 2_000_000_000)
                if examStore.exams.isEmpty { examStore.startLoad() }
            }
        }
        .foregroundStyle(Routes05Tokens.ink)
        .background(Routes05Tokens.canvas.ignoresSafeArea())
        .toolbar(.hidden, for: .navigationBar)
        .sheet(isPresented: $showCreate) { SchoolFamilyTaskEditorView(store: store) }
        .sheet(item: $calendarTask) { SchoolTaskCalendarSheet(store: store, task: $0) }
        .confirmationDialog(pendingTask.map { $0.status == "completed" ? "Повернути справу у відкриті?" : "Позначити справу виконаною?" } ?? "Змінити стан справи?", isPresented: Binding(get: { pendingTask != nil }, set: { if !$0 { pendingTask = nil } }), titleVisibility: .visible) {
            if let task = pendingTask {
                Button(task.status == "completed" ? "Повернути у відкриті" : "Позначити виконаною") { confirm(task) }
            }
            Button("Скасувати", role: .cancel) { pendingTask = nil }
        } message: { Text(pendingTask?.title ?? "") }
        .alert("Стан справи", isPresented: Binding(get: { error != nil }, set: { if !$0 { error = nil } })) {
            Button("Гаразд") { error = nil }
        } message: { Text(error ?? "") }
    }

    /// Gymnasium calendar events that are definitely for us (DIRECT/GRADE/SCHOOLWIDE), next 14 days, read-only.
    @ViewBuilder private var gymnasiumEventsStrip: some View {
        let horizon = SchoolHubLogic.addDays(14, to: today) ?? today
        let upcoming = store.hubEvents.filter { event in
            guard SchoolHubLogic.relevance(of: event) == .ours, let key = SchoolHubLogic.dayKey(for: event.startsAt, allDay: event.allDay) else { return false }
            return key >= today && key <= horizon
        }.sorted { ($0.startsAt ?? "") < ($1.startsAt ?? "") }
        if query.isEmpty, filter != .completed, !upcoming.isEmpty {
            VStack(alignment: .leading, spacing: 6) {
                Text("ПОДІЇ ГІМНАЗІЇ ДЛЯ НАС · 14 ДНІВ").font(.system(size: 10, weight: .black, design: .monospaced)).tracking(1.4)
                ForEach(Array(upcoming.prefix(6))) { event in
                    HStack(alignment: .firstTextBaseline, spacing: 8) {
                        Text(SchoolHubLogic.dayKey(for: event.startsAt, allDay: event.allDay).map(SchoolHubFormat.shortDay) ?? "—").font(.caption.weight(.semibold)).frame(width: 74, alignment: .leading)
                        Text(event.title).font(.callout).fixedSize(horizontal: false, vertical: true)
                        Spacer(minLength: 0)
                    }
                    .accessibilityElement(children: .combine)
                }
                if upcoming.count > 6 { Text("Ще \(upcoming.count - 6) — у календарі школи.").font(.caption).foregroundStyle(Routes05Tokens.secondary) }
            }
            .padding(14)
            .background(Routes05Tokens.surface)
            .overlay(RoundedRectangle(cornerRadius: 4).stroke(Routes05Tokens.rule, lineWidth: 1))
            .padding(.horizontal, 16).padding(.bottom, 12)
        }
    }

    private var intro: some View {
        HStack(spacing: 8) {
            Text("ЦЕНТР ДІЙ / РОДИНА")
                .font(.system(size: 10, weight: .black, design: .monospaced))
                .tracking(1.8)
            Spacer(minLength: 4)
            Button {
                showSearch.toggle()
                if !showSearch { query = "" }
            } label: {
                Image(systemName: showSearch ? "xmark" : "magnifyingglass")
                    .frame(width: 44, height: 44)
            }
            .accessibilityLabel(showSearch ? "Закрити пошук" : "Шукати справи")
            if store.actionCapability.canMutate {
                Button { showCreate = true } label: {
                    Image(systemName: "plus").frame(width: 44, height: 44)
                }
                .accessibilityLabel("Створити сімейну справу")
            }
        }
        .padding(.horizontal, 16)
        .padding(.top, 6)
        .padding(.bottom, 10)
        .overlay(alignment: .bottom) { Rectangle().fill(Routes05Tokens.ink).frame(height: 1.5) }
    }

    private var hero: some View {
        HStack(alignment: .center, spacing: 12) {
            Routes05HeadingText("Справи.\nПо черзі.", tracking: -2)
            Spacer()
            Text(String(format: "%02d", openTaskCount)).font(.system(size: 24, weight: .black, design: .rounded)).foregroundStyle(Routes05Tokens.accentInk).frame(width: Routes05HeroBadgeMetrics.diameter, height: Routes05HeroBadgeMetrics.diameter).background(Routes05Tokens.orange, in: Circle()).overlay(Circle().stroke(Routes05Tokens.darkSurfaceInk, lineWidth: 2)).accessibilityLabel("Відкритих справ: \(openTaskCount)")
        }.padding(.horizontal, 16).padding(.top, 20).padding(.bottom, 15)
    }

    private var filters: some View {
        ScrollView(.horizontal, showsIndicators: false) { HStack(spacing: 8) { ForEach(Routes05TaskFilter.allCases) { item in
            let selected = item == filter
            Button { filter = item; if item == .completed { laterCompletedExpanded = true } } label: { Text("\(item.title) \(item.count(counts))").font(.system(.subheadline, design: .rounded).weight(.bold)).foregroundStyle(selected ? Routes05Tokens.accentInk : Routes05Tokens.ink).padding(.horizontal, 15).frame(minHeight: 42).background(selected ? Routes05Tokens.yellow : Routes05Tokens.surface, in: Capsule()).overlay(Capsule().stroke(Routes05Tokens.rule, lineWidth: selected ? 1 : 1)) }.buttonStyle(.plain).accessibilityAddTraits(selected ? .isSelected : [])
        } }.padding(.horizontal, 16) }.padding(.bottom, 16)
    }

    @ViewBuilder private var stateNotice: some View {
        if showSearch { TextField("Пошук справ", text: $query).textFieldStyle(.roundedBorder).padding(.horizontal, 16).padding(.bottom, 10) }
        if store.tasksPhase == .failed { Label(store.tasksLoadedOnce ? "Не вдалося оновити список; показано останні дані." : "Не вдалося завантажити справи.", systemImage: "exclamationmark.triangle").font(.footnote).foregroundStyle(Routes05Tokens.secondary).padding(.horizontal, 16).padding(.bottom, 8) }
        if store.taskCoverageTruncated { Label("Показано не всі справи: список обмежено.", systemImage: "info.circle").font(.footnote).foregroundStyle(Routes05Tokens.secondary).padding(.horizontal, 16).padding(.bottom, 8) }
        if !store.actionCapability.canMutate && store.actionCapability != .unknown { Label(store.actionCapability.message, systemImage: "lock").font(.footnote).foregroundStyle(Routes05Tokens.secondary).padding(.horizontal, 16).padding(.bottom, 8) }
    }

    private var examWeekStart: String { SchoolHubV2Store.currentWeekStart() }
    private var examNextWeekStart: String { SchoolHubLogic.addDays(7, to: examWeekStart) ?? examWeekStart }
    private var examWindowEnd: String { SchoolHubLogic.addDays(14, to: examWeekStart) ?? examWeekStart }
    private var examsInThisWeek: [OrbitSchoolHubV2Exam] {
        examStore.exams.filter { $0.dayKey >= examWeekStart && $0.dayKey < examNextWeekStart }.sorted { $0.dayKey < $1.dayKey }
    }
    private var examsInNextWeek: [OrbitSchoolHubV2Exam] {
        examStore.exams.filter { $0.dayKey >= examNextWeekStart && $0.dayKey < examWindowEnd }.sorted { $0.dayKey < $1.dayKey }
    }
    private var examsThisAndNext: [OrbitSchoolHubV2Exam] { examsInThisWeek + examsInNextWeek }

    /// An exam row in a week group: the exam's own color, opens the Exams page.
    @ViewBuilder private func examRow(_ exam: OrbitSchoolHubV2Exam) -> some View {
        NavigationLink { SchoolHubV2View(studentLabel: store.studentNames.first, initialSection: .exams).routes05ContextSurface() } label: {
            VStack(alignment: .leading, spacing: 4) {
                HStack {
                    Text(exam.subjectNameUk ?? exam.subject).font(.body.weight(.bold))
                    Spacer()
                    if let type = exam.typeName, !type.isEmpty { Text(type).font(.caption.weight(.bold)) }
                }
                Text(SchoolHubFormat.long(exam.dayKey)).font(.caption).foregroundStyle(Routes05Tokens.secondary)
                if exam.isMovedOrRemoved { Text("Перенесено або скасовано").font(.caption.weight(.bold)).foregroundStyle(.orange) }
            }
            .padding(.vertical, 10).padding(.horizontal, 8)
            .frame(maxWidth: .infinity, alignment: .leading)
            .background(Routes05Tokens.lilac.opacity(0.35), in: RoundedRectangle(cornerRadius: 10))
        }
        .buttonStyle(.plain)
        Rectangle().fill(Routes05Tokens.rule).frame(height: 1)
    }

    @ViewBuilder private func taskGroupView(_ title: String, tasks: [SchoolHubTask], completedCount: Int? = nil, exams: [OrbitSchoolHubV2Exam] = []) -> some View {
        if !tasks.isEmpty {
            weekGroupContent(title, tasks: tasks, completedCount: completedCount, exams: exams)
        } else if !exams.isEmpty {
            weekGroupContent(title, tasks: tasks, completedCount: completedCount, exams: exams)
        }
    }

    /// A week group: its exams (own color) first, then its tasks.
    private func weekGroupContent(_ title: String, tasks: [SchoolHubTask], completedCount: Int?, exams: [OrbitSchoolHubV2Exam]) -> some View {
        VStack(alignment: .leading, spacing: 0) {
            HStack(alignment: .firstTextBaseline) {
                Text(title).font(.system(.title3, design: .rounded).weight(.black))
                Spacer(minLength: 8)
                if let completedCount {
                    Text("\(completedCount)/\(tasks.count)")
                        .font(.caption.weight(.semibold).monospacedDigit())
                        .foregroundStyle(Routes05Tokens.secondary)
                        .accessibilityLabel("Виконано \(completedCount) із \(tasks.count) справ")
                }
            }.padding(.bottom, 9)
            ForEach(exams) { examRow($0) }
            ForEach(tasks) { task in
                Routes05TaskRow(task: task, store: store, onStatus: { pendingTask = task }, onCalendar: { calendarTask = task })
                Rectangle().fill(Routes05Tokens.rule).frame(height: 1)
            }
        }.padding(.horizontal, 16).padding(.top, 16)
    }

    @ViewBuilder private func laterTaskGroup(openTasks: [SchoolHubTask], completedTasks: [SchoolHubTask]) -> some View {
        if !openTasks.isEmpty || !completedTasks.isEmpty {
            VStack(alignment: .leading, spacing: 0) {
                Text("Далі").font(.system(.title3, design: .rounded).weight(.black)).padding(.bottom, 9)
                laterSubgroup("Невиконані", tasks: openTasks, expanded: $laterOpenExpanded)
                laterSubgroup("Виконані", tasks: completedTasks, expanded: $laterCompletedExpanded)
            }.padding(.horizontal, 16).padding(.top, 16)
        }
    }

    private func laterSubgroup(_ title: String, tasks: [SchoolHubTask], expanded: Binding<Bool>) -> some View {
        VStack(alignment: .leading, spacing: 0) {
            Button { expanded.wrappedValue.toggle() } label: {
                HStack(spacing: 9) {
                    Image(systemName: expanded.wrappedValue ? "chevron.down" : "chevron.right")
                        .font(.caption.weight(.bold)).accessibilityHidden(true)
                    Text(title).font(.headline.weight(.bold))
                    Text("\(tasks.count)").font(.caption.weight(.semibold).monospacedDigit()).foregroundStyle(Routes05Tokens.secondary)
                    Spacer(minLength: 0)
                }
                .foregroundStyle(Routes05Tokens.ink)
                .frame(maxWidth: .infinity, minHeight: 44, alignment: .leading)
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .accessibilityLabel("\(title), \(tasks.count) справ, \(expanded.wrappedValue ? "розгорнуто" : "згорнуто")")
            .accessibilityHint("Подвійно торкніться, щоб \(expanded.wrappedValue ? "згорнути" : "розгорнути") список")

            if expanded.wrappedValue {
                ForEach(tasks) { task in
                    Routes05TaskRow(task: task, store: store, onStatus: { pendingTask = task }, onCalendar: { calendarTask = task })
                    Rectangle().fill(Routes05Tokens.rule).frame(height: 1)
                }
            }
        }
    }

    private func confirm(_ task: SchoolHubTask) {
        pendingTask = nil
        let completed = task.status != "completed"
        Task {
            do {
                try await store.setTaskStatus(task, completed: completed)
                if completed { laterCompletedExpanded = true }
            } catch { self.error = "Не вдалося зберегти стан справи. Перевірте з’єднання й повторіть." }
        }
    }
}


struct Routes05TaskRow: View {
    let task: SchoolHubTask
    let store: SchoolHubStore
    let onStatus: () -> Void
    let onCalendar: () -> Void
    /// Same colour language as the task detail row: overdue = red, date taken from the letter = orange, the rest secondary.
    private var dueLine: Text {
        let meta = SchoolHubLogic.dueMeta(task, today: SchoolHubLogic.dayKey(of: Date()), sourceDates: store.sourceDates)
        var line = Text("")
        var first = true
        func add(_ text: String, _ color: Color, strong: Bool = false) {
            let piece = Text(first ? text : " · " + text).foregroundColor(color)
            line = line + (strong ? piece.fontWeight(.semibold) : piece)
            first = false
        }
        if let day = meta.day { add(SchoolHubFormat.shortDay(day), meta.overdue ? .red : (meta.fromLetter ? Routes05Tokens.orange : Routes05Tokens.secondary), strong: meta.overdue || meta.fromLetter) }
        if meta.fromLetter { add("дата листа", Routes05Tokens.orange, strong: true) }
        if meta.overdue { add("Прострочено", .red, strong: true) }
        let label = task.provenanceLabel
        if !label.isEmpty { add(label, Routes05Tokens.secondary) }
        if let target = task.target, !target.isEmpty { add(target, Routes05Tokens.secondary) }
        return line
    }
    private var evidence: SchoolEvidence { let item = store.item(id: task.sourceItemId); return SchoolHubLogic.evidence(forTask: task, sourceLoaded: item != nil, activeNames: store.studentNames, sourceText: item?.originalPlainText ?? item?.originalGerman ?? "") }
    var body: some View {
        HStack(spacing: 10) {
            Button(action: onStatus) { Image(systemName: task.status == "completed" ? "checkmark.square.fill" : "square").font(.system(size: 26)).frame(width: 44, height: 54).overlay { if store.isUpdating(task) { ProgressView().controlSize(.small) } } }.disabled(!store.actionCapability.canMutate || store.isUpdating(task)).accessibilityLabel(task.status == "completed" ? "Повернути справу у відкриті" : "Позначити справу виконаною")
            NavigationLink { SchoolTaskDetailView(store: store, task: task) } label: {
                VStack(alignment: .leading, spacing: 5) {
                    HStack(spacing: 5) { Text(task.title).font(.system(.body, design: .rounded).weight(.bold)).multilineTextAlignment(.leading); if evidence == .needsVerification { Image(systemName: "exclamationmark.triangle").foregroundStyle(Routes05Tokens.orange) } }
                    dueLine.font(.caption).lineLimit(2)
                }.frame(maxWidth: .infinity, minHeight: 77, alignment: .leading)
            }.buttonStyle(.plain)
            Image(systemName: "arrow.right").font(.subheadline.weight(.bold)).accessibilityHidden(true)
        }.padding(.vertical, 4).contextMenu { if task.canAddToCalendar && task.calendarEventId == nil { Button(action: onCalendar) { Label("До сімейного календаря", systemImage: "calendar.badge.plus") } } }
    }
}

private struct Routes05SchoolTimetableProductionView: View {
    let studentLabel: String?
    let onOpenOverview: () -> Void
    let onOpenExams: () -> Void
    @State private var store = SchoolHubV2Store()
    @Environment(\.dismiss) private var dismiss
    @State private var selectedDay: String?
    @State private var detail: LessonSelection?
    @ScaledMetric(relativeTo: .largeTitle) private var headingTypeScale: CGFloat = 1
#if DEBUG
    private var usesFixture = false
#endif

    init(studentLabel: String?, onOpenOverview: @escaping () -> Void = {}, onOpenExams: @escaping () -> Void = {}) {
        self.studentLabel = studentLabel
        self.onOpenOverview = onOpenOverview
        self.onOpenExams = onOpenExams
    }

#if DEBUG
    init(studentLabel: String?, fixture: Routes05SchoolFixture, onOpenOverview: @escaping () -> Void = {}, onOpenExams: @escaping () -> Void = {}) {
        self.studentLabel = studentLabel
        self.onOpenOverview = onOpenOverview
        self.onOpenExams = onOpenExams
        _store = State(initialValue: SchoolHubV2Store(fixture: fixture))
        usesFixture = true
    }
#endif

    private var days: [String] {
        (0..<5).compactMap { SchoolHubLogic.addDays($0, to: store.weekStart) }
    }
    private var visibleTimetable: [OrbitSchoolHubV2TimetableEntry] {
        store.visibleTimetable
    }
    private var slots: [Int] {
        Array(Set(visibleTimetable.map(\.lessonIndex))).sorted()
    }
    private var classLabel: String? {
        if let verified = store.overview?.schoolClass?.trimmingCharacters(in: .whitespacesAndNewlines), !verified.isEmpty {
            return verified
        }
        return nil
    }
    private var title: String { classLabel.map { "Розклад\n\($0)." } ?? "Розклад." }
    private var weekNumber: String {
        guard let date = SchoolHubLogic.date(fromDayKey: store.weekStart) else { return "—" }
        var calendar = Calendar(identifier: .iso8601); calendar.timeZone = SchoolHubLogic.schoolTimeZone
        return String(calendar.component(.weekOfYear, from: date))
    }
    private var monthLabel: String { SchoolHubLogic.timetableMonthLabel(dayKeys: days) ?? "" }
    private var year: String { String(SchoolHubLogic.isoWeek(of: store.weekStart).prefix(4)) }

    var body: some View {
        VStack(spacing: 0) {
            Routes05Mast(section: "school", backAction: { dismiss() }, backLabel: "Назад до школи")
            ScrollView {
                VStack(alignment: .leading, spacing: 0) {
                    intro
                    hero
                    weekControls
                    coverage
                    content
                }.padding(.bottom, 28)
            }.refreshable { await store.load() }
        }
        .foregroundStyle(Routes05Tokens.ink).background(Routes05Tokens.canvas.ignoresSafeArea()).toolbar(.hidden, for: .navigationBar)
        
        .task(id: store.weekStart) {
#if DEBUG
            if usesFixture { return }
#endif
            await store.load()
        }
        .onChange(of: days) { _, value in if !value.contains(selectedDay ?? "") { selectedDay = value.first } }
    }

    private var intro: some View {
        HStack(spacing: 8) {
            Text("ТИЖДЕНЬ / \(weekNumber)")
                .font(.system(size: 10, weight: .black, design: .monospaced))
                .tracking(1.8)
            Spacer(minLength: 4)
            Text(year).font(.system(size: 10, weight: .medium, design: .monospaced))
            Menu {
                Button("Огляд", action: onOpenOverview)
                Button("Іспити", action: onOpenExams)
            } label: {
                Image(systemName: "ellipsis").frame(width: 44, height: 44)
            }
            .accessibilityLabel("Інші розділи школи")
        }
        .padding(.horizontal, 16)
        .padding(.top, 6)
        .padding(.bottom, 10)
        .overlay(alignment: .bottom) { Rectangle().fill(Routes05Tokens.ink).frame(height: 1.5) }
    }

    private var hero: some View {
        HStack(alignment: .center, spacing: 12) {
            (
                Text(Routes05HeadingMetrics.singleLine(title)).foregroundColor(Routes05Tokens.ink)
                + Text("\u{2002}\(monthLabel.capitalized(with: SchoolHubLogic.interfaceLocale))").foregroundColor(Routes05Tokens.blue)
            )
            .font(.system(size: CGFloat(Routes05HeadingMetrics.points(Routes05HeadingMetrics.largeTitlePoints)) * headingTypeScale, weight: .black, design: .rounded))
            .tracking(-2)
            .lineLimit(2)
            .truncationMode(.tail)
            .accessibilityLabel("\(Routes05HeadingMetrics.singleLine(title)) \(monthLabel)")
            .accessibilityAddTraits(.isHeader)
            Spacer()
            Image(systemName: "calendar").font(.system(size: 24, weight: .heavy)).foregroundStyle(Routes05Tokens.accentInk).frame(width: Routes05HeroBadgeMetrics.diameter, height: Routes05HeroBadgeMetrics.diameter).background(Routes05Tokens.mint, in: Circle()).overlay(Circle().stroke(Routes05Tokens.darkSurfaceInk, lineWidth: 2)).accessibilityHidden(true)
        }.padding(.horizontal, 16).padding(.top, 20).padding(.bottom, 8)
    }
    private var weekControls: some View {
        HStack(spacing: 4) {
            Button { store.shiftWeek(-7) } label: { Image(systemName: "chevron.left").font(.system(size: 18, weight: .black)).frame(width: 44, height: 56).contentShape(Rectangle()) }.accessibilityLabel("Попередній тиждень")
            ForEach(days, id: \.self) { day in
                let selected = selectedDay == day || (selectedDay == nil && day == days.first)
                Button { selectedDay = day } label: { VStack(spacing: 4) { Text(SchoolHubFormat.weekdayShort(day).uppercased()).font(.system(.caption2, design: .monospaced).weight(.bold)); Text(SchoolHubFormat.dayNumber(day)).font(.system(.title, design: .rounded).weight(.black)) }.frame(maxWidth: .infinity, minHeight: 56, maxHeight: 56).foregroundStyle(selected ? Routes05Tokens.accentInk : Routes05Tokens.ink).background(selected ? Routes05Tokens.yellow : Routes05Tokens.surface).overlay(RoundedRectangle(cornerRadius: 3).stroke(Routes05Tokens.ink, lineWidth: 1.2)) }.buttonStyle(.plain).accessibilityLabel(SchoolHubFormat.long(day)).accessibilityAddTraits(selected ? .isSelected : [])
            }
            Button { store.shiftWeek(7) } label: { Image(systemName: "chevron.right").font(.system(size: 18, weight: .black)).frame(width: 44, height: 56).contentShape(Rectangle()) }.accessibilityLabel("Наступний тиждень")
        }.buttonStyle(.plain).padding(.horizontal, 16).padding(.top, 12)
    }
    private var coverage: some View {
        Label(coverageText, systemImage: store.coverageState == "READY_WITH_DATA" ? "checkmark.circle" : "info.circle").font(.caption).foregroundStyle(Routes05Tokens.secondary).padding(.horizontal, 16).padding(.top, 14).padding(.bottom, 16)
    }
    private var failure: SchoolHubV2Store.Phase? {
        if let failure = store.timetableFailure { return failure }
        switch store.phase { case .unauthorized, .forbidden, .unavailable, .failed: return store.phase; default: return nil }
    }
    private var coverageText: String {
        switch failure {
        case .unauthorized?: return "Потрібна авторизація"
        case .forbidden?: return "Доступ до розкладу обмежено"
        case .unavailable?, .failed?: return "Не вдалося завантажити розклад"
        default: break
        }
        switch store.timetableCoverageState { case "READY_WITH_DATA" where !visibleTimetable.isEmpty: return "Дані за тиждень оновлено"; case "READY_EMPTY" where visibleTimetable.isEmpty: return "Тиждень перевірено: уроків немає"; case "STALE": return "Дані можуть бути застарілими"; case "NOT_SYNCED": return "Тиждень ще не синхронізовано"; case "PARTIAL": return "Дані неповні"; default: return store.phase == .loading ? "Завантаження розкладу…" : "Не отримано уроків для вибраного тижня" }
    }
    @ViewBuilder private var content: some View {
        if store.phase == .loading && store.timetable.isEmpty { ProgressView("Завантаження розкладу…").frame(maxWidth: .infinity, minHeight: 150) }
        else if let failure, store.timetable.isEmpty {
            ContentUnavailableView {
                Label(failure == .unauthorized ? "Потрібна авторизація" : failure == .forbidden ? "Доступ обмежено" : "Не вдалося завантажити розклад", systemImage: failure == .unauthorized ? "lock" : failure == .forbidden ? "hand.raised" : "exclamationmark.triangle")
            } description: { Text(failure == .unauthorized || failure == .forbidden ? coverageText : "Це помилка запиту, а не відсутність розкладу. Перевірте з’єднання й повторіть спробу.") } actions: {
                if failure != .unauthorized && failure != .forbidden { Button("Повторити") { Task { await store.load() } }.buttonStyle(.bordered) }
            }.padding(.vertical, 24)
        }
        else if visibleTimetable.isEmpty { ContentUnavailableView(store.timetableCoverageState == "READY_EMPTY" ? "Уроків цього тижня немає" : "Немає уроків для вибраного тижня", systemImage: "calendar.badge.exclamationmark", description: Text(coverageText)).padding(.vertical, 24) }
        else { GeometryReader { proxy in timetableGrid(width: proxy.size.width) }.frame(height: SchoolHubLogic.timetableGridHeight(rowHeights: slots.map(slotHeight))) }
    }
    private func slotHeight(_ slot: Int) -> CGFloat {
        let maximumEntries = days.map { day in store.timetable.filter { $0.localDate == day && $0.lessonIndex == slot }.count }.max() ?? 0
        return max(48, CGFloat(maximumEntries) * 38 + 10)
    }
    private func timetableGrid(width: CGFloat) -> some View {
        let axis: CGFloat = 22; let gap: CGFloat = 3
        let dayWidth = SchoolHubLogic.timetableColumnWidth(totalWidth: width, axisWidth: axis, gap: gap)
        return VStack(alignment: .leading, spacing: 0) {
            HStack(spacing: gap) {
                Text("№").font(.system(size: 10, weight: .bold, design: .monospaced)).frame(width: axis, alignment: .leading).accessibilityHidden(true)
                ForEach(days, id: \.self) { day in
                    VStack(spacing: 0) {
                        Text(SchoolHubFormat.weekdayShort(day).uppercased()).font(.system(size: 10, weight: .black, design: .monospaced))
                        Text(SchoolHubFormat.dayNumber(day)).font(.system(size: 13, weight: .black, design: .rounded))
                    }
                    .lineLimit(1).minimumScaleFactor(0.7).frame(width: dayWidth)
                    .accessibilityElement(children: .ignore).accessibilityLabel(SchoolHubFormat.long(day))
                }
            }
            .frame(height: 40)
            .overlay(alignment: .bottom) { Rectangle().fill(Routes05Tokens.rule).frame(height: 1) }
            ForEach(slots, id: \.self) { slot in
                let height = slotHeight(slot)
                HStack(alignment: .top, spacing: gap) {
                    Text("\(slot)").font(.system(size: 12, weight: .semibold, design: .monospaced)).foregroundStyle(Routes05Tokens.secondary).frame(width: axis, height: height, alignment: .topLeading).accessibilityHidden(true)
                    ForEach(Array(days.enumerated()), id: \.element) { index, day in
                        cell(day: day, slot: slot, dayIndex: index, width: dayWidth, height: height)
                    }
                }
                .padding(.vertical, 3)
                .overlay(alignment: .bottom) { Rectangle().fill(Routes05Tokens.rule).frame(height: 1) }
            }
        }
        .padding(.horizontal, 16)
        .dynamicTypeSize(...DynamicTypeSize.large)
        .sheet(item: $detail) { selection in lessonDetail(selection) }
#if DEBUG
        .onAppear {
            guard Routes05DebugCapture.scrollHorizontal else { return }
            let totalLessonCount = store.timetable.count
            let visibleLessonCount = store.timetable.filter { days.contains($0.localDate) }.count
            let visibleDayCount = days.count
            let selectedWeek = store.weekStart
            DispatchQueue.main.async {
                guard visibleLessonCount > 0, visibleDayCount == 5 else { return }
                // All five columns are laid out without horizontal scrolling, so the
                // capture contract is satisfied as soon as the grid is mounted.
                Routes05DebugCapture.markReady(route: "timetable", contentCount: totalLessonCount, metadata: ["visibleLessonCount": visibleLessonCount, "visibleDayCount": visibleDayCount, "selectedWeek": selectedWeek, "scrollHorizontal": true, "scrollHorizontalSettled": true])
            }
        }
#endif
    }
    private struct LessonSelection: Identifiable { let day: String; let slot: Int; var id: String { "\(day)#\(slot)" } }
    private func lessonLines(_ entry: OrbitSchoolHubV2TimetableEntry) -> String {
        let time = [entry.startsAtLocal, entry.endsAtLocal].compactMap { $0 }.filter { !$0.isEmpty }.joined(separator: "–")
        return [entry.subject, time.isEmpty ? nil : time, entry.room.map { "каб. \($0)" }, entry.teacher, entry.isCancelled ? "скасовано" : nil].compactMap { $0 }.filter { !$0.isEmpty }.joined(separator: ", ")
    }
    private func lessonDetail(_ selection: LessonSelection) -> some View {
        let entries = store.timetable.filter { $0.localDate == selection.day && $0.lessonIndex == selection.slot }
        return NavigationStack {
            List(entries) { entry in
                VStack(alignment: .leading, spacing: 4) {
                    Text(entry.subject).font(.headline).strikethrough(entry.isCancelled)
                    Text([entry.startsAtLocal, entry.endsAtLocal].compactMap { $0 }.filter { !$0.isEmpty }.joined(separator: "–")).font(.subheadline.monospacedDigit())
                    if let room = entry.room, !room.isEmpty { Text("Кабінет: \(room)").font(.subheadline) }
                    if let teacher = entry.teacher, !teacher.isEmpty { Text(teacher).font(.subheadline) }
                    if entry.isCancelled { Text("Скасовано").font(.subheadline.weight(.bold)) }
                }.accessibilityElement(children: .combine)
            }
            .navigationTitle("\(SchoolHubFormat.long(selection.day)) · урок \(selection.slot)")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar { ToolbarItem(placement: .confirmationAction) { Button("Готово") { detail = nil } } }
        }.presentationDetents([.medium])
    }
    @ViewBuilder private func cell(day: String, slot: Int, dayIndex: Int, width: CGFloat, height: CGFloat) -> some View {
        let entries = store.timetable.filter { $0.localDate == day && $0.lessonIndex == slot }
        if entries.isEmpty { Rectangle().fill(Routes05Tokens.surface).overlay(Rectangle().stroke(Routes05Tokens.rule.opacity(0.55), lineWidth: 1)).overlay(Text("—").font(.caption2).foregroundStyle(Routes05Tokens.secondary)).frame(width: width, height: height).accessibilityHidden(true) }
        else {
            Button { detail = LessonSelection(day: day, slot: slot) } label: {
                VStack(alignment: .leading, spacing: 2) {
                    ForEach(entries) { entry in
                        VStack(alignment: .leading, spacing: 0) {
                            Text(SchoolHubLogic.subjectAbbreviation(entry.subject)).font(.system(size: 12, weight: .black, design: .rounded)).strikethrough(entry.isCancelled).lineLimit(1).minimumScaleFactor(0.7)
                            if let room = entry.room, !room.isEmpty { Text(room).font(.system(size: 9)).lineLimit(1).minimumScaleFactor(0.7) }
                        }
                    }
                }
                .foregroundStyle(Routes05Tokens.accentInk).padding(3).frame(width: width, height: height, alignment: .topLeading)
                .background([Routes05Tokens.lilac, Routes05Tokens.mint, Routes05Tokens.orange, Routes05Tokens.yellow, Routes05Tokens.blue][(dayIndex + slot - 1) % 5])
                .overlay(Rectangle().stroke(Routes05Tokens.darkSurfaceInk, lineWidth: 1))
            }
            .buttonStyle(.plain)
            .accessibilityLabel("Урок \(slot), \(SchoolHubFormat.long(day)): \(entries.map(lessonLines).joined(separator: "; "))")
            .accessibilityHint("Показати деталі")
        }
    }
}

/// The sync request can hang on the server side. A hung refresh must not keep the pull-to-refresh spinner (and the list's data reload behind it) forever.
func withSchoolRefreshTimeout<T: Sendable>(seconds: Double = 20, _ operation: @escaping @Sendable () async throws -> T) async throws -> T {
    try await withThrowingTaskGroup(of: T.self) { group in
        group.addTask { try await operation() }
        group.addTask {
            try await Task.sleep(nanoseconds: UInt64(seconds * 1_000_000_000))
            throw SchoolRefreshTimeoutError()
        }
        defer { group.cancelAll() }
        guard let result = try await group.next() else { throw SchoolRefreshTimeoutError() }
        return result
    }
}

struct SchoolRefreshTimeoutError: Error, LocalizedError {
    var errorDescription: String? { "Сервер не відповів за 20 с" }
}

