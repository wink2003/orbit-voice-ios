import Foundation

private func event(_ uid: String, _ start: String?, end: String? = nil, allDay: Bool = true, cls: String? = nil, audience: String? = nil) -> SchoolHubEvent {
    SchoolHubEvent(uid: uid, title: "E\(uid)", description: "", location: "", startsAt: start, endsAt: end, allDay: allDay, relevanceClass: cls, audienceClass: audience, relevanceReason: nil)
}
private func task(_ id: String, due: String?, confidence: Double? = 0.9, action: String? = "Принести", source: String = "s1") -> SchoolHubTask {
    SchoolHubTask(id: id, title: "T\(id)", action: action, dueAt: due, allDay: true, importance: nil, target: nil, confidence: confidence, reason: nil, sourceItemId: source)
}
private func inboxItem(_ id: String, type: String = "letter", unread: Bool = false) -> SchoolInboxItemSnapshot {
    SchoolInboxItemSnapshot(id: id, type: type, title: "Title \(id)", sender: "School", preview: "Preview \(id)", searchText: "Title \(id)\nSchool\nPreview \(id)", unread: unread, date: nil)
}
private func inboxTask(_ source: String, status: String = "open") -> SchoolInboxTaskSnapshot {
    SchoolInboxTaskSnapshot(sourceItemId: source, status: status)
}
private func homeworkOCR(_ id: Int, _ text: String, x: Double, y: Double, confidence: Double = 0.94, width: Double = 0.20, height: Double = 0.018) -> SchoolHomeworkOCRLine {
    SchoolHomeworkOCRLine(id: id, text: text, confidence: confidence, region: SchoolHomeworkOCRRegion(minX: x, minY: y, width: width, height: height))
}

@main
struct SchoolHubLogicTests {
    static func main() {
        // Week navigation: 7 days Monday..Sunday
        let week = SchoolHubLogic.weekDays(containing: "2026-10-08")
        precondition(week.count == 7 && week.first == "2026-10-05" && week.last == "2026-10-11")
        precondition(SchoolHubLogic.weekDays(containing: "2026-10-11").first == "2026-10-05")
        precondition(SchoolHubLogic.weekDays(containing: "2026-10-12").first == "2026-10-12")

        // Unknown relevance is counted, kept in "all" and "possible", never silently dropped
        let events = [
            event("a", "2026-10-08", cls: "DIRECT"),
            event("b", "2026-10-08", cls: "LIKELY"),
            event("c", "2026-10-08", cls: nil),
            event("d", "2026-10-08", cls: "SOMETHING_NEW"),
            event("e", "2026-10-08", cls: "UNRELATED"),
            event("f", "2026-10-08", cls: "DIRECT", audience: "STAFF_ONLY"),
            event("g", nil, cls: "UNCERTAIN"),
        ]
        let counts = SchoolHubLogic.counts(events)
        precondition(counts[.unclassified] == 2 && counts[.ours] == 1 && counts[.staffOnly] == 1 && counts[.uncertain] == 1)
        precondition(counts.values.reduce(0, +) == events.count)
        precondition(SchoolHubLogic.filter(events, by: .all).count == events.count)
        precondition(SchoolHubLogic.filter(events, by: .possible).map(\.uid).sorted() == ["b", "c", "d", "g"])
        precondition(SchoolHubLogic.filter(events, by: .ours).map(\.uid) == ["a"])
        precondition(SchoolHubLogic.undatedEvents(events).map(\.uid) == ["g"])
        precondition(SchoolHubLogic.isDayRelevant(events[2]) && !SchoolHubLogic.isDayRelevant(events[4]))
        precondition(SchoolHubLogic.evidence(forEvent: events[2]) == .needsVerification)
        precondition(SchoolHubLogic.evidence(forEvent: events[0]) == .sourceRecord)

        // Multi-day all-day events appear on every day of the span; timed events use school timezone
        let span = event("s", "2026-10-06", end: "2026-10-08")
        precondition(SchoolHubLogic.events([span], on: "2026-10-07").count == 1)
        precondition(SchoolHubLogic.events([span], on: "2026-10-09").isEmpty)
        let lateUTC = event("t", "2026-10-07T22:30:00Z", end: "2026-10-07T23:30:00Z", allDay: false)
        precondition(SchoolHubLogic.events([lateUTC], on: "2026-10-08").count == 1)
        precondition(SchoolHubLogic.events([lateUTC], on: "2026-10-07").isEmpty)

        // Undated tasks are never hidden; old ones are grouped but stay open
        let now = SchoolHubLogic.date(fromDayKey: "2026-10-08")!
        let old = now.addingTimeInterval(-30 * 86400)
        let tasks = [
            task("1", due: "2026-10-07"), task("2", due: "2026-10-09"), task("3", due: nil),
            task("4", due: nil, source: "old"), task("5", due: nil, source: "unknown-date"),
        ]
        let groups = SchoolHubLogic.groupTasks(tasks, today: "2026-10-08", sourceDates: ["old": old, "s1": now], now: now)
        precondition(groups.overdue.map(\.id) == ["1"] && groups.dated.map(\.id) == ["2"])
        precondition(groups.undated.map(\.id) == ["3", "5"] && groups.undatedOlder.map(\.id) == ["4"])
        precondition(groups.overdue.count + groups.dated.count + groups.undated.count + groups.undatedOlder.count == tasks.count)
        // Past days of the CURRENT week (Mon 2026-10-05 ... Sun 10-11) are "this week", not overdue; earlier weeks stay overdue.
        let weekTasks = [task("w1", due: "2026-10-06"), task("w2", due: "2026-10-04"), task("w3", due: "2026-10-08"), task("w4", due: "2026-10-14")]
        let sections = SchoolHubLogic.taskSections(weekTasks, filter: .all, today: "2026-10-08", sourceDates: [:], now: now)
        precondition(sections.thisWeek.map(\.id) == ["w1", "w3"], "past day of this week -> this week")
        precondition(sections.overdue.map(\.id) == ["w2"], "previous week stays overdue")
        precondition(sections.nextWeek.map(\.id) == ["w4"])
        precondition(!SchoolHubLogic.isOverdue(day: "2026-10-06", today: "2026-10-08") && SchoolHubLogic.isOverdue(day: "2026-10-04", today: "2026-10-08"))

        // Parent-facing chronology keeps every open task in exactly one honest bucket.
        let scheduled = SchoolHubLogic.scheduleTasks(
            [task("late", due: "2026-10-07"), task("today", due: "2026-10-08"), task("tomorrow", due: "2026-10-09"), task("week", due: "2026-10-11"), task("later", due: "2026-10-12"), task("none", due: nil)],
            today: "2026-10-08", sourceDates: ["s1": now], now: now
        )
        precondition(scheduled.overdue.map(\.id) == ["late"])
        precondition(scheduled.today.map(\.id) == ["today"])
        precondition(scheduled.tomorrow.map(\.id) == ["tomorrow"])
        precondition(scheduled.thisWeek.map(\.id) == ["week"])
        precondition(scheduled.later.map(\.id) == ["later"])
        precondition(scheduled.undated.map(\.id) == ["none"])

        // Evidence: never source-verified from confidence; missing source or low confidence needs verification
        precondition(SchoolHubLogic.evidence(forTask: task("x", due: nil, confidence: 0.99), sourceLoaded: true) == .interpretation)
        precondition(SchoolHubLogic.evidence(forTask: task("x", due: nil, confidence: 0.99), sourceLoaded: false) == .needsVerification)
        precondition(SchoolHubLogic.evidence(forTask: task("x", due: nil, confidence: 0.3), sourceLoaded: true) == .needsVerification)
        precondition(SchoolHubLogic.evidence(forTask: task("x", due: nil, confidence: nil), sourceLoaded: true) == .needsVerification)
        precondition(SchoolHubLogic.evidence(forTask: task("x", due: nil), sourceLoaded: true, activeNames: ["Oleksandr"], sourceText: "Oleksii soll Sportzeug mitbringen") == .needsVerification)

        // Oleksii vs Oleksandr
        precondition(SchoolHubLogic.nameConflict(in: "Oleksii bringt", activeNames: ["Oleksandr"]) == "oleksii")
        precondition(SchoolHubLogic.nameConflict(in: "Олександр має", activeNames: ["Олексій"]) == "олександр")
        precondition(SchoolHubLogic.nameConflict(in: "Oleksandr", activeNames: ["Oleksandr"]) == nil)
        precondition(SchoolHubLogic.nameConflict(in: "Oleksii", activeNames: ["Oleksandr", "Oleksii"]) == nil)
        precondition(SchoolHubLogic.nameConflict(in: "Oleksii", activeNames: []) == nil)

        // Search is client-side, case/diacritic-insensitive, and empty query matches nothing
        let letters = [
            SchoolHubLetter(id: "l1", type: "letter", title: "Schwimmen", sender: "Frau Müller", originalText: "Bitte Badesachen", translation: "Принести купальник", important: nil, unread: true, date: nil),
            SchoolHubLetter(id: "l2", type: "message", title: "Info", sender: "", originalText: "Elternabend", translation: nil, important: nil, unread: false, date: nil),
        ]
        precondition(SchoolHubLogic.searchLetters(letters, query: "muller").map(\.id) == ["l1"])
        precondition(SchoolHubLogic.searchLetters(letters, query: "купальник").map(\.id) == ["l1"])
        precondition(SchoolHubLogic.searchLetters(letters, query: "  ").isEmpty)
        precondition(SchoolHubLogic.searchTasks(tasks, query: "T3").map(\.id) == ["3"])
        precondition(SchoolHubLogic.searchScopeNote.contains("завантажених"))

        // Translated letter bodies keep paragraph boundaries and list lines intact.
        let translatedBody = "Вітаємо, родино.\n\n- Перша справа\n- Друга справа\n\n1. Перший крок\n2. Другий крок"
        precondition(SchoolTranslatedBody.paragraphs(from: translatedBody) == [
            "Вітаємо, родино.", "- Перша справа\n- Друга справа", "1. Перший крок\n2. Другий крок"
        ])
        precondition(SchoolTranslatedBody.paragraphs(from: "Один абзац") == ["Один абзац"])
        precondition(SchoolTranslatedBody.paragraphs(from: "Перший\n\n\nДругий") == ["Перший", "\nДругий"])
        precondition(SchoolTranslatedBody.paragraphs(from: "") == [])
        let unicodeBody = "Übermorgen — Олексій\r\n\r\nДякуємо, родино."
        precondition(SchoolTranslatedBody.paragraphs(from: unicodeBody) == ["Übermorgen — Олексій", "Дякуємо, родино."])

        // Source provenance stays honest and does not invent email/calendar identities.
        let letterTask = SchoolHubTask(id: "letter:key", title: "Лист", action: nil, dueAt: nil, allDay: true, importance: nil, target: nil, confidence: nil, reason: nil, sourceItemId: "letter", sourceType: "letter", sourceExternalId: "ext-letter")
        let provenanceFamilyTask = SchoolHubTask(id: "family:id", title: "Сімейна", action: nil, dueAt: nil, allDay: true, importance: nil, target: nil, confidence: nil, reason: nil, sourceItemId: "", kind: "family")
        precondition(letterTask.provenanceLabel == "Schulmanager · Лист")
        precondition(provenanceFamilyTask.provenanceLabel == "Orbit · Сімейна справа")
        let canonicalSource = SchoolHubTask(id: "item123:item123:stable", title: "Стабільна справа", action: nil, dueAt: nil, allDay: true, importance: nil, target: nil, confidence: nil, reason: nil, sourceItemId: "item123")
        precondition(canonicalSource.sourceNoteEntityId == "item123:stable")
        let fallbackSource = SchoolHubTask(id: "item123:stable", title: "Fallback", action: nil, dueAt: nil, allDay: true, importance: nil, target: nil, confidence: nil, reason: nil, sourceItemId: "item123")
        precondition(fallbackSource.sourceNoteEntityId == "item123:stable")

        // Unified chronology keeps source links and never invents dates for undated records.
        let timelineLetters = [
            SchoolHubLetter(id: "letter-1", type: "letter", title: "Поїздка", sender: "Schule", originalText: "Bitte", translation: nil, important: nil, unread: true, date: SchoolHubLogic.date(fromDayKey: "2026-10-09")),
            SchoolHubLetter(id: "letter-2", type: "message", title: "Без дати", sender: "Schule", originalText: "Info", translation: nil, important: nil, unread: false, date: nil),
        ]
        let timeline = SchoolHubLogic.timeline(
            letters: timelineLetters,
            tasks: [task("due", due: "2026-10-10"), task("none", due: nil)],
            events: [event("calendar-1", "2026-10-08", cls: "DIRECT"), event("hidden", "2026-10-08", cls: "UNRELATED")],
            from: "2026-10-08", through: "2026-10-10"
        )
        precondition(timeline.map(\.id) == ["event:calendar-1:2026-10-08", "letter:letter-1", "task:due"])
        precondition(timeline.allSatisfy { $0.sourceItemId != nil || $0.eventUID != nil })

        // Read state is independent of content: unread flag is carried through untouched
        precondition(letters.filter(\.unread).map(\.id) == ["l1"])

        // Digest is deterministic and silent about zero values
        let digest = SchoolHubLogic.digest(.init(unreadLetters: 2, tomorrowEvents: 0, overdueTasks: 1, datedTasks: 0, undatedTasks: 3, unclassifiedEvents: 0))
        precondition(digest == ["Непрочитаних листів і повідомлень: 2", "Прострочених справ: 1", "Відкритих справ без дати: 3"])
        precondition(SchoolHubLogic.digest(.init(unreadLetters: 0, tomorrowEvents: 0, overdueTasks: 0, datedTasks: 0, undatedTasks: 0, unclassifiedEvents: 0)).isEmpty)

        // Preparation only lists explicit task actions due on that day
        let prep = SchoolHubLogic.preparation(for: "2026-10-09", tasks: [task("2", due: "2026-10-09"), task("6", due: "2026-10-09", action: nil), task("7", due: "2026-10-10")])
        precondition(prep.map(\.id) == ["2"])

        // School Home ranks only supported, evidence-backed records.  A family
        // action is not exposed while the actions capability is unavailable.
        var familyTask = task("family", due: "2026-10-06")
        familyTask.kind = "family"
        let homeLetters = [
            SchoolHubLetter(id: "important", type: "letter", title: "Важливе", sender: "Школа", originalText: "", translation: nil, important: "true", unread: true, date: SchoolHubLogic.date(fromDayKey: "2026-10-08")),
            SchoolHubLetter(id: "ordinary", type: "letter", title: "Звичайне", sender: "Школа", originalText: "", translation: nil, important: nil, unread: true, date: SchoolHubLogic.date(fromDayKey: "2026-10-09")),
        ]
        let homeTasks = [familyTask, task("overdue", due: "2026-10-07"), task("soon", due: "2026-10-12")]
        let homeEvents = [event("next", "2026-10-09", cls: "DIRECT")]
        let unavailablePriorities = SchoolHubLogic.homePriorities(
            tasks: homeTasks, letters: homeLetters, events: homeEvents, today: "2026-10-08",
            sourceDates: ["s1": now], now: now, actionsAvailable: false
        )
        precondition(unavailablePriorities.map(\.id) == ["task:overdue", "task:soon", "message:important"])
        precondition(!unavailablePriorities.contains { $0.id == "task:family" })
        let availablePriorities = SchoolHubLogic.homePriorities(
            tasks: homeTasks, letters: homeLetters, events: homeEvents, today: "2026-10-08",
            sourceDates: ["s1": now], now: now, actionsAvailable: true, limit: 5
        )
        precondition(Array(availablePriorities.map(\.id).prefix(2)) == ["task:family", "task:overdue"])
        precondition(availablePriorities.first?.detail.contains("Сімейна справа Orbit") == true)
        precondition(availablePriorities.contains { $0.id == "event:next" })

        // Home previews keep the newest unread messages and order calendar
        // records chronologically without multiplying one calendar identity.
        precondition(SchoolHubLogic.recentUnreadLetters(homeLetters, limit: 1).map(\.id) == ["ordinary"])
        let sameTitleDifferentUID = SchoolHubEvent(uid: "same-title-different-uid", title: "Evacation", description: "", location: "", startsAt: "2026-10-11", endsAt: nil, allDay: true, relevanceClass: "DIRECT", audienceClass: nil, relevanceReason: nil)
        let repeatedCalendar = [
            event("vacation", "2026-10-09", end: "2026-10-16", cls: "DIRECT"),
            event("vacation", "2026-10-10", end: "2026-10-16", cls: "DIRECT"),
            sameTitleDifferentUID,
        ]
        precondition(SchoolHubLogic.homeUpcomingEvents(repeatedCalendar, today: "2026-10-08").map(\.uid) == ["vacation", "same-title-different-uid"])

        // Navigation: exactly four internal sections, no tab-bar duplication
        precondition(SchoolHubSection.allCases.map(\.title) == ["Огляд", "Листи", "Календар", "Справи"])

        // Profile isolation: scope changes invalidate in-flight work from the previous profile
        let own = SchoolHubLoadGate.scopeKey(personId: "oleksandr", impersonating: false)
        let imp = SchoolHubLoadGate.scopeKey(personId: "viktoriia", impersonating: true)
        let back = SchoolHubLoadGate.scopeKey(personId: "oleksandr", impersonating: false)
        precondition(own != imp && own == back)
        precondition(SchoolHubLoadGate.scopeKey(personId: "x", impersonating: true) != SchoolHubLoadGate.scopeKey(personId: "x", impersonating: false))
        var gate = SchoolHubLoadGate()
        precondition(gate.token() == nil && !gate.accepts(nil), "no loads before a scope is set")
        gate.reset(to: own)
        let ownToken = gate.token()
        precondition(gate.accepts(ownToken))
        gate.reset(to: imp)
        precondition(!gate.accepts(ownToken), "late response from previous profile must be rejected")
        let impToken = gate.token()
        precondition(gate.accepts(impToken) && gate.scopeKey == imp)
        gate.reset(to: back)
        precondition(!gate.accepts(impToken) && !gate.accepts(ownToken), "end of impersonation invalidates impersonated loads and the original token")
        precondition(gate.accepts(gate.token()) && gate.scopeKey == own)

        // School Actions capability is fail-closed and keeps auth failures distinct.
        precondition(!SchoolActionsCapability.unknown.canMutate)
        precondition(!SchoolActionsCapability.unavailable.canMutate)
        precondition(SchoolActionsCapability.fromHTTPStatus(404) == .unavailable)
        precondition(SchoolActionsCapability.fromHTTPStatus(401) == .unauthorized)
        precondition(SchoolActionsCapability.fromHTTPStatus(403) == .forbidden)
        precondition(SchoolActionsCapability.fromHTTPStatus(503) == .serverFailure)
        precondition(SchoolActionsCapability.from(error: URLError(.notConnectedToInternet)) == .networkFailure)
        precondition(SchoolActionsCapability.from(error: OrbitHTTPResponseFailure(status: 404, code: "not_found")) == .unavailable)
        precondition(SchoolActionsCapability.available.canMutate)

        // Checklist identity is fail-closed: absent source/task IDs must not
        // make unrelated source-less family checklists visible.
        precondition(SchoolChecklistMatching.matches(
            checklistSourceItemId: nil, checklistSourceTaskId: "family-a",
            sourceItemId: nil, sourceTaskId: "family-a"
        ))
        precondition(!SchoolChecklistMatching.matches(
            checklistSourceItemId: nil, checklistSourceTaskId: "family-b",
            sourceItemId: nil, sourceTaskId: "family-a"
        ))
        precondition(!SchoolChecklistMatching.matches(
            checklistSourceItemId: nil, checklistSourceTaskId: nil,
            sourceItemId: nil, sourceTaskId: "family-a"
        ))
        precondition(SchoolChecklistMatching.matches(
            checklistSourceItemId: "school-item-a", checklistSourceTaskId: nil,
            sourceItemId: "school-item-a", sourceTaskId: nil
        ))
        precondition(SchoolChecklistMatching.matches(
            checklistSourceItemId: nil, checklistSourceTaskId: "source-task-a",
            sourceItemId: "other-item", sourceTaskId: "source-task-a"
        ))
        precondition(!SchoolChecklistMatching.matches(
            checklistSourceItemId: nil, checklistSourceTaskId: nil,
            sourceItemId: nil, sourceTaskId: nil
        ))
        precondition(!SchoolChecklistMatching.matches(
            checklistSourceItemId: "school-item-a", checklistSourceTaskId: "source-task-a",
            sourceItemId: " ", sourceTaskId: "\t"
        ))

        // Completion changes are confirmation-gated before the store mutation.
        precondition(SchoolTaskStatusConfirmation(completed: false).title == "Позначити справу виконаною?")
        precondition(SchoolTaskStatusConfirmation(completed: false).actionTitle == "Так, виконано")
        precondition(SchoolTaskStatusConfirmation(completed: true).title == "Повернути справу у відкриті?")
        precondition(SchoolTaskStatusConfirmation(completed: true).actionTitle == "Повернути")

        // School Inbox v2: the visible controls are composable and actionable
        // counts are distinct communications, not the number of open tasks.
        do {
            let items = [inboxItem("letter-1", unread: true), inboxItem("letter-2"), inboxItem("message-1", type: "message", unread: true)]
            let tasks = [inboxTask("letter-1"), inboxTask("letter-1"), inboxTask("message-1", status: "completed")]
            let completeSummary = SchoolHubLogic.inboxActionSummary(itemIDs: Set(items.map(\.id)), tasks: tasks, coverageComplete: true)
            precondition(completeSummary.count == 1 && completeSummary.itemIDs == ["letter-1"])
            precondition(SchoolHubLogic.filterInboxItemIDs(items, filter: .actionable, typeFilter: .all, query: "", actionSummary: completeSummary) == ["letter-1"])
            precondition(SchoolHubLogic.filterInboxItemIDs(items, filter: .unread, typeFilter: .messages, query: "", actionSummary: completeSummary) == ["message-1"])
            precondition(SchoolHubLogic.filterInboxItemIDs(items, filter: .all, typeFilter: .letters, query: "title letter-2", actionSummary: completeSummary) == ["letter-2"])
            let translated = SchoolInboxItemSnapshot(id: "german-letter", type: "letter", title: "Лист", sender: "Школа", preview: "Український переклад", searchText: "Лист\nШкола\nУкраїнський переклад\nHausaufgabe morgen", unread: false, date: nil)
            precondition(SchoolHubLogic.filterInboxItemIDs([translated], filter: .all, typeFilter: .all, query: "Hausaufgabe morgen", actionSummary: completeSummary) == ["german-letter"])
            let partialSummary = SchoolHubLogic.inboxActionSummary(itemIDs: Set(items.map(\.id)), tasks: tasks, coverageComplete: false)
            precondition(partialSummary.count == nil && partialSummary.itemIDs == ["letter-1"])
            precondition(SchoolHubLogic.filterInboxItemIDs(items, filter: .actionable, typeFilter: .all, query: "", actionSummary: partialSummary) == ["letter-1"])
        }

        // School Tasks v2: sections, filters and one definition of "open".
        do {
            func t(_ id: String, due: String?, status: String = "open", source: String = "s1", key: String? = nil) -> SchoolHubTask {
                var value = task(id, due: due, source: source)
                value.status = status
                return value
            }
            let now = Date()
            let today = "2026-10-13"
            let tasks = [
                t("overdue", due: "2026-10-01"),
                t("ancient", due: "2026-01-01"),
                t("soon", due: "2026-10-20"),
                t("edge", due: "2026-10-27"),
                t("later", due: "2026-12-01"),
                t("undated", due: nil),
                t("done", due: "2026-10-05", status: "completed"),
                t("doneUndated", due: nil, status: "completed"),
                t("weekOpen", due: "2026-10-12"),
                t("weekDone", due: "2026-10-18", status: "completed"),
            ]
            let counts = SchoolHubLogic.taskCounts(tasks)
            precondition(counts.open == 7 && counts.completed == 3 && counts.all == 10)
            // Four groups, ascending by the effective date. A past day of the CURRENT week (Mon 12 < today Tue 13) is 'this week'; only earlier weeks are overdue.
            let open = SchoolHubLogic.taskSections(tasks, filter: .open, today: today, sourceDates: [:], now: now)
            precondition(open.overdue.map(\.id) == ["ancient", "overdue"])
            precondition(open.thisWeek.map(\.id) == ["weekOpen"])
            precondition(open.nextWeek.map(\.id) == ["soon"])
            precondition(open.later.map(\.id) == ["edge", "later", "undated"], "no date sorts last and is never dropped")
            precondition(open.visibleCount == counts.open, "open filter shows exactly the open count")
            let done = SchoolHubLogic.taskSections(tasks, filter: .completed, today: today, sourceDates: [:], now: now)
            precondition(done.overdue.isEmpty, "completed work is never overdue")
            precondition(done.thisWeek.map(\.id) == ["weekDone"])
            precondition(done.later.map(\.id) == ["done", "doneUndated"] && done.visibleCount == counts.completed)
            let every = SchoolHubLogic.taskSections(tasks, filter: .all, today: today, sourceDates: [:], now: now)
            precondition(every.visibleCount == counts.all)
            precondition(every.overdue.map(\.id) == ["ancient", "overdue"])
            precondition(every.thisWeek.map(\.id) == ["weekOpen", "weekDone"])
            precondition(every.nextWeek.map(\.id) == ["soon"])
            precondition(every.later.map(\.id) == ["done", "edge", "later", "doneUndated", "undated"])
            precondition(every.laterOpen.map(\.id) == ["edge", "later", "undated"])
            precondition(every.laterCompleted.map(\.id) == ["done", "doneUndated"])
            precondition(Set((every.overdue + every.thisWeek + every.nextWeek + every.later).map(\.id)).count == counts.all)
            precondition(SchoolHubLogic.taskCounts([]) == SchoolTaskCounts(), "empty weekly counter is 0/0")
            let weeklyMixed = [t("weekOpen", due: "2026-10-14"), t("weekDone", due: "2026-10-18", status: "completed")]
            let weeklySections = SchoolHubLogic.taskSections(weeklyMixed, filter: .all, today: today, sourceDates: [:], now: now)
            let weeklyCounts = SchoolHubLogic.taskCounts(weeklySections.thisWeek)
            precondition(weeklyCounts.completed == 1 && weeklyCounts.all == 2, "weekly completion counter uses actual grouped tasks")
            let completedWeek = [t("done1", due: "2026-10-14", status: "completed"), t("done2", due: "2026-10-18", status: "completed")]
            let completedWeekSections = SchoolHubLogic.taskSections(completedWeek, filter: .all, today: today, sourceDates: [:], now: now)
            let completedWeekCounts = SchoolHubLogic.taskCounts(completedWeekSections.thisWeek)
            precondition(completedWeekCounts.completed == 2 && completedWeekCounts.all == 2, "fully completed week is N/N")
            let completedLaterSections = SchoolHubLogic.taskSections([t("laterDone", due: "2026-10-30", status: "completed"), t("laterDoneUndated", due: nil, status: "completed")], filter: .completed, today: today, sourceDates: [:], now: now)
            precondition(completedLaterSections.laterOpen.isEmpty && completedLaterSections.laterCompleted.count == 2, "completed-only filter retains completed Later tasks")
            let searchedWeek = SchoolHubLogic.searchTasks(weeklyMixed, query: "TweekDone")
            let searchedSections = SchoolHubLogic.taskSections(searchedWeek, filter: .all, today: today, sourceDates: [:], now: now)
            let searchedCounts = SchoolHubLogic.taskCounts(searchedSections.thisWeek)
            precondition(searchedCounts.completed == 1 && searchedCounts.all == 1, "weekly counter follows search results")
            // The week bucket follows `today`, not the device clock: same data, different `now`, identical groups.
            let farNow = Date(timeIntervalSince1970: 4_000_000_000)
            precondition(SchoolHubLogic.taskSections(tasks, filter: .all, today: today, sourceDates: [:], now: farNow) == every)
            // Authoritative backend effective date wins; a letter-derived date is used and an "unavailable" origin is never guessed.
            var letterOverdue = t("letterOverdue", due: nil); letterOverdue.effectiveDueAt = "2026-10-01"; letterOverdue.effectiveDueDateOrigin = "source_letter"
            var letterNext = t("letterNext", due: nil); letterNext.effectiveDueAt = "2026-10-21"; letterNext.effectiveDueDateOrigin = "source_letter"
            var unresolved = t("unresolved", due: "2026-10-14"); unresolved.effectiveDueAt = nil; unresolved.effectiveDueDateOrigin = "unavailable"
            let eff = SchoolHubLogic.taskSections([letterOverdue, letterNext, unresolved], filter: .open, today: today, sourceDates: [:], now: now)
            precondition(eff.overdue.map(\.id) == ["letterOverdue"] && eff.nextWeek.map(\.id) == ["letterNext"] && eff.later.map(\.id) == ["unresolved"])
            precondition(SchoolHubLogic.usesSourceDate(letterOverdue, sourceDates: [:]) && !SchoolHubLogic.usesSourceDate(unresolved, sourceDates: [:]))
            // A readable list is not a writable one: read-only profiles get no edit controls and an honest message.
            precondition(SchoolActionsCapability.afterReadSucceeded(canWrite: true) == .available && SchoolActionsCapability.afterReadSucceeded(canWrite: true).canMutate)
            precondition(SchoolActionsCapability.afterReadSucceeded(canWrite: false) == .readOnly && !SchoolActionsCapability.readOnly.canMutate)
            precondition(SchoolActionsCapability.readOnly.message.contains("лише переглядає") && SchoolActionsCapability.readOnly != .forbidden)
            // Row metadata shown on the production "Справи" screen.
            let metaLetter = SchoolHubLogic.dueMeta(letterOverdue, today: today, sourceDates: [:])
            precondition(metaLetter == SchoolTaskDueMeta(day: "2026-10-01", fromLetter: true, overdue: true))
            precondition(SchoolHubLogic.dueMeta(unresolved, today: today, sourceDates: [:]) == SchoolTaskDueMeta(day: nil, fromLetter: false, overdue: false))
            var doneLetter = letterOverdue; doneLetter.status = "completed"
            precondition(SchoolHubLogic.dueMeta(doneLetter, today: today, sourceDates: [:]).overdue == false, "completed is never overdue")
            precondition(SchoolHubLogic.dueMeta(letterNext, today: today, sourceDates: [:]) == SchoolTaskDueMeta(day: "2026-10-21", fromLetter: true, overdue: false))
            // Monday/Sunday boundaries, year boundary, DST conversion and stable ties.
            precondition(SchoolHubLogic.weekDays(containing: "2026-01-01") == ["2025-12-29", "2025-12-30", "2025-12-31", "2026-01-01", "2026-01-02", "2026-01-03", "2026-01-04"])
            precondition(SchoolHubLogic.dayKey(for: "2026-10-24T22:30:00Z", allDay: false) == "2026-10-25")
            let tied = [t("z", due: "2026-10-13"), t("a", due: "2026-10-13")]
            precondition(SchoolHubLogic.taskSections(tied, filter: .all, today: today, sourceDates: [:], now: now).thisWeek.map(\.id) == ["a", "z"])
            // equal titles from different sources stay separate rows
            let twins = [t("a", due: nil, source: "s1"), t("b", due: nil, source: "s2")]
            precondition(SchoolHubLogic.taskSections(twins, filter: .open, today: today, sourceDates: [:], now: now).later.count == 2)
            // the user-facing count follows the search subset, not a hidden total
            precondition(SchoolHubLogic.taskCounts(SchoolHubLogic.searchTasks(tasks, query: "Tsoon")).open == 1)

            // calendar prefill: known deadline pre-fills, undated requires user choice
            precondition(SchoolHubLogic.calendarPrefillDay(for: t("x", due: "2026-10-20")) == "2026-10-20")
            precondition(SchoolHubLogic.calendarPrefillDay(for: t("x", due: nil)) == nil)

            // completion key matches the source completion API (`<itemId>:<taskKey>`)
            let keyed = SchoolHubTask(id: "item1:item1:form", title: "T", action: nil, dueAt: nil, allDay: true, importance: "high", target: nil, confidence: 1, reason: nil, sourceItemId: "item1")
            precondition(keyed.sourceTaskKey == "item1:form" && keyed.isHighPriority && keyed.canAddToCalendar)
            var family = keyed; family.kind = "family"
            precondition(!family.canAddToCalendar)
            var unstable = keyed; unstable.identityStable = false
            precondition(!unstable.canAddToCalendar)
        }

        // School Hub v2 contracts: half-open week and nullable backend fields.
        let decoder = JSONDecoder(); decoder.dateDecodingStrategy = OrbitSchoolDateDecoding.jsonDecoderStrategy
        let overviewJSON = Data("""
        {"overview":{"state":"READY","freshness":{"state":"READY","sourceStates":{"exams":"READY"},"observedAt":"2026-10-19T21:00:48Z","source":"schulmanager","fingerprint":"abc"},"sourceStates":{"exams":"READY"},"profileTitle":null,"todayDayKey":"2026-10-19","upcomingExams":[],"projects":[]}}
        """.utf8)
        let overview = try! decoder.decode(OrbitSchoolHubV2OverviewResponse.self, from: overviewJSON).overview
        precondition(overview.state == "READY" && overview.upcomingExams.isEmpty && overview.freshness.observedAt != nil)
        let examJSON = Data("""
        {"state":"READY","freshness":{"state":"READY","sourceStates":{},"observedAt":null,"source":null,"fingerprint":null},"from":"2026-11-02","to":"2026-11-09","exams":[{"id":"e1","subject":"Mathematik","dayKey":"2026-11-05","lessonStart":2,"lessonEnd":3,"startsAt":null,"room":null,"teacher":null,"group":null,"groupName":null,"startClassHourNumber":"1","typeName":null,"typeColor":null,"typeVisibleForStudents":null,"comment":null,"status":null,"source":"schulmanager","sourceFingerprint":null,"observedAt":null}]}
        """.utf8)
        let exams = try! decoder.decode(OrbitSchoolHubV2ExamsResponse.self, from: examJSON)
        precondition(exams.from == "2026-11-02" && exams.to == "2026-11-09" && exams.exams.count == 1)
        let laterExamJSON = Data(String(data: examJSON, encoding: .utf8)!.replacingOccurrences(of: "\"id\":\"e1\"", with: "\"id\":\"e2\"").replacingOccurrences(of: "2026-11-05", with: "2026-11-07").utf8)
        let laterExam = try! decoder.decode(OrbitSchoolHubV2ExamsResponse.self, from: laterExamJSON).exams[0]
        precondition(SchoolHubLogic.chronologicalExams([laterExam, exams.exams[0]], dayKey: { $0.dayKey }, id: { $0.id }).map(\.dayKey) == ["2026-11-05", "2026-11-07"], "exam sorting follows the authoritative ISO day key regardless of response order")
        precondition(SchoolHubLogic.localizedLongDay("2026-11-02", locale: Locale(identifier: "uk_UA"))?.contains("листопада") == true)
        precondition(SchoolHubLogic.localizedLongDay("2026-11-02", locale: Locale(identifier: "en_US"))?.contains("November") == true)
        precondition(SchoolHubLogic.localizedLongDay("2026-11-02")?.contains("листопада") == true, "exam dates default to the Ukrainian app interface locale, independent of device language")
        precondition(SchoolHubLogic.schoolDayPrecedes("2026-12-31", "2027-01-01") && !SchoolHubLogic.schoolDayPrecedes("2027-01-01", "2026-12-31"), "exam chronology follows civil dates across New Year")
        precondition(SchoolHubLogic.timetableCoverageState("READY", responseState: "READY", entryCount: 2) == "READY_WITH_DATA")
        precondition(SchoolHubLogic.timetableCoverageState("READY", responseState: "READY", entryCount: 0) == "READY_EMPTY")
        precondition(SchoolHubLogic.timetableCoverageState("READY_EMPTY", responseState: "READY", entryCount: 1) == "PARTIAL", "contradictory empty coverage and actual rows is reported as partial")
        precondition(SchoolHubLogic.timetableCoverageState("READY_WITH_DATA", responseState: "READY", entryCount: 0) == "READY_WITH_DATA", "server-reported data with no matching client rows remains a mismatch, not a false empty success")
        let populatedOverviewJSON = Data("""
        {"overview":{"state":"READY","freshness":{"state":"READY","sourceStates":{"exams":"READY","timetable":"READY"},"observedAt":"2026-10-19T21:00:48.207Z","source":"schulmanager","fingerprint":"abc"},"sourceStates":{"exams":"READY","timetable":"READY"},"profileTitle":"Олександр","todayDayKey":"2026-10-19","upcomingExams":[{"id":"exam-1","subject":"Mathematik","dayKey":"2026-11-05","lessonStart":2,"lessonEnd":3,"startsAt":"2026-11-05T09:45:00.000Z","room":null,"teacher":null,"group":null,"groupName":null,"startClassHourNumber":"2","typeName":"Klassenarbeit","typeColor":null,"typeVisibleForStudents":true,"comment":null,"status":null,"source":"schulmanager","sourceFingerprint":"exam-fp","observedAt":"2026-10-19T21:00:48.207Z"}],"projects":[]}}
        """.utf8)
        let populatedOverview = try! decoder.decode(OrbitSchoolHubV2OverviewResponse.self, from: populatedOverviewJSON).overview
        precondition(populatedOverview.upcomingExams.count == 1 && populatedOverview.upcomingExams[0].startClassHourNumber == 2 && populatedOverview.upcomingExams[0].observedAt != nil)
        let nativeIntegerOverviewJSON = Data(String(data: populatedOverviewJSON, encoding: .utf8)!.replacingOccurrences(of: "\"startClassHourNumber\":\"2\"", with: "\"startClassHourNumber\":1").utf8)
        let nativeIntegerOverview = try! decoder.decode(OrbitSchoolHubV2OverviewResponse.self, from: nativeIntegerOverviewJSON).overview
        precondition(nativeIntegerOverview.upcomingExams[0].startClassHourNumber == 1)
        let timetableJSON = Data("""
        {"timetable":{"state":"READY","freshness":{"state":"READY","sourceStates":{"timetable":"READY"},"observedAt":"2026-10-19T21:00:48.207Z","source":"schulmanager","fingerprint":"abc"},"startDayKey":"2026-11-02","entries":[{"id":"lesson-1","dayKey":"2026-11-02","localDate":"2026-11-02","lessonIndex":1,"subject":"Mathematik","teacher":null,"room":null,"group":null,"groupName":null,"startsAt":"08:00:00","endsAt":"08:45:00","startsAtLocal":"08:00:00","endsAtLocal":"08:45:00","classHourNumber":"1","isCancelled":false,"originalLessonCount":1,"teachers":[],"groups":[],"status":null,"kind":null,"source":"schulmanager","sourceFingerprint":"lesson-fp","observedAt":"2026-10-19T21:00:48.207Z"}]}}
        """.utf8)
        let timetable = try! decoder.decode(OrbitSchoolHubV2TimetableResponse.self, from: timetableJSON).timetable
        precondition(timetable.entries.count == 1 && timetable.entries[0].classHourNumber == 1 && timetable.entries[0].observedAt != nil)

        // The deployed serializer also accepts native JSON integers.
        let nativeIntegerTimetableJSON = Data(String(data: timetableJSON, encoding: .utf8)!.replacingOccurrences(of: "\"classHourNumber\":\"1\"", with: "\"classHourNumber\":2").utf8)
        let nativeIntegerTimetable = try! decoder.decode(OrbitSchoolHubV2TimetableResponse.self, from: nativeIntegerTimetableJSON).timetable
        precondition(nativeIntegerTimetable.entries[0].classHourNumber == 2)

        // Missing and null optional lesson-hour fields remain nil.
        let missingHourExamJSON = Data(String(data: examJSON, encoding: .utf8)!.replacingOccurrences(of: "\"startClassHourNumber\":\"1\",", with: "").utf8)
        let missingHourExam = try! decoder.decode(OrbitSchoolHubV2ExamsResponse.self, from: missingHourExamJSON)
        precondition(missingHourExam.exams[0].startClassHourNumber == nil)

        func mustRejectOverview(_ value: String) {
            let malformed = Data(String(data: populatedOverviewJSON, encoding: .utf8)!.replacingOccurrences(of: "\"startClassHourNumber\":\"2\"", with: "\"startClassHourNumber\":\(value)").utf8)
            precondition((try? decoder.decode(OrbitSchoolHubV2OverviewResponse.self, from: malformed)) == nil)
        }
        mustRejectOverview("\"abc\"")
        mustRejectOverview("\"1.5\"")
        mustRejectOverview("1.5")
        mustRejectOverview("true")
        mustRejectOverview("\"999999999999999999999999999999\"")
        precondition(SchoolHubLogic.addDays(7, to: "2026-11-02") == "2026-11-09")

        // EX-03: the API rejects windows > 31 days, so the 56-day exam horizon is split into contiguous windows.
        let examWindows = SchoolHubLogic.windows(from: "2026-11-02", days: 56)
        precondition(examWindows.count == 2 && examWindows[0].from == "2026-11-02" && examWindows[0].to == "2026-11-30" && examWindows[1].from == "2026-11-30" && examWindows[1].to == "2026-12-28")
        for window in examWindows { precondition(SchoolHubLogic.daysBetween(window.from, window.to) <= 31) }
        precondition(SchoolHubLogic.windows(from: "2026-12-14", days: 56).last?.to == "2027-02-08")
        precondition(SchoolHubLogic.windows(from: "2026-11-02", days: 10).count == 1 && SchoolHubLogic.windows(from: "2026-11-02", days: 0).isEmpty)
        // ISO week / year boundary used for exam grouping and week navigation
        precondition(SchoolHubLogic.isoWeek(of: "2026-12-28") == "2026-W53" && SchoolHubLogic.isoWeek(of: "2027-01-04") == "2027-W01")
        precondition(SchoolHubLogic.addDays(-7, to: "2027-01-04") == "2026-12-28")
        precondition(SchoolHubLogic.timetableMonthLabel(dayKeys: (0..<5).compactMap { SchoolHubLogic.addDays($0, to: "2026-11-02") }) == "листопад", "month comes from the selected weekdays")
        precondition(SchoolHubLogic.timetableMonthLabel(dayKeys: (0..<5).compactMap { SchoolHubLogic.addDays($0, to: "2026-11-30") }) == "листопад / грудень", "month transition is represented")
        precondition(SchoolHubLogic.timetableMonthLabel(dayKeys: (0..<5).compactMap { SchoolHubLogic.addDays($0, to: "2026-12-28") }) == "грудень 2026 / січень 2027", "year transition includes both years")
        precondition(SchoolHubLogic.timetableMonthLabel(dayKeys: ["bad"]) == nil, "invalid day keys do not invent a month")
        // TT-04: compact labels never invent data and stay short
        precondition(SchoolHubLogic.subjectAbbreviation("Mathematik") == "Mat" && SchoolHubLogic.subjectAbbreviation("Kunst") == "Kun" && SchoolHubLogic.subjectAbbreviation("Bio") == "Bio")
        precondition(SchoolHubLogic.subjectAbbreviation("Religion Evangelisch") == "RE" && SchoolHubLogic.subjectAbbreviation("  ") == "—")
        // Multiple lessons in one slot are all decoded and kept
        let doubleSlotJSON = Data("""
        {"timetable":{"state":"READY","freshness":{"state":"READY","sourceStates":{"timetable":"READY"},"observedAt":"2026-10-19T21:00:48.207Z","source":"schulmanager","fingerprint":"abc"},"startDayKey":"2026-11-02","entries":[{"id":"a","dayKey":"2026-11-02","localDate":"2026-11-02","lessonIndex":2,"subject":"Englisch","teacher":null,"room":"B1","group":null,"groupName":null,"startsAt":null,"endsAt":null,"startsAtLocal":"08:50","endsAtLocal":"09:35","classHourNumber":2,"isCancelled":false,"originalLessonCount":1,"teachers":[],"groups":[],"status":null,"kind":null,"source":"schulmanager","sourceFingerprint":null,"observedAt":null},{"id":"b","dayKey":"2026-11-02","localDate":"2026-11-02","lessonIndex":2,"subject":"Französisch","teacher":null,"room":"B2","group":null,"groupName":null,"startsAt":null,"endsAt":null,"startsAtLocal":"08:50","endsAtLocal":"09:35","classHourNumber":2,"isCancelled":true,"originalLessonCount":1,"teachers":[],"groups":[],"status":null,"kind":null,"source":"schulmanager","sourceFingerprint":null,"observedAt":null}],"coverage":{"state":"READY_WITH_DATA","rowCount":2,"sourceStatus":"READY","sourceFingerprint":null,"successfulSyncAt":"2026-11-05T05:00:00.000Z","observedAt":"2026-11-05T05:00:00.000Z","errorCode":null,"startDayKey":"2026-11-02","endDayKey":"2026-11-09"}}}
        """.utf8)
        let doubleSlot = try! decoder.decode(OrbitSchoolHubV2TimetableResponse.self, from: doubleSlotJSON).timetable
        precondition(doubleSlot.entries.filter { $0.localDate == "2026-11-02" && $0.lessonIndex == 2 }.count == 2 && doubleSlot.coverage?.state == "READY_WITH_DATA")
        precondition(doubleSlot.entries.filter { $0.localDate == "2026-11-02" }.count == 2, "multiple decoded lessons remain present for one weekday")
        precondition(SchoolHubLogic.timetableEntries(doubleSlot.entries, weekStart: "2026-11-02", localDate: { $0.localDate }).count == 2, "genuine decoded Monday rows map into the selected Mon-Fri week")
        precondition(SchoolHubLogic.timetableEntries(doubleSlot.entries, weekStart: "2026-11-09", localDate: { $0.localDate }).isEmpty, "rows from another week do not create a blank selected-week grid")
        let fiveDayWidth = SchoolHubLogic.timetableColumnWidth(totalWidth: 390, axisWidth: 38, gap: 3)
        precondition(32 + 38 + 5 * 3 + 5 * fiveDayWidth == 390, "five populated cell outer frames share the header width budget and fit a 390pt viewport")
        precondition(SchoolHubLogic.timetableGridHeight(rowHeights: [48, 90]) == 190, "grid container includes its header, both row bodies and row spacing")
        precondition(SchoolHubLogic.date(fromDayKey: "2026-02-31") == nil, "invalid exam civil dates cannot normalize into another month")

        // Independent loading: one failed endpoint must not fail the whole hub
        precondition(!SchoolHubLogic.isHubWideFailure(overview: nil, exams: nil, timetable: nil))
        precondition(!SchoolHubLogic.isHubWideFailure(overview: 503, exams: nil, timetable: nil))
        precondition(!SchoolHubLogic.isHubWideFailure(overview: 503, exams: nil, timetable: 0))
        precondition(!SchoolHubLogic.isHubWideFailure(overview: nil, exams: 400, timetable: nil))
        precondition(!SchoolHubLogic.isHubWideFailure(overview: nil, exams: nil, timetable: 503))
        precondition(!SchoolHubLogic.isHubWideFailure(overview: 503, exams: 400, timetable: nil))
        precondition(SchoolHubLogic.isHubWideFailure(overview: 503, exams: 400, timetable: 0))
        precondition(SchoolHubLogic.isHubWideFailure(overview: nil, exams: 401, timetable: nil))
        precondition(SchoolHubLogic.isHubWideFailure(overview: nil, exams: nil, timetable: 403))

        // Translation states: pending/failed/original-only/ready are distinct and honest.
        precondition(SchoolTranslationPlaceholder.isPending(translation: nil, status: "pending"))
        precondition(SchoolTranslationPlaceholder.isPending(translation: "  ", status: nil))
        precondition(!SchoolTranslationPlaceholder.isPending(translation: nil, status: "failed"))
        precondition(!SchoolTranslationPlaceholder.isPending(translation: nil, status: "original_only"))
        precondition(!SchoolTranslationPlaceholder.isPending(translation: "Переклад", status: "pending"))
        precondition(SchoolTranslationPlaceholder.message(translation: "Переклад", status: "ready") == nil)
        precondition(SchoolTranslationPlaceholder.message(translation: nil, status: "pending")?.contains("готується") == true)
        precondition(SchoolTranslationPlaceholder.message(translation: nil, status: "failed")?.contains("Не вдалося") == true)
        precondition(SchoolTranslationPlaceholder.message(translation: nil, status: "original_only")?.contains("немає тексту") == true)
        precondition(!SchoolTranslationPlaceholder.isPending(translation: nil, status: "body_pending"))
        precondition(SchoolTranslationPlaceholder.message(translation: nil, status: "body_pending")?.contains("не отримано") == true)
        precondition(SchoolTranslationPlaceholder.message(translation: nil, status: nil)?.contains("недоступний") == true)

        // Tasks filter: owner order Всі → Відкриті → Завершені, default Всі.
        precondition(Routes05TaskFilter.allCases.map(\.title) == ["Всі", "Відкриті", "Завершені"], "task filter order")
        precondition(Routes05TaskFilter.defaultFilter == .all && Routes05TaskFilter.allCases.first == .all, "task filter default")
        var taskCounts = SchoolTaskCounts(); taskCounts.open = 3; taskCounts.completed = 2
        precondition(Routes05TaskFilter.open.count(taskCounts) == 3 && Routes05TaskFilter.completed.count(taskCounts) == 2 && Routes05TaskFilter.all.count(taskCounts) == 5, "task filter counts unchanged")

        // School class comes only from the response (never a global constant): absent -> nil, present -> trimmed value, key aliases accepted.
        func classOf(_ extra: String) -> String? {
            let json = Data("""
            {"overview":{"state":"READY","freshness":{"state":"READY","sourceStates":{},"observedAt":null,"source":"schulmanager","fingerprint":null},"sourceStates":{},"profileTitle":null,"todayDayKey":"2026-10-19","upcomingExams":[],"projects":[]\(extra)}}
            """.utf8)
            return try! decoder.decode(OrbitSchoolHubV2OverviewResponse.self, from: json).overview.schoolClass
        }
        precondition(classOf("") == nil, "no class in payload -> no class (no hardcoded fallback)")
        precondition(classOf(",\"schoolClass\":\" 5F \"") == "5F", "schoolClass trimmed")
        precondition(classOf(",\"className\":\"7A\"") == "7A", "className alias")
        precondition(classOf(",\"schoolClass\":\"  \"") == nil, "blank class ignored")

        // Schulmanager source link: specific letter / thread when ids are numeric, home otherwise, nil for other sources.
        precondition(OrbitSchoolSourceLink.url(source: "schulmanager", type: "letter", externalId: "123456")?.absoluteString == "https://login.schulmanager-online.de/#/modules/letters/view/view/123456", "letter deep link")
        precondition(OrbitSchoolSourceLink.url(source: "Schulmanager", type: "message", externalId: "9", subscriptionId: "77")?.absoluteString == "https://login.schulmanager-online.de/#/modules/messenger/messages/77", "message thread link")
        precondition(OrbitSchoolSourceLink.url(source: "schulmanager", type: "letter", externalId: "12/../x") == OrbitSchoolSourceLink.schulmanagerHome, "non-numeric id falls back to home")
        precondition(OrbitSchoolSourceLink.url(source: "schulmanager", type: "message", externalId: "9", subscriptionId: nil) == OrbitSchoolSourceLink.schulmanagerHome, "message without subscription -> home")
        precondition(OrbitSchoolSourceLink.url(source: "orbit", type: "letter", externalId: "1") == nil && OrbitSchoolSourceLink.url(source: "") == nil, "no link for other sources")

        // Planned execution date: Orbit-owned override of the grouping date; the school's deadline is preserved.
        precondition(SchoolHubLogic.planningDayKey("2026-11-18") == "2026-11-18", "plain day key")
        precondition(SchoolHubLogic.planningDayKey("2026-11-18T00:00:00.000Z") == "2026-11-18", "ISO planning date -> day key")
        precondition(SchoolHubLogic.planningDayKey("2026-13-40") == nil && SchoolHubLogic.planningDayKey("x") == nil && SchoolHubLogic.planningDayKey(nil) == nil && SchoolHubLogic.planningDayKey("") == nil, "invalid planning dates ignored")
        let withPlan = SchoolHubLogic.effectiveDue(dueAt: "2026-11-20T08:00:00+01:00", allDay: false, planningDate: "2026-11-18")
        precondition(withPlan.dueAt == "2026-11-18" && withPlan.allDay && withPlan.schoolDueAt == "2026-11-20T08:00:00+01:00" && withPlan.schoolAllDay == false, "planned date overrides, school deadline preserved")
        let noPlan = SchoolHubLogic.effectiveDue(dueAt: "2026-11-20", allDay: true, planningDate: nil)
        precondition(noPlan.dueAt == "2026-11-20" && noPlan.allDay && noPlan.schoolDueAt == nil, "no planning date -> unchanged")
        var planTask = SchoolHubTask(id: "i1:k1", title: "t", action: nil, dueAt: withPlan.dueAt, allDay: withPlan.allDay, importance: nil, target: nil, confidence: nil, reason: nil, sourceItemId: "i1")
        planTask.planningDate = "2026-11-18T00:00:00.000Z"; planTask.schoolDueAt = withPlan.schoolDueAt; planTask.schoolDueAllDay = withPlan.schoolAllDay
        precondition(planTask.planningDayKey == "2026-11-18" && planTask.schoolDeadlineAt == "2026-11-20T08:00:00+01:00" && planTask.schoolDeadlineAllDay == false, "school deadline accessor with a plan")
        let plain = SchoolHubTask(id: "i1:k2", title: "t", action: nil, dueAt: "2026-11-20", allDay: true, importance: nil, target: nil, confidence: nil, reason: nil, sourceItemId: "i1")
        precondition(plain.planningDayKey == nil && plain.schoolDeadlineAt == "2026-11-20" && plain.schoolDeadlineAllDay, "school deadline accessor without a plan")

        // Letter event <-> task link: matches the school deadline's civil day within the same letter only.
        let evDay = Date(timeIntervalSince1970: 1_795_996_800) // 2026-11-29T00:00:00Z... checked via key below
        let evKey = SchoolHubLogic.eventDayKey(startsAt: evDay, allDay: true)
        precondition(evKey != nil && evKey!.count == 10, "all-day event day key")
        precondition(SchoolHubLogic.eventDayKey(startsAt: nil, allDay: true) == nil, "no start -> no day")
        let linkedA = SchoolHubTask(id: "L1:k1", title: "a", action: nil, dueAt: evKey, allDay: true, importance: nil, target: nil, confidence: nil, reason: nil, sourceItemId: "L1")
        let otherLetter = SchoolHubTask(id: "L2:k1", title: "b", action: nil, dueAt: evKey, allDay: true, importance: nil, target: nil, confidence: nil, reason: nil, sourceItemId: "L2")
        let otherDay = SchoolHubTask(id: "L1:k2", title: "c", action: nil, dueAt: "2000-01-01", allDay: true, importance: nil, target: nil, confidence: nil, reason: nil, sourceItemId: "L1")
        var planned = SchoolHubTask(id: "L1:k3", title: "d", action: nil, dueAt: "2000-02-02", allDay: true, importance: nil, target: nil, confidence: nil, reason: nil, sourceItemId: "L1")
        planned.schoolDueAt = evKey; planned.schoolDueAllDay = true
        let links = SchoolHubLogic.linkedTasks(eventDay: evKey, sourceItemId: "L1", tasks: [linkedA, otherLetter, otherDay, planned])
        precondition(links.map(\.id) == ["L1:k1", "L1:k3"], "link by school deadline, same letter only, plan does not break it")
        precondition(SchoolHubLogic.linkedTasks(eventDay: nil, sourceItemId: "L1", tasks: [linkedA]).isEmpty, "no event day -> no link")

        let tA = SchoolHubTask(id: "L9:x1", title: "Підписати  оцінку", action: nil, dueAt: nil, allDay: true, importance: nil, target: nil, confidence: nil, reason: nil, sourceItemId: "L9")
        let tB = SchoolHubTask(id: "L9:x2", title: "Інша", action: nil, dueAt: nil, allDay: true, importance: nil, target: nil, confidence: nil, reason: nil, sourceItemId: "L9")
        precondition(SchoolHubLogic.matchByTitle(title: "підписати оцінку", among: [tA, tB])?.id == "L9:x1", "title fallback match")
        precondition(SchoolHubLogic.matchByTitle(title: "Інша", among: [tA, tB, tB]) == nil, "ambiguous title -> no match")
        precondition(SchoolHubLogic.matchByTitle(title: nil, among: [tA]) == nil && SchoolHubLogic.matchByTitle(title: "  ", among: [tA]) == nil, "empty title -> no match")

        // Refresh must not revoke access: cancellation is not a failure; transient errors keep an established capability.
        precondition(SchoolHubErrors.isCancellation(CancellationError()) && SchoolHubErrors.isCancellation(URLError(.cancelled)) && SchoolHubErrors.isCancellation(NSError(domain: NSURLErrorDomain, code: NSURLErrorCancelled)), "cancellation variants")
        precondition(!SchoolHubErrors.isCancellation(URLError(.notConnectedToInternet)) && !SchoolHubErrors.isCancellation(URLError(.timedOut)), "real network errors are failures")
        precondition(SchoolActionsCapability.afterFailure(current: .available, error: .networkFailure) == .available, "transient failure keeps write access")
        precondition(SchoolActionsCapability.afterFailure(current: .readOnly, error: .serverFailure) == .readOnly, "transient failure keeps read-only")
        precondition(SchoolActionsCapability.afterFailure(current: .available, error: .forbidden) == .forbidden && SchoolActionsCapability.afterFailure(current: .available, error: .unauthorized) == .unauthorized && SchoolActionsCapability.afterFailure(current: .readOnly, error: .unavailable) == .unavailable, "definite refusals apply")
        precondition(SchoolActionsCapability.afterFailure(current: .unknown, error: .networkFailure) == .networkFailure, "no established capability -> failure shown")
        precondition(SchoolHubLogic.keepsLastActionList(after: .networkFailure, loadedOnce: true) && !SchoolHubLogic.keepsLastActionList(after: .networkFailure, loadedOnce: false) && !SchoolHubLogic.keepsLastActionList(after: .forbidden, loadedOnce: true), "keep last list only for transient + loaded before")
        var supersedeGate = SchoolHubLoadGate()
        supersedeGate.advance(); precondition(supersedeGate.token() == nil, "no scope -> no token")
        supersedeGate.reset(to: "p|own"); let t1 = supersedeGate.token(); supersedeGate.advance(); precondition(!supersedeGate.accepts(t1) && supersedeGate.accepts(supersedeGate.token()), "newer load supersedes older token")

        // Exams for the whole school year (issue #375): Aug 1 ... next Aug 1 (exclusive), spring belongs to the year that started the previous August.
        precondition(SchoolHubLogic.schoolYearWindow(containing: "2026-11-18")?.from == "2026-08-01" && SchoolHubLogic.schoolYearWindow(containing: "2026-11-18")?.to == "2027-08-01")
        precondition(SchoolHubLogic.schoolYearWindow(containing: "2027-03-10")?.from == "2026-08-01")
        precondition(SchoolHubLogic.schoolYearWindow(containing: "2027-08-02")?.from == "2027-08-01")
        precondition(SchoolHubLogic.schoolYearWindow(containing: "garbage") == nil)

        // Homework OCR matching is a text-only hint; ambiguity stays with parent review.
        precondition(SchoolHomeworkTextMatcher.similarity("Mathematik: Bücher S. 10", "mathematik bucher s 10") == 1, "case and diacritics normalize")
        precondition(SchoolHomeworkTextMatcher.similarity("Mathe Buch Seite 10", "Seite 10 · Mathe Buch") == 1, "word order and punctuation do not change identity")
        precondition(SchoolHomeworkTextMatcher.similarity("Vokabeln lernen", "Mathematik Aufgaben rechnen") == 0, "unrelated homework does not match")
        precondition(SchoolHomeworkTextMatcher.similarity("", "Mathematik") == 0, "empty OCR never matches")

        let handwritingRegion = SchoolHomeworkOCRRegion(minX: 0.2, minY: 0.3, width: 0.4, height: 0.03)
        let rawHandwriting = SchoolHomeworkOCRLine(id: 1, text: "S.40/41 lesen", confidence: 0.72, region: handwritingRegion)
        let correctedHandwriting = SchoolHomeworkOCRLine(id: 1, text: "S.40/41 lesen", confidence: 0.88, region: handwritingRegion)
        let agreedHandwriting = SchoolHomeworkOCRCorroborator.merge([rawHandwriting], [correctedHandwriting])
        precondition(agreedHandwriting.count == 1 && agreedHandwriting[0].confidence == 0.88, "matching local German OCR passes corroborate a handwriting line")
        let disagreeingHandwriting = SchoolHomeworkOCRLine(id: 1, text: "S.40/41 leben", confidence: 0.93, region: handwritingRegion)
        let cautiousHandwriting = SchoolHomeworkOCRCorroborator.merge([rawHandwriting], [disagreeingHandwriting])
        precondition(cautiousHandwriting.count == 1 && cautiousHandwriting[0].confidence <= 0.54, "disagreeing handwriting passes always require parent review")
        precondition(cautiousHandwriting[0].sourceText == "S.40/41 lesen" && cautiousHandwriting[0].alternateText == "S.40/41 leben", "the primary local OCR and alternate reading stay separate for parent review")
        let pageMultiRow = homeworkOCR(100, "joined page observation", x: 0.17, y: 0.22, confidence: 0.82, width: 0.70, height: 0.10)
        let focusedUpperRow = homeworkOCR(101, "first focused row", x: 0.19, y: 0.27, confidence: 0.80, width: 0.66, height: 0.018)
        let focusedLowerRow = homeworkOCR(102, "second focused row", x: 0.19, y: 0.245, confidence: 0.78, width: 0.66, height: 0.018)
        let preservedPage = SchoolHomeworkOCRReconciler.merge(pageLines: [pageMultiRow], cellLines: [focusedUpperRow, focusedLowerRow])
        precondition(preservedPage.lines.contains(where: { $0.id == pageMultiRow.id }) && preservedPage.pageLinesPreserved == 1 && preservedPage.overlapPairsReconciled == 0, "overlapping row crops cannot discard a broad full-page observation")
        let sameGeometryCell = homeworkOCR(103, "joined page observation", x: 0.17, y: 0.22, confidence: 0.9, width: 0.70, height: 0.10)
        let corroboratedPage = SchoolHomeworkOCRReconciler.merge(pageLines: [pageMultiRow], cellLines: [sameGeometryCell])
        precondition(corroboratedPage.lines.count == 1 && corroboratedPage.overlapPairsReconciled == 1 && corroboratedPage.lines[0].confidence == 0.9, "a same-geometry matching cell observation safely corroborates a page line")
        let uncertainCell = homeworkOCR(104, "different reading", x: 0.17, y: 0.22, confidence: 0.95, width: 0.70, height: 0.10)
        let differingPage = SchoolHomeworkOCRReconciler.merge(pageLines: [pageMultiRow], cellLines: [uncertainCell])
        precondition(differingPage.lines.count == 1 && differingPage.lines[0].confidence <= 0.54 && differingPage.lines[0].sourceText == "joined page observation" && differingPage.lines[0].alternateText == "different reading", "overlapping OCR disagreement remains a parent-review alternative")
        let alternateTextPage = SchoolHomeworkDiaryAnalyzer.analyze([
            homeworkOCR(2, "18.11.2026", x: 0.12, y: 0.40, width: 0.12),
            homeworkOCR(3, "BI", x: 0.08, y: 0.30, width: 0.06),
            cautiousHandwriting[0]
        ])
        precondition(alternateTextPage.entries.first?.originalOCRText == "S.40/41 lesen" && alternateTextPage.entries.first?.ocrAlternatives == ["S.40/41 leben"] && alternateTextPage.entries.first?.needsReview == true, "review card keeps the source transcript separate from the uncertain local correction")

        // German diary layout: week/date headers partition the page, subject-column labels attach to nearby assignment rows.
        let diary = SchoolHomeworkDiaryAnalyzer.analyze([
            homeworkOCR(0, "47. Kalenderwoche", x: 0.12, y: 0.94),
            homeworkOCR(1, "16.11.26", x: 0.17, y: 0.82, width: 0.12),
            homeworkOCR(2, "M", x: 0.08, y: 0.74, width: 0.05),
            homeworkOCR(3, "HA: Wochenplan BN 2–4 (5)", x: 0.22, y: 0.74, width: 0.44),
            homeworkOCR(4, "18.11.26", x: 0.17, y: 0.59, width: 0.12),
            homeworkOCR(5, "BI", x: 0.08, y: 0.50, width: 0.06),
            homeworkOCR(6, "HA S. 40/41 lesen", x: 0.22, y: 0.50, width: 0.30),
            homeworkOCR(7, "bis 20.11.2026", x: 0.22, y: 0.474, width: 0.24),
            homeworkOCR(8, "D", x: 0.08, y: 0.41, width: 0.05),
            homeworkOCR(9, "Vokabeln üben", x: 0.22, y: 0.41, width: 0.26)
        ])
        precondition(diary.calendarWeek == 47 && diary.schoolYear == "2026/2027", "week and German school year are derived from the page")
        precondition(diary.entries.count == 3, "multiple dated subject rows become individual candidates")
        let mathEntry = diary.entries.first { $0.subject == "Mathematik" }
        precondition(mathEntry?.lessonDate == "2026-11-16" && mathEntry?.assignmentText.contains("Wochenplan") == true, "date and subject-column match the assignment")
        let biologyEntry = diary.entries.first { $0.subject == "Biologie" }
        precondition(biologyEntry?.lessonDate == "2026-11-18" && biologyEntry?.dueDate == "2026-11-20", "explicit bis date is separate from lesson date")
        precondition(diary.entries.first { $0.subject == "Deutsch" }?.dueDate == nil, "no deadline is invented when the text has none")

        // Re-photographing the same page links an exact same-day/same-subject task; date or subject mismatch cannot win on text alone.
        let existing = [
            SchoolHomeworkMatchRecord(id: "previous-photo", subject: "Mathematik", assignmentText: "Wochenplan BN 2–4 (5)", lessonDate: "2026-11-16", sourcePageKey: "2026/2027|47|h30"),
            SchoolHomeworkMatchRecord(id: "other-day", subject: "Mathematik", assignmentText: "Wochenplan BN 2–4 (5)", lessonDate: "2026-11-17", sourcePageKey: "2026/2027|47|h30")
        ]
        let repeated = SchoolHomeworkDiaryAnalyzer.match(mathEntry!, against: existing, pageKey: "2026/2027|47|h30")
        precondition(repeated.kind == .same && repeated.matchedRecordID == "previous-photo", "repeat from the same page is not duplicated")
        var differentDay = mathEntry!
        differentDay = SchoolHomeworkDiaryEntry(id: differentDay.id, subject: differentDay.subject, assignmentText: differentDay.assignmentText, lessonDate: "2026-11-18", dueDate: nil, sourceLineIDs: differentDay.sourceLineIDs, sourceRegion: differentDay.sourceRegion, confidence: differentDay.confidence, needsReview: false, reviewReason: nil)
        precondition(SchoolHomeworkDiaryAnalyzer.match(differentDay, against: existing, pageKey: "2026/2027|47|h30").kind == .new, "same text on a different date remains a new candidate")
        let supplemental = SchoolHomeworkDiaryEntry(id: 99, subject: "Biologie", assignmentText: "Vokabeln lernen Seite 12", lessonDate: "2026-11-18", dueDate: nil, sourceLineIDs: [99], sourceRegion: SchoolHomeworkOCRRegion(minX: 0.2, minY: 0.3, width: 0.3, height: 0.02), confidence: ["assignmentText": 0.95, "subject": 0.9, "lessonDate": 0.9], needsReview: false, reviewReason: nil)
        precondition(SchoolHomeworkDiaryAnalyzer.match(supplemental, against: existing).kind == .new, "new addition on a previously photographed date is preserved")

        let poorOCR = SchoolHomeworkDiaryAnalyzer.analyze([
            homeworkOCR(20, "Kalenderwoche 47", x: 0.1, y: 0.9),
            homeworkOCR(21, "16.11.26", x: 0.17, y: 0.8, width: 0.12),
            homeworkOCR(22, "?", x: 0.08, y: 0.7, confidence: 0.2, width: 0.04),
            homeworkOCR(23, "??? 2?4", x: 0.22, y: 0.7, confidence: 0.22, width: 0.2)
        ])
        precondition(poorOCR.entries.first?.needsReview == true, "low-confidence handwriting is held for review")
        precondition(poorOCR.entries.first?.subject == nil, "unrecognized abbreviation is not expanded or guessed")
        precondition(SchoolHomeworkDiaryAnalyzer.match(poorOCR.entries.first!, against: existing).kind == .uncertain, "poor OCR never auto-classifies")

        // Sanitized regression based on the photographed KW 47 stacked-day page (no photo or
        // school-specific wording is checked in). The following day's date is slightly nearer
        // the assignment column in X, so vertical block ownership must win over X proximity.
        let photographedPage = SchoolHomeworkDiaryAnalyzer.analyze([
            homeworkOCR(40, "KW 47", x: 0.12, y: 0.94),
            homeworkOCR(41, "17.11.2026", x: 0.12, y: 0.58, width: 0.12),
            homeworkOCR(42, "P", x: 0.27, y: 0.48, width: 0.04),
            homeworkOCR(43, "Read chapter 3", x: 0.24, y: 0.48, width: 0.25),
            homeworkOCR(44, "18.11.2026", x: 0.20, y: 0.31, width: 0.12),
            homeworkOCR(45, "Mittwoch", x: 0.72, y: 0.31, width: 0.10),
            homeworkOCR(46, "BI", x: 0.08, y: 0.265, width: 0.06),
            homeworkOCR(47, "HA: S. 40/41 lesen", x: 0.17, y: 0.265, width: 0.40),
            homeworkOCR(48, "3ib 18.11:2026", x: 0.17, y: 0.235, width: 0.22),
            homeworkOCR(49, "BI", x: 0.08, y: 0.235, width: 0.06),
            homeworkOCR(54, "D", x: 0.08, y: 0.20, width: 0.05),
            homeworkOCR(55, "Read the next chapter", x: 0.17, y: 0.20, width: 0.32)
        ])
        let mondayRegression = photographedPage.entries.first { $0.assignmentText.contains("chapter") }
        precondition(mondayRegression?.lessonDate == "2026-11-17", "stacked day block cannot inherit the next date because its X is closer")
        let diaryRegression = photographedPage.entries.first { $0.assignmentText.contains("S. 40/41") }
        precondition(diaryRegression?.lessonDate == "2026-11-18" && diaryRegression?.subject == "Biologie", "short subject abbreviation stays metadata in the correct day block")
        precondition(diaryRegression?.dueDate == "2026-11-18" && diaryRegression?.sourceLineIDs.count == 2, "OCR-confused Bis plus colon date joins as an explicit deadline without entering assignment text")
        precondition(diaryRegression?.assignmentText.contains("18.11") == false && diaryRegression?.originalOCRText.contains("3ib 18.11:2026") == true, "clean task text and source OCR remain distinguishable")
        precondition(diaryRegression?.dueCueNeedsReview == true && diaryRegression?.needsReview == false, "corrected deadline cue is proposed separately and held for parent review without disabling duplicate matching")
        precondition((diaryRegression?.sourceRegion.minX ?? 1) < 0.1, "the review source region includes the subject column with both handwriting rows")
        precondition(photographedPage.entries.filter { $0.subject == "Biologie" }.count == 1, "repeated BI row label does not create a duplicate task")
        let nearbyDeutsch = photographedPage.entries.first { $0.assignmentText.contains("next chapter") }
        precondition(nearbyDeutsch?.subject == "Deutsch" && nearbyDeutsch?.lessonDate == "2026-11-18", "a distinct adjacent subject row keeps its own assignment")
        let repeatedBiology = SchoolHomeworkDiaryAnalyzer.match(diaryRegression!, against: [
            SchoolHomeworkMatchRecord(id: "biology-from-first-photo", subject: "Biologie", assignmentText: "HA S. 40/41 lesen", lessonDate: "2026-11-18", sourcePageKey: "2026/2027|47|h30")
        ], pageKey: "2026/2027|47|h30")
        precondition(repeatedBiology.kind == .same && repeatedBiology.matchedRecordID == "biology-from-first-photo", "repeat photo of the corrected subject/date remains a match")

        // Raw Vision failure from the latest device report: do not require successful
        // OCR of the `bis` phrase/date to discover the physical two-row BI continuation.
        let rawDiaryFailure = SchoolHomeworkDiaryAnalyzer.analyze([
            homeworkOCR(70, "17.11.2026", x: 0.12, y: 0.72, width: 0.12),
            homeworkOCR(71, "18.11.2026", x: 0.12, y: 0.52, width: 0.12),
            homeworkOCR(72, "BI", x: 0.08, y: 0.46, width: 0.06),
            homeworkOCR(73, "tesemn", x: 0.22, y: 0.46, confidence: 0.50, width: 0.24),
            homeworkOCR(74, "BI", x: 0.08, y: 0.43, width: 0.06),
            homeworkOCR(75, "3ib 18.11 :202 6", x: 0.22, y: 0.43, confidence: 0.50, width: 0.26)
        ])
        let rawBiology = rawDiaryFailure.entries.first
        precondition(rawDiaryFailure.entries.count == 1 && rawBiology?.subject == "Biologie", "raw repeated BI labels resolve to one Biology assignment")
        precondition(rawBiology?.lessonDate == "2026-11-18" && rawBiology?.dueDate == "2026-11-18", "raw split date remains a separate explicit due date within the 18 November block")
        precondition(rawBiology?.assignmentText == "tesemn" && !rawBiology!.assignmentText.contains("18.11"), "raw uncertain task text is preserved and deadline is excluded")
        precondition(rawBiology?.dueCueNeedsReview == true && rawBiology?.needsReview == true, "OCR correction and deadline stay parent-reviewable")
        precondition(rawBiology?.ocrAlternatives.contains("Можливе прочитання: lesen") == true, "German dictionary reading is suggested without replacing the raw text")
        precondition(rawBiology?.sourceLineIDs == [73, 75] && (rawBiology?.sourceRegion.minX ?? 1) < 0.1, "review crop includes both handwriting rows and the Fach column")

        // When full-page Vision misses later date headers, focused row OCR must
        // still surface the handwriting and subject without borrowing the only
        // recognized date from a different physical block.
        let incompleteHeaderPage = SchoolHomeworkDiaryAnalyzer.analyze([
            homeworkOCR(80, "16.11.2026", x: 0.12, y: 0.82, width: 0.12),
            homeworkOCR(81, "M", x: 0.08, y: 0.74, width: 0.05),
            homeworkOCR(82, "HA Wochenplan", x: 0.22, y: 0.74, width: 0.30),
            homeworkOCR(83, "BI", x: 0.08, y: 0.30, width: 0.06),
            homeworkOCR(84, "S.40/41 lesen", x: 0.22, y: 0.30, width: 0.30),
            homeworkOCR(85, "BI", x: 0.08, y: 0.27, width: 0.06),
            homeworkOCR(86, "bis 18.11.2026", x: 0.22, y: 0.27, width: 0.30)
        ])
        let incompleteHeaderBiology = incompleteHeaderPage.entries.first { $0.subject == "Biologie" }
        precondition(incompleteHeaderBiology?.assignmentText == "S.40/41 lesen" && incompleteHeaderBiology?.sourceLineIDs.count == 2, "a later subject task and its continuation survive a missing day header as one candidate")
        precondition(incompleteHeaderBiology?.lessonDate == nil && incompleteHeaderBiology?.dueDate == "2026-11-18" && incompleteHeaderBiology?.needsReview == true, "an uncertain day boundary does not misassign the only recognized date and stays reviewable")
        let noDateHeaderPage = SchoolHomeworkDiaryAnalyzer.analyze([
            homeworkOCR(87, "Fach", x: 0.05, y: 0.90, width: 0.06),
            homeworkOCR(88, "BI", x: 0.08, y: 0.60, width: 0.06),
            homeworkOCR(89, "S.40/41 lesen", x: 0.22, y: 0.60, width: 0.30)
        ])
        precondition(noDateHeaderPage.entries.first?.subject == "Biologie" && noDateHeaderPage.entries.first?.lessonDate == nil && noDateHeaderPage.entries.first?.needsReview == true, "when date headers are unreadable, Fach row geometry still yields an undated parent-review candidate")

        // Vision may return both physical handwriting rows as one tall box on
        // a full-page pass. Focused cell OCR should normally separate them;
        // this fallback regression ensures one merged observation still cannot
        // create two tasks or lose an explicit due date.
        let mergedVisionRow = SchoolHomeworkDiaryAnalyzer.analyze([
            homeworkOCR(80, "17.11.2026", x: 0.12, y: 0.72, width: 0.12),
            homeworkOCR(81, "18.11.2026", x: 0.12, y: 0.52, width: 0.12),
            homeworkOCR(82, "BI", x: 0.08, y: 0.46, width: 0.06),
            homeworkOCR(83, "tesemn\n3ib 18.11 :202 6", x: 0.22, y: 0.43, confidence: 0.50, width: 0.46, height: 0.055),
            homeworkOCR(84, "BI", x: 0.08, y: 0.43, width: 0.06)
        ])
        let mergedBiology = mergedVisionRow.entries.first
        precondition(mergedVisionRow.entries.count == 1 && mergedBiology?.subject == "Biologie", "a merged full-page Vision box stays one Biology assignment when Fach rows are available")
        precondition(mergedBiology?.lessonDate == "2026-11-18" && mergedBiology?.dueDate == "2026-11-18", "a merged box preserves lesson and explicit due date as separate fields")
        precondition(mergedBiology?.assignmentText == "tesemn" && mergedBiology?.needsReview == true, "merged raw German handwriting remains unchanged and requires parent review")

        let unreadableContinuationLabel = SchoolHomeworkDiaryAnalyzer.analyze([
            homeworkOCR(90, "17.11.2026", x: 0.12, y: 0.72, width: 0.12),
            homeworkOCR(91, "18.11.2026", x: 0.12, y: 0.52, width: 0.12),
            homeworkOCR(92, "BI", x: 0.08, y: 0.46, width: 0.06),
            homeworkOCR(93, "HA: S. 40/41 tesemn", x: 0.22, y: 0.46, confidence: 0.50, width: 0.34),
            homeworkOCR(94, "3ib 18.11 :202 6", x: 0.22, y: 0.43, confidence: 0.50, width: 0.26)
        ])
        let unreadableLabelBiology = unreadableContinuationLabel.entries.first
        precondition(unreadableContinuationLabel.entries.count == 1 && unreadableLabelBiology?.subject == "Biologie", "a missed repeated BI label does not split a continuation from the detected Biology row")
        precondition(unreadableLabelBiology?.dueDate == "2026-11-18" && unreadableLabelBiology?.needsReview == true, "deadline extraction is independent from repeated subject OCR and remains parent-reviewable")

        let unreadableHeaderPage = SchoolHomeworkDiaryAnalyzer.analyze([
            homeworkOCR(50, "17.11.2026", x: 0.12, y: 0.58, width: 0.12),
            homeworkOCR(51, "Mittwoch", x: 0.72, y: 0.31, width: 0.10),
            homeworkOCR(52, "BI", x: 0.08, y: 0.265, width: 0.05),
            homeworkOCR(53, "Prepare a short note", x: 0.24, y: 0.265, width: 0.32)
        ])
        precondition(unreadableHeaderPage.entries.first?.lessonDate == nil && unreadableHeaderPage.entries.first?.needsReview == true, "unreadable date block stops prior-day carryover and needs parent review")
        precondition(unreadableHeaderPage.entries.first?.assignmentText.contains("BI") == false, "subject abbreviation alone is never an assignment")

        // A real weekly page places dates in horizontal columns and subjects in shared horizontal rows.
        let columnDiary = SchoolHomeworkDiaryAnalyzer.analyze([
            homeworkOCR(30, "KW 47", x: 0.1, y: 0.94),
            homeworkOCR(31, "16.11.2026", x: 0.34, y: 0.88, width: 0.12),
            homeworkOCR(32, "17.11.2026", x: 0.69, y: 0.88, width: 0.12),
            homeworkOCR(33, "D", x: 0.07, y: 0.70, width: 0.05),
            homeworkOCR(34, "Lesen Seite 12", x: 0.34, y: 0.70, width: 0.20),
            homeworkOCR(35, "Vokabeln üben", x: 0.69, y: 0.70, width: 0.20)
        ])
        precondition(columnDiary.entries.count == 2, "two date columns yield separate entries in one subject row")
        precondition(columnDiary.entries.first(where: { $0.assignmentText.contains("Lesen") })?.lessonDate == "2026-11-16")
        precondition(columnDiary.entries.first(where: { $0.assignmentText.contains("Vokabeln") })?.lessonDate == "2026-11-17")

        // Exams page opens at the next exam: today or later, the latest past one when nothing is ahead; unparseable keys ignored; order of input irrelevant.
        precondition(SchoolHubLogic.examScrollTarget(dayKeys: ["2026-10-20", "2026-11-05", "2026-12-01", "2026-11-30"], todayKey: "2026-11-30") == "2026-11-30", "an exam today is the next exam")
        precondition(SchoolHubLogic.examScrollTarget(dayKeys: ["2026-12-15", "2026-12-01", "2026-10-20"], todayKey: "2026-11-30") == "2026-12-01", "first upcoming, not the first or the last in the list")
        precondition(SchoolHubLogic.examScrollTarget(dayKeys: ["2026-10-20", "2026-11-05"], todayKey: "2026-11-30") == "2026-11-05", "all past: the latest one, never an empty page")
        precondition(SchoolHubLogic.examScrollTarget(dayKeys: ["garbage", "2026-13-40", "2027-01-10"], todayKey: "2026-11-30") == "2027-01-10", "invalid keys are ignored")
        precondition(SchoolHubLogic.examScrollTarget(dayKeys: ["garbage"], todayKey: "2026-11-30") == nil && SchoolHubLogic.examScrollTarget(dayKeys: [], todayKey: "2026-11-30") == nil)
        precondition(SchoolHubLogic.examScrollTarget(dayKeys: ["2026-12-31", "2027-01-02"], todayKey: "2026-12-31") == "2026-12-31", "year boundary")
        precondition(SchoolHubLogic.isUpcomingExamDay("2026-11-30", todayKey: "2026-11-30") && SchoolHubLogic.isUpcomingExamDay("2026-12-01", todayKey: "2026-11-30"))
        precondition(!SchoolHubLogic.isUpcomingExamDay("2026-11-29", todayKey: "2026-11-30") && !SchoolHubLogic.isUpcomingExamDay("bad", todayKey: "2026-11-30"))

        // German grades: 16 values, a third per plus/minus, display with a typographic minus, mean of the valid ones only.
        precondition(SchoolExamGrade.scale.count == 16 && SchoolExamGrade.scale.first == "1+" && SchoolExamGrade.scale.last == "6")
        precondition(SchoolExamGrade.value("2+") == 1.7 && SchoolExamGrade.value("2") == 2.0 && SchoolExamGrade.value("2-") == 2.3 && SchoolExamGrade.value("1+") == 0.7 && SchoolExamGrade.value("6") == 6.0 && SchoolExamGrade.value("5-") == 5.3)
        for bad in ["", "7", "0", "2++", "A", "2,3", " 2"] { precondition(SchoolExamGrade.value(bad) == nil && !SchoolExamGrade.isValid(bad), "bad grade \(bad)") }
        precondition(SchoolExamGrade.scale.compactMap(SchoolExamGrade.value) == SchoolExamGrade.scale.compactMap(SchoolExamGrade.value).sorted(), "scale runs best to worst")
        precondition(SchoolExamGrade.display("2-") == "2\u{2212}" && SchoolExamGrade.display("3+") == "3+")
        precondition(SchoolExamGrade.average(["2", "3"]) == 2.5 && SchoolExamGrade.average(["1", "x", "2-"]) == 1.65 && SchoolExamGrade.average([]) == nil && SchoolExamGrade.average(["x"]) == nil)

        // Grade fields decode from the exams API (null/absent -> nil) and can be applied or cleared on a copy.
        let gradedJSON = Data(String(data: examJSON, encoding: .utf8)!.replacingOccurrences(of: "\"id\":\"e1\"", with: "\"id\":\"e1\",\"grade\":\"2+\",\"gradeValue\":1.7,\"gradedAt\":\"2026-11-30T09:00:00.000Z\"").utf8)
        let graded = try! decoder.decode(OrbitSchoolHubV2ExamsResponse.self, from: gradedJSON).exams[0]
        precondition(graded.grade == "2+" && graded.gradeValue == 1.7 && graded.gradedAt == "2026-11-30T09:00:00.000Z", "grade decodes")
        precondition(exams.exams[0].grade == nil && exams.exams[0].gradeValue == nil && exams.exams[0].gradedAt == nil, "an exam without a grade decodes as before")
        let nulled = Data(String(data: examJSON, encoding: .utf8)!.replacingOccurrences(of: "\"id\":\"e1\"", with: "\"id\":\"e1\",\"grade\":null,\"gradeValue\":null,\"gradedAt\":null").utf8)
        precondition(try! decoder.decode(OrbitSchoolHubV2ExamsResponse.self, from: nulled).exams[0].grade == nil, "explicit nulls decode")
        let regraded = exams.exams[0].withGrade("3-", value: 3.3, at: "2026-12-01T08:00:00.000Z")
        precondition(regraded.grade == "3-" && regraded.gradeValue == 3.3 && regraded.id == "e1" && regraded.subject == exams.exams[0].subject && regraded.dayKey == exams.exams[0].dayKey, "applying a grade keeps the exam")
        precondition(regraded.withGrade(nil, value: nil, at: nil).grade == nil, "clearing a grade")
        let movedJSON = Data(String(data: examJSON, encoding: .utf8)!.replacingOccurrences(of: "\"status\":null", with: "\"status\":\"moved\"").utf8)
        let movedExam = try! decoder.decode(OrbitSchoolHubV2ExamsResponse.self, from: movedJSON).exams[0]
        precondition(movedExam.isMovedOrRemoved && !exams.exams[0].isMovedOrRemoved, "status moved is flagged, a normal exam is not")
        let gradeResult = try! decoder.decode(OrbitSchoolExamGradeResult.self, from: Data("{\"examId\":\"e1\",\"grade\":null,\"gradeValue\":null,\"gradedAt\":null}".utf8))
        precondition(gradeResult.examId == "e1" && gradeResult.grade == nil)

        print("school hub logic tests passed")
    }
}
