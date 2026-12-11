import HexplateCore
import SwiftUI

/// The plan segment inside Gym: how the week is scheduled (fixed weekdays or a loop) and the routines themselves.
struct PlanContent: View {
    @Environment(AppModel.self) private var model
    @Binding var path: NavigationPath
    @Binding var period: Stats.SummaryPeriod
    @State private var editingDay: WeekdayLink?
    @State private var confirmWeek = false
    @State private var deleting: AppModel.Routine?
    @State private var collapsedFolders: Set<String> = []
    @State private var unfiledCollapsed = false
    @State private var archivedExpanded = false
    @State private var showingNewFolder = false
    @State private var newFolderName = ""
    @State private var renamingFolder: RoutineOps.RoutineFolder?
    @State private var renameFolderName = ""
    @State private var deletingFolder: RoutineOps.RoutineFolder?

    private let modeOptions: [QuietInlineTabs<String>.Option] = [
        .init(value: "week", title: "Fixed Week"),
        .init(value: "rotation", title: "Rotation"),
    ]

    var body: some View {
        let mode = Schedule.scheduleMode(model.root)
        List {
            GymHeader(period: $period)

            Section {
                QuietInlineTabs(
                    label: "How you train",
                    options: modeOptions,
                    selection: Binding(get: { mode }, set: choose)
                )
                .padding(.vertical, -2)
            } footer: {
                Text(mode == "week"
                    ? "The same routines on the same weekdays, every week."
                    : "Routines in a loop. Whatever is next stays next until you train it, whatever the day.")
            }
            .bentoRowSurface()

            if mode == "week" { weekSection } else { loopSection }

            Section {
                let routines = model.routines
                let folders = model.routineFolders
                if folders.isEmpty {
                    ForEach(Array(routines.enumerated()), id: \.element.id) { index, routine in
                        routineRow(routine, in: routines, index: index, folders: folders)
                    }
                    .onMove { from, to in
                        moveRoutines(routines, from: from, to: to)
                    }
                } else {
                    ForEach(folders) { folder in
                        let folderRoutines = routines.filter { $0.folderId == folder.id }
                        DisclosureGroup(isExpanded: Binding(
                            get: { !collapsedFolders.contains(folder.id) },
                            set: { expanded in
                                if expanded { collapsedFolders.remove(folder.id) }
                                else { collapsedFolders.insert(folder.id) }
                            }
                        )) {
                            if folderRoutines.isEmpty {
                                Text("No routines in this folder")
                                    .font(.footnote)
                                    .foregroundStyle(Theme.Ink.tertiary)
                            } else {
                                ForEach(Array(folderRoutines.enumerated()), id: \.element.id) { index, routine in
                                    routineRow(routine, in: folderRoutines, index: index, folders: folders)
                                }
                                .onMove { from, to in
                                    moveRoutines(folderRoutines, from: from, to: to)
                                }
                            }
                        } label: {
                            HStack(spacing: 8) {
                                Image(systemName: "folder")
                                    .font(.callout.weight(.semibold))
                                    .foregroundStyle(.tint)
                                    .accessibilityHidden(true)
                                Text(folder.name)
                                    .font(.subheadline.weight(.semibold))
                                    .foregroundStyle(Theme.Ink.primary)
                                Spacer()
                                Text("\(folderRoutines.count)")
                                    .font(.caption.monospacedDigit())
                                    .foregroundStyle(Theme.Ink.tertiary)
                                Menu {
                                    Button("Rename folder", systemImage: "pencil") {
                                        renameFolderName = folder.name
                                        renamingFolder = folder
                                    }
                                    Button("Delete folder", systemImage: "trash", role: .destructive) {
                                        deletingFolder = folder
                                    }
                                } label: {
                                    Image(systemName: "ellipsis.circle")
                                        .font(.callout)
                                        .foregroundStyle(Theme.Ink.secondary)
                                        .padding(.leading, 4)
                                }
                                .buttonStyle(.plain)
                                .accessibilityLabel("Folder options")
                            }
                            .contextMenu {
                                Button("Rename folder", systemImage: "pencil") {
                                    renameFolderName = folder.name
                                    renamingFolder = folder
                                }
                                Button("Delete folder", systemImage: "trash", role: .destructive) {
                                    deletingFolder = folder
                                }
                            }
                        }
                    }

                    let unfiled = routines.filter { $0.folderId == nil }
                    if !unfiled.isEmpty {
                        DisclosureGroup(isExpanded: Binding(
                            get: { !unfiledCollapsed },
                            set: { unfiledCollapsed = !$0 }
                        )) {
                            ForEach(Array(unfiled.enumerated()), id: \.element.id) { index, routine in
                                routineRow(routine, in: unfiled, index: index, folders: folders)
                            }
                            .onMove { from, to in
                                moveRoutines(unfiled, from: from, to: to)
                            }
                        } label: {
                            HStack(spacing: 8) {
                                Image(systemName: "tray")
                                    .font(.callout.weight(.semibold))
                                    .foregroundStyle(Theme.Ink.secondary)
                                    .accessibilityHidden(true)
                                Text("Unfiled")
                                    .font(.subheadline.weight(.semibold))
                                    .foregroundStyle(Theme.Ink.secondary)
                                Spacer()
                                Text("\(unfiled.count)")
                                    .font(.caption.monospacedDigit())
                                    .foregroundStyle(Theme.Ink.tertiary)
                            }
                        }
                    }
                }
                Button("New routine", systemImage: "plus") { addRoutine() }
                if folders.count < RoutineOps.folderCountMax {
                    Button("New folder", systemImage: "folder.badge.plus") {
                        newFolderName = ""
                        showingNewFolder = true
                    }
                }
            } header: {
                Text("Routines").editorialHeader()
            } footer: {
                if model.routines.isEmpty { Text("No routines yet. Make one to start planning.") }
            }
            .bentoRowSurface()

            let archived = model.archivedRoutines
            if !archived.isEmpty {
                Section {
                    DisclosureGroup(isExpanded: $archivedExpanded) {
                        ForEach(archived) { routine in
                            NavigationLink(value: RoutineLink(id: routine.id)) {
                                HStack(spacing: 12) {
                                    Image(systemName: routine.symbol)
                                        .font(.callout.weight(.semibold))
                                        .foregroundStyle(Theme.Ink.secondary)
                                        .frame(width: 32, height: 32)
                                        .background(Theme.Surface.inset, in: RoundedRectangle(cornerRadius: 9, style: .continuous))
                                        .accessibilityHidden(true)

                                    VStack(alignment: .leading, spacing: 2) {
                                        Text(routine.name.isEmpty ? String(localized: "Untitled") : routine.name)
                                            .foregroundStyle(Theme.Ink.secondary)
                                        Text(routine.slots.count == 1 ? "1 exercise" : "\(routine.slots.count) exercises")
                                            .font(.subheadline)
                                            .foregroundStyle(Theme.Ink.tertiary)
                                    }
                                }
                                .padding(.vertical, 1)
                            }
                            .swipeActions(edge: .trailing, allowsFullSwipe: false) {
                                Button("Delete", systemImage: "trash", role: .destructive) { deleting = routine }
                                    .tint(Theme.destructive)
                                Button("Unarchive", systemImage: "arrow.uturn.backward") {
                                    model.change { RoutineOps.setRoutineArchived(&$0, id: routine.id, archived: false, today: model.today) }
                                }
                                .tint(.accentColor)
                            }
                            .contextMenu {
                                Button("Unarchive", systemImage: "arrow.uturn.backward") {
                                    model.change { RoutineOps.setRoutineArchived(&$0, id: routine.id, archived: false, today: model.today) }
                                }
                                Button("Delete", systemImage: "trash", role: .destructive) { deleting = routine }
                            }
                        }
                    } label: {
                        HStack(spacing: 8) {
                            Image(systemName: "archivebox")
                                .font(.callout.weight(.semibold))
                                .foregroundStyle(Theme.Ink.secondary)
                                .accessibilityHidden(true)
                            Text("Archived")
                                .font(.subheadline.weight(.semibold))
                                .foregroundStyle(Theme.Ink.secondary)
                            Spacer()
                            Text("\(archived.count)")
                                .font(.caption.monospacedDigit())
                                .foregroundStyle(Theme.Ink.tertiary)
                        }
                    }
                } footer: {
                    if archivedExpanded {
                        Text("Archiving removes it from your schedule; unarchiving does not add it back.")
                    }
                }
                .bentoRowSurface()
            }
        }
        .bentoListCanvas()
        .sheet(item: $editingDay) { WeekdaySheet(weekday: $0.weekday) }
        .confirmationDialog("Back to a fixed week?", isPresented: $confirmWeek, titleVisibility: .visible) {
            Button("Use Fixed Week") { model.change { Schedule.chooseFixedWeek(&$0, today: model.today) } }
        } message: {
            Text("The loop stops. Your weekdays stay as they are, and the loop is saved for later.")
        }
        .confirmationDialog("Delete routine?", isPresented: .init(get: { deleting != nil }, set: { if !$0 { deleting = nil } }), titleVisibility: .visible, presenting: deleting) { routine in
            Button("Delete", role: .destructive) { model.change { RoutineOps.deleteRoutine(&$0, id: routine.id) } }
        } message: { routine in
            Text("“\(routine.name)” and its exercises will be removed. Workouts you logged with it stay in History.")
        }
        .confirmationDialog("Delete folder?", isPresented: .init(get: { deletingFolder != nil }, set: { if !$0 { deletingFolder = nil } }), titleVisibility: .visible, presenting: deletingFolder) { folder in
            Button("Delete", role: .destructive) { model.change { RoutineOps.deleteFolder(&$0, id: folder.id) } }
        } message: { folder in
            Text("Routines in “\(folder.name)” will be moved to Unfiled. None of your routines or workouts will be deleted.")
        }
        .alert("New folder", isPresented: $showingNewFolder) {
            TextField("Folder name", text: $newFolderName)
            Button("Cancel", role: .cancel) {}
            Button("Create") {
                let name = newFolderName.trimmingCharacters(in: .whitespacesAndNewlines)
                if !name.isEmpty {
                    model.change { _ = RoutineOps.createFolder(&$0, name: name) }
                }
            }
        }
        .alert("Rename folder", isPresented: .init(get: { renamingFolder != nil }, set: { if !$0 { renamingFolder = nil } })) {
            TextField("Folder name", text: $renameFolderName)
            Button("Cancel", role: .cancel) { renamingFolder = nil }
            Button("Save") {
                if let folder = renamingFolder {
                    let name = renameFolderName.trimmingCharacters(in: .whitespacesAndNewlines)
                    if !name.isEmpty {
                        model.change { _ = RoutineOps.renameFolder(&$0, id: folder.id, name: name) }
                    }
                }
                renamingFolder = nil
            }
        }
    }

    @ViewBuilder
    private func routineRow(
        _ routine: AppModel.Routine,
        in list: [AppModel.Routine],
        index: Int,
        folders: [RoutineOps.RoutineFolder]
    ) -> some View {
        let canArchive = RoutineOps.canArchive(model.root, id: routine.id, today: model.today)
        NavigationLink(value: RoutineLink(id: routine.id)) {
            HStack(spacing: 12) {
                Image(systemName: routine.symbol)
                    .font(.callout.weight(.semibold))
                    .foregroundStyle(.tint)
                    .frame(width: 32, height: 32)
                    .background(Theme.Surface.inset, in: RoundedRectangle(cornerRadius: 9, style: .continuous))
                    .accessibilityHidden(true)

                VStack(alignment: .leading, spacing: 2) {
                    Text(routine.name.isEmpty ? String(localized: "Untitled") : routine.name)
                        .foregroundStyle(Theme.Ink.primary)
                    Text(routine.slots.count == 1 ? "1 exercise" : "\(routine.slots.count) exercises")
                        .font(.subheadline)
                        .foregroundStyle(Theme.Ink.secondary)
                }
            }
            .padding(.vertical, 1)
        }
        .swipeActions(edge: .trailing, allowsFullSwipe: false) {
            Button("Delete", systemImage: "trash", role: .destructive) { deleting = routine }
                .tint(Theme.destructive)
            if canArchive {
                Button("Archive", systemImage: "archivebox") {
                    model.change { RoutineOps.setRoutineArchived(&$0, id: routine.id, archived: true, today: model.today) }
                }
                .tint(.indigo)
            }
            if index < list.count - 1 {
                Button("Move down", systemImage: "chevron.down") {
                    moveRoutines(list, from: IndexSet(integer: index), to: index + 2)
                }
                .tint(.secondary)
            }
            if index > 0 {
                Button("Move up", systemImage: "chevron.up") {
                    moveRoutines(list, from: IndexSet(integer: index), to: index - 1)
                }
                .tint(.secondary)
            }
        }
        .contextMenu {
            if !folders.isEmpty {
                Menu("Move to folder", systemImage: "folder") {
                    Button {
                        model.change { RoutineOps.setRoutineFolder(&$0, routineId: routine.id, folderId: nil) }
                    } label: {
                        if routine.folderId == nil {
                            Label("Unfiled", systemImage: "checkmark")
                        } else {
                            Text("Unfiled")
                        }
                    }
                    ForEach(folders) { folder in
                        Button {
                            model.change { RoutineOps.setRoutineFolder(&$0, routineId: routine.id, folderId: folder.id) }
                        } label: {
                            if routine.folderId == folder.id {
                                Label(folder.name, systemImage: "checkmark")
                            } else {
                                Text(folder.name)
                            }
                        }
                    }
                }
            }
            Button("Archive", systemImage: "archivebox") {
                model.change { RoutineOps.setRoutineArchived(&$0, id: routine.id, archived: true, today: model.today) }
            }
            .disabled(!canArchive)
            Button("Delete", systemImage: "trash", role: .destructive) { deleting = routine }
        }
    }

    private func choose(_ mode: String) {
        if mode == "rotation" {
            model.change { Schedule.chooseRotation(&$0, today: model.today, now: model.now) }
        } else if Schedule.queue(model.root) != nil {
            confirmWeek = true     // leaving a running loop loses its progress: ask first
        } else {
            model.change { Schedule.chooseFixedWeek(&$0, today: model.today) }
        }
    }

    private func moveRoutines(_ visible: [AppModel.Routine], from: IndexSet, to: Int) {
        let visibleIds = visible.map(\.id)
        model.change { s in
            RoutineOps.moveRoutines(&s, visibleIds: visibleIds, from: from, to: to)
        }
    }

    private func addRoutine() {
        let id = RoutineOps.newId()
        model.change { s in
            s["routines"] = .array((s["routines"]?.arrayValue ?? []) + [.object(RoutineOps.newRoutine(id: id, name: "New routine"))])
        }
        path.append(RoutineLink(id: id))
    }

    // MARK: Fixed week

    private var weekSection: some View {
        let first = model.root["weekStart"] == .number(0) ? 0 : 1
        return Section {
            ForEach((0..<7).map { (first + $0) % 7 }, id: \.self) { weekday in
                Button { editingDay = WeekdayLink(weekday: weekday) } label: {
                    let names = Self.routineIds(model.root, weekday: weekday).compactMap { model.routine($0)?.name }
                    HStack {
                        Text(Self.weekdayName(weekday))
                            .foregroundStyle(Theme.Ink.primary)
                        Spacer()
                        Text(names.isEmpty ? String(localized: "Rest day") : names.joined(separator: " + "))
                            .foregroundStyle(names.isEmpty ? Theme.Ink.tertiary : Theme.Ink.secondary)
                            .multilineTextAlignment(.trailing)
                        Image(systemName: "chevron.right")
                            .font(.footnote.weight(.semibold))
                            .foregroundStyle(Theme.Ink.tertiary)
                            .accessibilityHidden(true)
                    }
                    .contentShape(.rect)
                }
                .buttonStyle(.plain)
            }
        } header: {
            Text("Your weekly routine").editorialHeader()
        } footer: {
            Text("Want two routines on one day? Tap the day and pick both.")
        }
        .bentoRowSurface()
    }

    static func weekdayName(_ weekday: Int) -> String {
        var calendar = Calendar(identifier: .gregorian)
        calendar.locale = Theme.locale
        return calendar.standaloneWeekdaySymbols[weekday % 7]
    }

    /// The routines a weekday holds, as stored (a single id or a list), that still exist.
    static func routineIds(_ root: [String: JSONValue], weekday: Int) -> [String] {
        let slot = root["week"]?.object?[String(weekday)]
        let ids = slot?.stringValue.map { [$0] } ?? (slot?.arrayValue ?? []).compactMap(\.stringValue)
        let known = Set((root["routines"]?.arrayValue ?? []).compactMap { $0.object?["id"]?.stringValue })
        return ids.filter(known.contains)
    }

    // MARK: The loop

    @ViewBuilder private var loopSection: some View {
        let sequence = Schedule.sequence(model.root)
        Section {
            if Schedule.queueRecovery(model.root) {
                Text("This rotation couldn’t be read. Another device may have written it.")
                    .foregroundStyle(.secondary)
            }
            ForEach(Array(sequence.enumerated()), id: \.offset) { index, id in
                Group {
                    if id == Schedule.rest {
                        Label("Rest day", systemImage: "moon.fill").foregroundStyle(.secondary)
                    } else if let routine = model.routine(id) {
                        Label { Text(routine.name) } icon: { Image(systemName: routine.symbol).foregroundStyle(.tint) }
                    }
                }
                .swipeActions(edge: .trailing, allowsFullSwipe: false) {
                    Button("Delete", systemImage: "trash", role: .destructive) {
                        var next = sequence
                        next.remove(at: index)
                        saveLoop(next)
                    }
                    .tint(Theme.destructive)
                    if index < sequence.count - 1 {
                        Button("Move down", systemImage: "chevron.down") {
                            var next = sequence
                            next.move(fromOffsets: IndexSet(integer: index), toOffset: index + 2)
                            saveLoop(next)
                        }
                        .tint(.secondary)
                    }
                    if index > 0 {
                        Button("Move up", systemImage: "chevron.up") {
                            var next = sequence
                            next.move(fromOffsets: IndexSet(integer: index), toOffset: index - 1)
                            saveLoop(next)
                        }
                        .tint(.secondary)
                    }
                }
            }
            .onMove { from, to in
                var next = sequence
                next.move(fromOffsets: from, toOffset: to)
                saveLoop(next)
            }
            Menu("Add to the rotation", systemImage: "plus") {
                ForEach(model.routines) { routine in
                    Button(routine.name) { saveLoop(sequence + [routine.id]) }
                }
                if sequence.contains(where: { $0 != Schedule.rest }) {
                    Divider()
                    Button("Rest day", systemImage: "moon") { saveLoop(sequence + [Schedule.rest]) }
                }
            }
            .disabled(model.routines.isEmpty)
        } header: {
            Text("The loop").editorialHeader()
        } footer: {
            if sequence.isEmpty {
                Text("No rotation yet. Add routines in the order you want to train them. The first one you haven’t logged stays up next.")
            } else if let view = Schedule.queueView(model.root, today: model.today) {
                Text(view.waiting && Day.date(view.startsOn) != nil
                    ? String(localized: "Next round starts \(Day.date(view.startsOn)!.formatted(.dateTime.weekday(.wide).day().month().locale(Theme.locale))).")
                    : "\(view.items.count - view.remaining.count) of \(view.items.count) done this round. Swipe to take one out.")
            }
        }
        .bentoRowSurface()

        if !sequence.isEmpty {
            Section {
                Button("Start the loop over") {
                    model.change { Schedule.startNewPass(&$0, today: model.today, now: model.now) }
                }
            } footer: {
                Text("Trained out of order? The round starts again from the top and only counts what you log from now.")
            }
            .bentoRowSurface()
        }
    }

    /// Every edit of the loop is saved at once and keeps the running round in step.
    private func saveLoop(_ next: [String]) {
        model.change { s in
            if next.contains(where: { $0 != Schedule.rest }) {
                let label = s["queue"]?.object?["label"]?.stringValue ?? s["rotation"]?.object?["label"]?.stringValue ?? ""
                Schedule.saveRotation(&s, ids: next, label: label, today: model.today, now: model.now, newId: { RoutineOps.newId() })
            } else {
                // Nothing left to train: the round stops and the loop is kept, empty.
                Schedule.stopPass(&s, today: model.today)
                if var rotation = s["rotation"]?.object {
                    rotation["sequence"] = .array([])
                    s["rotation"] = .object(rotation)
                }
            }
        }
    }
}

struct RoutineLink: Hashable { let id: String }
private struct WeekdayLink: Identifiable { let weekday: Int; var id: Int { weekday } }

/// Which routines a weekday holds. Each tap is saved at once.
private struct WeekdaySheet: View {
    @Environment(AppModel.self) private var model
    @Environment(\.dismiss) private var dismiss
    let weekday: Int

    var body: some View {
        let chosen = PlanContent.routineIds(model.root, weekday: weekday)
        NavigationStack {
            List {
                Section {
                    ForEach(model.routines) { routine in
                        Button { toggle(routine.id, in: chosen) } label: {
                            HStack {
                                Label { Text(routine.name) } icon: { Image(systemName: routine.symbol).foregroundStyle(.tint) }
                                Spacer()
                                if chosen.contains(routine.id) {
                                    Image(systemName: "checkmark").fontWeight(.semibold).foregroundStyle(.tint)
                                }
                            }
                            .contentShape(.rect)
                        }
                        .buttonStyle(.plain)
                        .accessibilityAddTraits(chosen.contains(routine.id) ? .isSelected : [])
                    }
                } footer: {
                    Text(model.routines.isEmpty ? "Make a routine first, then plan it here." : "Nothing ticked is a rest day.")
                }
                if !chosen.isEmpty {
                    Button("Rest day", systemImage: "moon") { save([]) }
                }
            }
            .navigationTitle(PlanContent.weekdayName(weekday))
            .navigationBarTitleDisplayMode(.inline)
            .toolbar { ToolbarItem(placement: .confirmationAction) { Button("Done") { dismiss() } } }
        }
        .presentationDetents([.medium, .large])
    }

    private func toggle(_ id: String, in chosen: [String]) {
        save(chosen.contains(id) ? chosen.filter { $0 != id } : chosen + [id])
    }

    /// A day with nothing loses its key; a day never holds an empty list.
    private func save(_ ids: [String]) {
        model.change { s in
            var week = s["week"]?.object ?? [:]
            week[String(weekday)] = ids.isEmpty ? nil : .array(ids.map(JSONValue.string))
            s["week"] = .object(week)
        }
    }
}
