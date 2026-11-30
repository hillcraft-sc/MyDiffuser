import SwiftUI

/// The schedules, like alarms: each card is a set of times, a spray cycle, and the days it runs on.
/// Works over Wi-Fi or Bluetooth, and shows the last schedule seen when neither is available.
struct ScheduleTab: View {
    let model: AppModel
    @State private var controller = ScheduleController()
    @State private var cached: WeekSchedule? = ScheduleCache.load()
    @State private var request: EditorRequest?

    /// Which schedule to edit and whether it is new, as ONE value so the two can never disagree.
    private struct EditorRequest: Identifiable {
        let entry: ScheduleEntry
        let isNew: Bool
        var id: String { entry.id }
    }

    var body: some View {
        let source = model.scheduleSource
        let live = source.weekSchedule
        let week = live ?? cached
        let plan = week.map(WeekPlan.init)
        let canEdit = model.isReachable && live != nil
        NavigationStack {
            List {
                statusSection(live: live)
                if let plan {
                    Section {
                        if plan.entries.isEmpty {
                            Text("No schedules yet. The diffuser only runs when you switch it on. Tap + to add one.").foregroundStyle(.secondary)
                        }
                        ForEach(plan.entries) { entry in
                            card(entry, plan: plan, canEdit: canEdit, source: source)
                        }
                        .onDelete { offsets in
                            guard canEdit else { return }
                            var updated = plan
                            for index in offsets { updated.remove(plan.entries[index]) }
                            commit(updated, source: source)
                        }
                    } header: { Text("Schedules") } footer: {
                        if !plan.entries.isEmpty { Text("Tap a schedule to change it. Swipe it to delete it.") }
                    }
                }
                saveStateSection
            }
            .navigationTitle("Schedule")
            .toolbar {
                ToolbarItem(placement: .topBarTrailing) {
                    Button { request = EditorRequest(entry: .newEntry(avoiding: plan), isNew: true) } label: { Image(systemName: "plus") }
                        .disabled(!canEdit).accessibilityLabel("Add a schedule")
                }
            }
            .sheet(item: $request) { request in
                if let plan {
                    EntryEditorSheet(original: request.entry, isNew: request.isNew, plan: plan, canEdit: canEdit) { saved in
                        var updated = plan; updated.replace(request.isNew ? nil : request.entry, with: saved); commit(updated, source: source)
                    } onDelete: {
                        var updated = plan; updated.remove(request.entry); commit(updated, source: source)
                    }
                }
            }
            .onAppear { source.requestSchedule(); controller.clear(); applyLaunchArguments(plan: plan) }
            .onChange(of: live) {
                DebugLog.log("schedule tab: live changed (nil=\(live == nil))")
                if let live, !model.isDemo { model.rememberSchedule(live); cached = live }
            }
            .refreshable { source.requestSchedule() }
        }
    }

    // MARK: Pieces

    private func card(_ entry: ScheduleEntry, plan: WeekPlan, canEdit: Bool, source: any ScheduleSource) -> some View {
        HStack(alignment: .top) {
            VStack(alignment: .leading, spacing: 8) {
                Text(entry.timeText).font(.title3.weight(.semibold)).lineLimit(1).minimumScaleFactor(0.6)
                DayChips(selection: entry.days)
                VStack(alignment: .leading, spacing: 2) {
                    Text(entry.daysText).font(.footnote.weight(.medium))
                    Text(entry.cycleText).font(.footnote).foregroundStyle(.secondary)
                }
            }
            .contentShape(Rectangle())
            .onTapGesture { request = EditorRequest(entry: entry, isNew: false) }
            .accessibilityElement(children: .combine)
            .accessibilityAddTraits(.isButton)
            .accessibilityHint("Edit this schedule")
            Spacer(minLength: 8)
            Toggle("On", isOn: Binding(get: { entry.isEnabled }, set: { on in toggle(entry, on, plan: plan, source: source) })).labelsHidden()
                .disabled(!canEdit)
        }
        .padding(.vertical, 4)
        .opacity(entry.isEnabled ? 1 : 0.6)
    }

    private func toggle(_ entry: ScheduleEntry, _ on: Bool, plan: WeekPlan, source: any ScheduleSource) {
        var changed = entry; changed.isEnabled = on
        let problems = plan.issues(for: changed, replacing: entry)
        if !problems.isEmpty { controller.fail(problems[0]); return }
        var updated = plan; updated.replace(entry, with: changed)
        commit(updated, source: source)
    }

    private func commit(_ plan: WeekPlan, source: any ScheduleSource) {
        Task { await controller.commit(plan, via: source) }
    }

    @ViewBuilder private func statusSection(live: WeekSchedule?) -> some View {
        Section {
            if model.isDemo {
                Label("Demo: a pretend diffuser", systemImage: "play.circle.fill").foregroundStyle(Brand.accent)
            } else if model.isReachable, live != nil {
                Label("Up to date, using \(model.route == .wifi ? "Wi-Fi" : "Bluetooth")", systemImage: model.route == .wifi ? "wifi" : "dot.radiowaves.left.and.right")
                    .foregroundStyle(Brand.accent)
            } else if model.isReachable {
                HStack { ProgressView(); Text(model.scheduleSource.waitingHint).foregroundStyle(.secondary) }
            } else {
                Label(cached == nil ? "Not connected to the diffuser yet." : "Not connected. This is the last schedule seen; connect to change it.",
                      systemImage: "exclamationmark.triangle").foregroundStyle(.orange)
            }
        }
    }

    @ViewBuilder private var saveStateSection: some View {
        switch controller.state {
        case .idle: EmptyView()
        case .saving(let step, let total):
            Section { HStack { ProgressView(); Text(total > 1 ? "Saving and checking with the diffuser… (\(step) of \(total))" : "Saving and checking with the diffuser…") } }
        case .saved:
            Section { Label("Saved. The diffuser confirmed it.", systemImage: "checkmark.circle.fill").foregroundStyle(Brand.accent) }
        case .failed(let message):
            Section { Label(message, systemImage: "exclamationmark.triangle.fill").foregroundStyle(.orange) }
        }
    }

    private func applyLaunchArguments(plan: WeekPlan?) {
        #if DEBUG
        let args = ProcessInfo.processInfo.arguments
        if args.contains("-newSchedule"), request == nil { request = EditorRequest(entry: .newEntry(avoiding: plan), isNew: true) }
        if args.contains("-editFirst"), request == nil, let first = plan?.entries.first { request = EditorRequest(entry: first, isNew: false) }
        #endif
    }
}
