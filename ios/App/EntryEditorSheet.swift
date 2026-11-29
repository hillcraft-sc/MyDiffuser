import SwiftUI

/// Create or change one schedule: when it runs, on which days, and how it sprays.
struct EntryEditorSheet: View {
    let original: ScheduleEntry
    let isNew: Bool
    let plan: WeekPlan
    let canEdit: Bool
    let onSave: (ScheduleEntry) -> Void
    let onDelete: () -> Void

    @Environment(\.dismiss) private var dismiss
    @State private var draft: ScheduleEntry
    @State private var confirmDelete = false

    init(original: ScheduleEntry, isNew: Bool, plan: WeekPlan, canEdit: Bool, onSave: @escaping (ScheduleEntry) -> Void, onDelete: @escaping () -> Void) {
        self.original = original; self.isNew = isNew; self.plan = plan; self.canEdit = canEdit; self.onSave = onSave; self.onDelete = onDelete
        _draft = State(initialValue: original)
    }

    private var issues: [String] {
        plan.issues(for: draft, replacing: isNew ? nil : original)
    }
    private var canSave: Bool { canEdit && issues.isEmpty && (isNew || draft != original) }

    var body: some View {
        NavigationStack {
            Form {
                if !canEdit {
                    Section { Label("Connect to the diffuser to change schedules.", systemImage: "exclamationmark.triangle").foregroundStyle(.orange) }
                }

                Section("Time") {
                    DatePicker("From", selection: timeBinding(\.startMinutes), displayedComponents: .hourAndMinute)
                    DatePicker("Until", selection: timeBinding(\.endMinutes), displayedComponents: .hourAndMinute)
                }

                Section {
                    DayChips(selection: draft.days) { day in
                        if draft.days.contains(day) { draft.days.remove(day) } else { draft.days.insert(day) }
                    }
                    .frame(maxWidth: .infinity)
                    HStack {
                        quick("Every day", Set(0..<7))
                        quick("Weekdays", WeekSchedule.weekdayIndexes)
                        quick("Weekends", WeekSchedule.weekendIndexes)
                    }
                } header: { Text("Days") } footer: { Text("Runs on: \(draft.daysText)") }

                Section {
                    cycleRow("Spray for", $draft.spraySeconds, range: 1...max(60, draft.spraySeconds), step: 1)
                    cycleRow("Then rest for", $draft.pauseSeconds, range: 5...max(900, draft.pauseSeconds), step: 5)
                } header: { Text("How it sprays") } footer: { Text("During the times above, the diffuser sprays, rests, and repeats.") }

                Section { Toggle("This schedule is on", isOn: $draft.isEnabled) }

                if !issues.isEmpty {
                    Section { ForEach(issues, id: \.self) { Label($0, systemImage: "exclamationmark.triangle.fill").foregroundStyle(.orange).font(.footnote) } }
                }

                if !isNew {
                    Section {
                        Button("Delete this schedule", role: .destructive) { confirmDelete = true }
                            .buttonStyle(.borderless).disabled(!canEdit)
                    }
                }
            }
            .navigationTitle(isNew ? "New schedule" : "Edit schedule")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) { Button("Cancel") { dismiss() } }
                ToolbarItem(placement: .confirmationAction) { Button("Save") { onSave(draft); dismiss() }.disabled(!canSave) }
            }
            .confirmationDialog("Delete this schedule?", isPresented: $confirmDelete, titleVisibility: .visible) {
                Button("Delete", role: .destructive) { onDelete(); dismiss() }
            }
        }
        .presentationDetents([.large])
    }

    // MARK: Pieces

    private func quick(_ title: String, _ days: Set<Int>) -> some View {
        Button(action: { draft.days = days }) { Text(title).lineLimit(1).minimumScaleFactor(0.75).frame(maxWidth: .infinity) }
            .buttonStyle(.bordered).controlSize(.small)
    }

    private func cycleRow(_ title: String, _ value: Binding<Int>, range: ClosedRange<Int>, step: Int) -> some View {
        VStack(alignment: .leading, spacing: 2) {
            HStack {
                Text(title)
                Spacer()
                Text(TimeText.duration(seconds: value.wrappedValue)).foregroundStyle(.secondary).monospacedDigit()
            }
            HStack {
                Slider(value: Binding(get: { Double(value.wrappedValue) }, set: { value.wrappedValue = Int($0.rounded()) }),
                       in: Double(range.lowerBound)...Double(range.upperBound), step: Double(step))
                Stepper("", value: value, in: 1...3600, step: step).labelsHidden().fixedSize()
            }
        }
    }

    private func timeBinding(_ keyPath: WritableKeyPath<ScheduleEntry, Int>) -> Binding<Date> {
        Binding(
            get: { Calendar.current.date(bySettingHour: draft[keyPath: keyPath] / 60, minute: draft[keyPath: keyPath] % 60, second: 0, of: Date()) ?? Date() },
            set: { date in
                let parts = Calendar.current.dateComponents([.hour, .minute], from: date)
                draft[keyPath: keyPath] = (parts.hour ?? 0) * 60 + (parts.minute ?? 0)
            })
    }
}
