import SwiftUI
import UIKit

/// Colors and lockup drawn from the app icon (sky field, navy card, mint check).
enum Brand {
    static let sky = Color(red: 129 / 255, green: 222 / 255, blue: 255 / 255)
    static let navy = Color(red: 17 / 255, green: 53 / 255, blue: 114 / 255)
    static let mint = Color(red: 31 / 255, green: 199 / 255, blue: 145 / 255)

    static let splashBackground = Color("LaunchBackground")
    static let wordmark = Color(light: navy, dark: .white)
    static let action = Color(light: navy, dark: mint)
}

struct BrandMark: View {
    var size: CGFloat = 96

    var body: some View {
        Image("BrandMark")
            .resizable()
            .scaledToFit()
            .frame(width: size, height: size)
            .clipShape(RoundedRectangle(cornerRadius: size * 0.2237, style: .continuous))
            .compositingGroup()
            .shadow(color: Brand.navy.opacity(0.22), radius: size * 0.14, y: size * 0.08)
            .accessibilityHidden(true)
    }
}

struct BrandWordmark: View {
    var size: CGFloat = 28
    var textColor: Color = Brand.wordmark

    var body: some View {
        HStack(alignment: .firstTextBaseline, spacing: size * 0.28) {
            Text("Bills")
                .foregroundStyle(textColor)
            Text("&")
                .foregroundStyle(Brand.mint)
            Text("Balance")
                .foregroundStyle(textColor)
        }
        .font(.system(size: size, weight: .semibold))
        .minimumScaleFactor(0.7)
        .lineLimit(1)
        .accessibilityElement(children: .ignore)
        .accessibilityLabel("Bills & Balance")
    }
}

struct BrandLockup: View {
    var markSize: CGFloat = 96
    var nameSize: CGFloat = 28
    var textColor: Color = Brand.wordmark
    var subtitle: String? = nil

    var body: some View {
        VStack(spacing: 18) {
            BrandMark(size: markSize)
            VStack(spacing: 6) {
                BrandWordmark(size: nameSize, textColor: textColor)
                if let subtitle {
                    Text(subtitle)
                        .font(.subheadline)
                        .foregroundStyle(textColor.opacity(0.72))
                        .multilineTextAlignment(.center)
                }
            }
        }
        .accessibilityElement(children: .combine)
    }
}

/// Shared surfaces for the Bills and Balance dashboards.
struct DashboardBackground: View {
    @Environment(\.colorScheme) private var colorScheme

    var body: some View {
        ZStack(alignment: .top) {
            Color(.systemGroupedBackground)
            LinearGradient(
                colors: [
                    Brand.sky.opacity(colorScheme == .dark ? 0.07 : 0.18),
                    Brand.sky.opacity(0)
                ],
                startPoint: .top,
                endPoint: .bottom
            )
            .frame(height: 320)
        }
        .ignoresSafeArea()
    }
}

extension View {
    /// iOS 27 paints a hard bar behind the floating toolbar while content scrolls.
    /// Hide that top edge so the glass controls stay, and the page background shows through.
    @ViewBuilder
    func hideTopScrollEdgeEffect() -> some View {
        if #available(iOS 26.0, *) {
            scrollEdgeEffectHidden(true, for: .top)
        } else {
            self
        }
    }

    /// Keep the page name for accessibility, and draw it as a leading toolbar pill instead of a collapsing header.
    @ViewBuilder
    func floatingPageTitle(_ title: String) -> some View {
        if #available(iOS 18.0, *) {
            self
                .navigationTitle(title)
                .toolbarTitleDisplayMode(.inline)
                .toolbar(removing: .title)
        } else {
            self
                .navigationTitle("")
                .toolbarTitleDisplayMode(.inline)
        }
    }
}

struct DashboardPageTitle: ToolbarContent {
    let title: String

    var body: some ToolbarContent {
        if #available(iOS 26.0, *) {
            ToolbarItem(placement: .topBarLeading) {
                titleLabel
            }
            .sharedBackgroundVisibility(.hidden)
        } else {
            ToolbarItem(placement: .topBarLeading) {
                titleLabel
            }
        }
    }

    @ViewBuilder
    private var titleLabel: some View {
        let label = Text(title)
            .font(.headline.weight(.semibold))
            .foregroundStyle(.primary)
            .lineLimit(1)
            .fixedSize()
            .padding(.horizontal, 14)
            .padding(.vertical, 7)
            .accessibilityAddTraits(.isHeader)

        if #available(iOS 26.0, *) {
            label.glassEffect(.regular, in: .capsule)
        } else {
            label
                .background(.ultraThinMaterial, in: Capsule())
        }
    }
}

struct DashboardCardBackground: View {
    @Environment(\.colorScheme) private var colorScheme
    var prominent: Bool = false
    var cornerRadius: CGFloat = 22

    var body: some View {
        let shape = RoundedRectangle(cornerRadius: cornerRadius, style: .continuous)
        shape
            .fill(Color(.secondarySystemGroupedBackground))
            .overlay {
                if prominent {
                    shape.fill(
                        LinearGradient(
                            colors: [
                                Color(red: 25 / 255, green: 91 / 255, blue: 166 / 255),
                                Brand.navy,
                                Color(red: 10 / 255, green: 32 / 255, blue: 77 / 255)
                            ],
                            startPoint: .topLeading,
                            endPoint: .bottomTrailing
                        )
                    )
                } else {
                    shape.fill(
                        LinearGradient(
                            colors: [
                                Brand.sky.opacity(colorScheme == .dark ? 0.08 : 0.10),
                                Color.clear
                            ],
                            startPoint: .topLeading,
                            endPoint: .bottomTrailing
                        )
                    )
                }
            }
            .overlay {
                shape.strokeBorder(
                    prominent
                        ? Color.white.opacity(0.16)
                        : Color.primary.opacity(colorScheme == .dark ? 0.10 : 0.05),
                    lineWidth: 1
                )
            }
            .shadow(
                color: Brand.navy.opacity(colorScheme == .dark ? 0 : (prominent ? 0.16 : 0.05)),
                radius: prominent ? 10 : 6,
                x: 0,
                y: prominent ? 5 : 2
            )
    }
}

private extension Color {
    init(light: Color, dark: Color) {
        self.init(uiColor: UIColor { traits in
            traits.userInterfaceStyle == .dark ? UIColor(dark) : UIColor(light)
        })
    }
}
