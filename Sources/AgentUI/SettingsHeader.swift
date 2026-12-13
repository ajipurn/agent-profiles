import AgentLocalization
import SwiftUI

/// A provider's mark in its brand color on a soft wash of that color:
/// pane headers, the Menu Bar pane's picker and About.
public struct ProviderBadge: View {
    let style: ProviderStyle
    let size: CGFloat

    public init(_ style: ProviderStyle, size: CGFloat = 20) {
        self.style = style
        self.size = size
    }

    public var body: some View {
        let shape = RoundedRectangle(cornerRadius: size * 0.28, style: .continuous)
        ProviderLogo(style, size: (size * 0.56).rounded())
            .foregroundStyle(style.accent)
            .frame(width: size, height: size)
            .background(shape.fill(style.accent.opacity(0.14)))
            .overlay(shape.strokeBorder(style.accent.opacity(0.22), lineWidth: max(0.5, size / 48)))
    }
}

/// A limit as a ring filled by its remaining share (or used share, when
/// Settings says so), in the color its pace earns.
public struct UsageRing: View {
    let limit: UsageLimit?
    let lineWidth: CGFloat
    let showsLabel: Bool
    /// Replaces the pace color, for a ring on a colored background (a
    /// selected sidebar row).
    let tint: Color?
    @AppStorage(UsageDisplay.showsUsedKey) private var showsUsed = false

    public init(_ limit: UsageLimit?, lineWidth: CGFloat = 5, showsLabel: Bool = true, tint: Color? = nil) {
        self.limit = limit
        self.lineWidth = lineWidth
        self.showsLabel = showsLabel
        self.tint = tint
    }

    public var body: some View {
        let remaining = limit?.remaining
        let value = remaining.map { showsUsed ? 100 - $0 : $0 } ?? 0
        let share = min(max(value / 100, 0), 1)
        let color = tint ?? limit.map { UsageTint.color($0.pace().verdict) } ?? .secondary
        ZStack {
            Circle()
                .stroke(tint.map { $0.opacity(0.3) } ?? PanelColors.track, lineWidth: lineWidth)
            Circle()
                .trim(from: 0, to: share)
                .stroke(color.gradient, style: StrokeStyle(lineWidth: lineWidth, lineCap: .round))
                .rotationEffect(.degrees(-90))
                .animation(.smooth(duration: 0.4), value: share)
            if showsLabel {
                Text(UsageFormat.compact(remaining, showsUsed: showsUsed))
                    .environment(\.layoutDirection, .leftToRight)
                    .font(.system(size: 12, weight: .semibold, design: .rounded))
                    .monospacedDigit()
                    .minimumScaleFactor(0.6)
                    .lineLimit(1)
                    .padding(lineWidth + 2)
            }
        }
        .padding(lineWidth / 2)
        .accessibilityElement()
        .accessibilityLabel(limit.map { "\($0.fullTitle): \(UsageFormat.share($0, showsUsed: showsUsed))" } ?? L10n.tr("No data"))
    }
}

/// The top of a provider's Settings pane: a card tinted with the brand
/// color, holding the mark, name, one line of state, an optional control
/// (a switch), and the main limits as rings.
public struct ProviderHero<Accessory: View>: View {
    let style: ProviderStyle
    let subtitle: String?
    let limits: [UsageLimit]
    /// Shown instead of the rings: "No limit", "Loading usage…".
    let note: String?
    /// "Updated 3m ago", under the rings.
    let footnote: String?
    let refresh: (() -> Void)?
    let accessory: Accessory
    @AppStorage(UsageDisplay.resetClockKey) private var resetAsClock = false
    @AppStorage(UsageDisplay.showsUsedKey) private var showsUsed = false

    public init(_ style: ProviderStyle, subtitle: String?, limits: [UsageLimit] = [], note: String? = nil,
                footnote: String? = nil, refresh: (() -> Void)? = nil, @ViewBuilder accessory: () -> Accessory) {
        self.style = style
        self.subtitle = subtitle
        self.limits = limits
        self.note = note
        self.footnote = footnote
        self.refresh = refresh
        self.accessory = accessory()
    }

    public var body: some View {
        VStack(alignment: .leading, spacing: 16) {
            HStack(spacing: 14) {
                ProviderBadge(style, size: 52)
                VStack(alignment: .leading, spacing: 3) {
                    Text(style.name)
                        .font(.title2.weight(.semibold))
                    if let subtitle {
                        Text(subtitle)
                            .font(.callout)
                            .foregroundStyle(.secondary)
                            .lineLimit(2)
                            .truncationMode(.middle)
                    }
                }
                Spacer(minLength: 8)
                accessory
            }
            if !limits.isEmpty {
                // Countdowns move with the clock, not just the model.
                TimelineView(.periodic(from: .now, by: 30)) { _ in
                    HStack(spacing: 10) {
                        ForEach(limits.prefix(3)) { limit in
                            tile(limit)
                        }
                    }
                }
            } else if let note {
                Text(note)
                    .font(.callout)
                    .foregroundStyle(.secondary)
                    .padding(.horizontal, 12)
                    .padding(.vertical, 10)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .background(tileBackground)
            }
            if footnote != nil || refresh != nil {
                HStack(spacing: 8) {
                    if let footnote {
                        Text(footnote)
                            .font(.caption)
                            .foregroundStyle(.secondary)
                    }
                    Spacer()
                    if let refresh {
                        Button(action: refresh) {
                            Label(L10n.tr("Refresh"), systemImage: "arrow.clockwise")
                        }
                        .controlSize(.small)
                    }
                }
            }
        }
        .padding(18)
        .modifier(HeroBackground(tint: style.accent))
    }

    private func tile(_ limit: UsageLimit) -> some View {
        HStack(spacing: 10) {
            UsageRing(limit, lineWidth: 5)
                .frame(width: 50, height: 50)
            VStack(alignment: .leading, spacing: 2) {
                Text(limit.displayTitle)
                    .font(.subheadline.weight(.medium))
                    .lineLimit(1)
                if let group = limit.group {
                    Text(L10n.tr(group))
                        .font(.caption2)
                        .foregroundStyle(.secondary)
                        .lineLimit(1)
                }
                Text(UsageFormat.resetText(limit.resetsAt, clock: resetAsClock)
                     ?? UsageFormat.share(limit, showsUsed: showsUsed))
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .lineLimit(1)
            }
            Spacer(minLength: 0)
        }
        .padding(10)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(tileBackground)
        .help("\(limit.fullTitle): \(UsageFormat.share(limit, showsUsed: showsUsed))")
    }

    private var tileBackground: some View {
        RoundedRectangle(cornerRadius: 12, style: .continuous)
            .fill(Color(nsColor: .windowBackgroundColor).opacity(0.55))
            .overlay(RoundedRectangle(cornerRadius: 12, style: .continuous)
                .strokeBorder(Color.primary.opacity(0.06), lineWidth: 0.5))
    }
}

public extension ProviderHero where Accessory == EmptyView {
    init(_ style: ProviderStyle, subtitle: String?, limits: [UsageLimit] = [], note: String? = nil,
         footnote: String? = nil, refresh: (() -> Void)? = nil) {
        self.init(style, subtitle: subtitle, limits: limits, note: note, footnote: footnote, refresh: refresh) {
            EmptyView()
        }
    }
}

/// The hero's card: a wash of the brand color, as tinted glass on macOS 26.
private struct HeroBackground: ViewModifier {
    let tint: Color
    private let shape = RoundedRectangle(cornerRadius: 18, style: .continuous)

    func body(content: Content) -> some View {
        let wash = shape.fill(LinearGradient(colors: [tint.opacity(0.26), tint.opacity(0.06)],
                                             startPoint: .topLeading, endPoint: .bottomTrailing))
        #if compiler(>=6.2)
        if #available(macOS 26, *) {
            content
                .background(wash)
                .glassEffect(.regular.tint(tint.opacity(0.08)), in: shape)
        } else {
            content
                .background(wash)
                .overlay(shape.strokeBorder(tint.opacity(0.25), lineWidth: 0.5))
        }
        #else
        content
            .background(wash)
            .overlay(shape.strokeBorder(tint.opacity(0.25), lineWidth: 0.5))
        #endif
    }
}
