import AgentLocalization
import Foundation
import ClaudeProfilesCore

/// `percent` in ProfileUsage is Claude's *used* share; everything shown here
/// is the *remaining* share. An expired window has reset since Claude last
/// looked, so the account is back to 100%.
extension ProfileUsage.Window {
    var remainingPercent: Int { remainingPercent(at: Date()) }

    func remainingPercent(at now: Date) -> Int {
        expired(at: now) ? 100 : max(0, min(100, 100 - Int(percent)))
    }
}

extension ProfileUsage {
    /// Remaining share of the 5-hour window.
    var fiveHourRemaining: Int? { fiveHour?.remainingPercent }

    var tooltip: String {
        let rel = RelativeDateTimeFormatter()
        rel.locale = L10n.locale
        var lines: [String] = []
        func line(_ name: String, _ w: Window?) {
            guard let w else { return }
            var text = L10n.tr("%@: %d%% left", name, w.remainingPercent)
            if !w.expired, let resetsAt = w.resetsAt {
                text = L10n.tr("%@ — resets %@", text, rel.localizedString(for: resetsAt, relativeTo: Date()))
            }
            lines.append(text)
        }
        line(L10n.tr("Session (5h)"), fiveHour)
        line(L10n.tr("Week"), sevenDay)
        lines.append(L10n.tr("From Claude's own last check, %@", rel.localizedString(for: asOf, relativeTo: Date())))
        return lines.joined(separator: "\n")
    }
}
