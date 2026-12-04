import SwiftUI

/// A provider's mark, white on a rounded square of its brand color: the
/// Settings sidebar, provider rows and pane headers.
public struct ProviderBadge: View {
    let style: ProviderStyle
    let size: CGFloat

    public init(_ style: ProviderStyle, size: CGFloat = 20) {
        self.style = style
        self.size = size
    }

    public var body: some View {
        ProviderLogo(style, size: (size * 0.6).rounded())
            .foregroundStyle(.white)
            .frame(width: size, height: size)
            .background(RoundedRectangle(cornerRadius: size * 0.25, style: .continuous).fill(style.accent.gradient))
    }
}

/// The top of a provider's Settings pane: its mark, name and one line of
/// state, with an optional control (a switch) on the trailing edge.
public struct ProviderSettingsHeader<Accessory: View>: View {
    let style: ProviderStyle
    let subtitle: String?
    let accessory: Accessory

    public init(_ style: ProviderStyle, subtitle: String?, @ViewBuilder accessory: () -> Accessory) {
        self.style = style
        self.subtitle = subtitle
        self.accessory = accessory()
    }

    public var body: some View {
        HStack(spacing: 12) {
            ProviderBadge(style, size: 40)
            VStack(alignment: .leading, spacing: 2) {
                Text(style.name)
                    .font(.title3.weight(.semibold))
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
        .padding(.vertical, 4)
    }
}

public extension ProviderSettingsHeader where Accessory == EmptyView {
    init(_ style: ProviderStyle, subtitle: String?) {
        self.init(style, subtitle: subtitle) { EmptyView() }
    }
}
