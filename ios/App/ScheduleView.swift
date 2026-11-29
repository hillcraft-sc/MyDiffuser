import SwiftUI

/// Edit a day's five time slots: when each runs, and how long it sprays and pauses. Saving reads the schedule back to confirm.
struct ScheduleView: View {
    let controller: DiffuserController
    @State private var selectedDay = Calendar.current.component(.weekday, from: Date()) == 1 ? 6 : Calendar.current.component(.weekday, from: Date()) - 2
    @State private var draft: DaySchedule?
    @State private var dirty = false

    var body: some View {
        List {
            Section {
                Picker("Day", selection: $selectedDay) {
                    ForEach(0..<WeekSchedule.dayCount, id: \.self) { Text(WeekSchedule.dayNames[$0]).tag($0) }
                }
                .pickerStyle(.segmented)
            } footer: {
                Text("Spray is how long it sprays each cycle; pause is the wait before the next spray.")
            }

            if let draft {
                ForEach(draft.slots.indices, id: \.self) { index in slotSection(index, slot: draft.slots[index]) }
                saveSection
            } else {
                Section { HStack { ProgressView(); Text("Reading the schedule…").foregroundStyle(.secondary) } }
            }
        }
        .navigationTitle("Schedule")
        .navigationBarTitleDisplayMode(.inline)
        .onAppear { loadDraft(); controller.clearSaveResult(); controller.requestSchedule() }
        .onChange(of: selectedDay) { loadDraft() }
        .onChange(of: controller.status.schedule) { if !dirty { loadDraft() } }
        .onChange(of: controller.saveResult) { if controller.saveResult == .saved { loadDraft() } }
    }

    // MARK: Pieces

    private func slotSection(_ index: Int, slot: ScheduleSlot) -> some View {
        Section("Slot \(index + 1)") {
            Toggle("On", isOn: binding(index, \.isEnabled))
            DatePicker("From", selection: timeBinding(index, hour: \.startHour, minute: \.startMinute), displayedComponents: .hourAndMinute)
            DatePicker("Until", selection: timeBinding(index, hour: \.endHour, minute: \.endMinute), displayedComponents: .hourAndMinute)
            Stepper("Spray: \(slot.spraySeconds) s", value: binding(index, \.spraySeconds), in: 1...300)
            Stepper("Pause: \(slot.pauseSeconds) s", value: binding(index, \.pauseSeconds), in: 1...3600, step: 5)
        }
    }

    private var saveSection: some View {
        Section {
            Button("Save for \(WeekSchedule.dayNames[selectedDay])") { save(mask: WeekSchedule.mask(forDay: selectedDay)) }
            Button("Save these slots for all days") { save(mask: WeekSchedule.allDaysMask) }
            Button("Discard changes", role: .destructive) { loadDraft() }.disabled(!dirty)
            switch controller.saveResult {
            case .saving: HStack { ProgressView(); Text("Saving…") }
            case .saved: Label("Saved. The diffuser confirmed it.", systemImage: "checkmark.circle.fill").foregroundStyle(.green)
            case .failed(let message): Label(message, systemImage: "exclamationmark.triangle.fill").foregroundStyle(.orange)
            case nil: EmptyView()
            }
        } footer: {
            Text("Day order is confirmed on the device for Tuesday and Sunday; the other days follow the same pattern.")
        }
    }

    // MARK: Draft handling

    private func loadDraft() {
        guard let week = controller.status.schedule else { draft = nil; return }
        draft = week.days[selectedDay]; dirty = false
    }

    private func save(mask: UInt8) {
        guard let draft else { return }
        controller.saveSchedule(draft, dayMask: mask)
        dirty = false
    }

    private func binding<T>(_ index: Int, _ keyPath: WritableKeyPath<ScheduleSlot, T>) -> Binding<T> {
        Binding(get: { draft![keyPath: \DaySchedule.slots[index]]  [keyPath: keyPath] },
                set: { draft![keyPath: \DaySchedule.slots[index]][keyPath: keyPath] = $0; dirty = true; controller.clearSaveResult() })
    }

    private func timeBinding(_ index: Int, hour: WritableKeyPath<ScheduleSlot, Int>, minute: WritableKeyPath<ScheduleSlot, Int>) -> Binding<Date> {
        Binding(
            get: {
                let slot = draft![keyPath: \DaySchedule.slots[index]]
                return Calendar.current.date(bySettingHour: slot[keyPath: hour], minute: slot[keyPath: minute], second: 0, of: Date()) ?? Date()
            },
            set: { date in
                let parts = Calendar.current.dateComponents([.hour, .minute], from: date)
                draft![keyPath: \DaySchedule.slots[index]][keyPath: hour] = parts.hour ?? 0
                draft![keyPath: \DaySchedule.slots[index]][keyPath: minute] = parts.minute ?? 0
                dirty = true; controller.clearSaveResult()
            })
    }
}
