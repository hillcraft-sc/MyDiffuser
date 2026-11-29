import SwiftUI

/// Seven day circles in the order the calendar starts the week. Filled = the schedule runs that day.
struct DayChips: View {
    let selection: Set<Int>
    var onToggle: ((Int) -> Void)?                     // nil = display only

    var body: some View {
        HStack(spacing: 6) {
            ForEach(WeekSchedule.displayOrder(), id: \.self) { day in
                let on = selection.contains(day)
                let circle = Text(WeekSchedule.dayInitials[day])
                    .font(.footnote.weight(.semibold))
                    .frame(width: 34, height: 34)
                    .foregroundStyle(on ? Color.white : Color.primary)
                    .background(on ? Color.accentColor : Color.clear, in: Circle())
                    .overlay(Circle().strokeBorder(on ? Color.clear : Color.secondary.opacity(0.5), lineWidth: 1))
                if let onToggle {
                    Button { onToggle(day) } label: { circle }
                        .buttonStyle(.borderless)
                        .accessibilityLabel(WeekSchedule.fullDayNames[day])
                        .accessibilityAddTraits(on ? .isSelected : [])
                } else {
                    circle.accessibilityHidden(true)
                }
            }
        }
    }
}
