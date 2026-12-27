import LyktaCore
import SwiftUI
import WidgetKit

struct WidgetPreview: View {
    static let shape = RoundedRectangle(cornerRadius: 24, style: .continuous)

    let layout: WidgetLayout
    let family: WidgetLayout.Family

    var accessory: some View {
        Root(node: layout.presentations[family], target: nil, isStale: false)
            .foregroundStyle(.white)
            .grayscale(1)
            .environment(\.colorScheme, .dark)
            .environment(\.widgetRenderingMode, .vibrant)
            .dynamicTypeSize(LockScreenCard.textSizes)
    }

    var body: some View {
        if family.isAccessory {
            accessory
                .frame(width: family.size.width, height: family.size.height)
                .clipShape(family == .accessoryCircular ? AnyShape(Circle()) : AnyShape(Rectangle()))
                .padding(12)
                .background(LinearGradient(colors: [.indigo, .black], startPoint: .top, endPoint: .bottom), in: Self.shape)
        } else {
            WidgetView(layout: layout, family: family, widget: nil, isStale: false)
                .padding(16)
                .frame(width: family.size.width, height: family.size.height)
                .background { WidgetBackground(background: layout.background, isStale: false) }
                .clipShape(Self.shape)
                .dynamicTypeSize(LockScreenCard.textSizes)
        }
    }
}

extension WidgetLayout.Family {
    var size: CGSize {
        switch self {
        case .systemSmall: CGSize(width: 170, height: 170)
        case .systemMedium: CGSize(width: 364, height: 170)
        case .systemLarge: CGSize(width: 364, height: 382)
        case .accessoryCircular: CGSize(width: 68, height: 68)
        case .accessoryRectangular: CGSize(width: 153, height: 68)
        case .accessoryInline: CGSize(width: 225, height: 26)
        }
    }
}
