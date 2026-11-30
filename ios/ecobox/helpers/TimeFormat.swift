import Foundation

// Formats as h:mm:ss or m:ss, but if under a minute (>0) returns "N segundos"
func formatHMS(_ time: TimeInterval) -> String {
    guard time.isFinite && time >= 0 else {
        return NSLocalizedString("0 segundos", comment: "zero seconds")
    }
    let total = Int(time.rounded())
    if total > 0 && total < 60 {
        if total == 1 {
            return NSLocalizedString("1 segundo", comment: "one second")
        } else {
            let format = NSLocalizedString("%d segundos", comment: "N seconds")
            return String(format: format, total)
        }
    }
    let hours = total / 3600
    let minutes = (total % 3600) / 60
    let seconds = total % 60
    if hours > 0 {
        let format = NSLocalizedString("%d horas, %02d minutos %02d segundos", comment: "hours, minutes, seconds")
        return String(format: format, hours, minutes, seconds)
    } else {
        let format = NSLocalizedString("%d minutos %02d segundos", comment: "minutes, seconds")
        return String(format: format, minutes, seconds)
    }
}

func formatHMSVisual(_ time: TimeInterval) -> String {
    guard time.isFinite && time >= 0 else {
        return NSLocalizedString("0 segundos", comment: "zero seconds")
    }
    let total = Int(time.rounded())
    if total > 0 && total < 60 {
        return "\(total)s"
    }
    let hours = total / 3600
    let minutes = (total % 3600) / 60
    let seconds = total % 60
    if hours > 0 {
        return String(format: "%d:%02d:%02d", hours, minutes, seconds)
    } else {
        return String(format: "%d:%02d", minutes, seconds)
    }
}

// Compact format like "3h05m" or "45m" for short displays
func formatHMSCompact(_ time: TimeInterval) -> String {
    guard time.isFinite && time >= 0 else { return "0s" }
    let total = Int(time.rounded())
    if total == 0 {
        return "0s"
    }
    if total < 60 {
        return "\(total)s"
    }
    let hours = total / 3600
    let minutes = (total % 3600) / 60
    if hours > 0 {
        return String(format: "%dh%02dm", hours, minutes)
    } else {
        return String(format: "%dm", minutes)
    }
}
