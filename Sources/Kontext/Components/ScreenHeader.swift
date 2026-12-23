import SwiftUI

struct ScreenHeader<Trailing: View>: View {
    let title: String
    let subtitle: String
    let trailing: Trailing

    init(
        title: String,
        subtitle: String,
        @ViewBuilder trailing: () -> Trailing
    ) {
        self.title = title
        self.subtitle = subtitle
        self.trailing = trailing()
    }

    var body: some View {
        ZStack {
            VStack(spacing: 1) {
                Text(title)
                    .font(.system(size: 13, weight: .semibold))
                    .foregroundStyle(AppTheme.text)

                Text(subtitle)
                    .font(.system(size: 10))
                    .foregroundStyle(AppTheme.textFaint)
            }
            .lineLimit(1)

            HStack(spacing: 2) {
                Spacer(minLength: 0)
                trailing
            }
            .padding(.horizontal, 10)
        }
        .frame(height: PopoverLayout.headerHeight)
        .overlay(alignment: .bottom) {
            Hairline()
        }
    }
}

struct Hairline: View {
    var body: some View {
        Rectangle()
            .fill(AppTheme.text.opacity(0.08))
            .frame(height: 1)
    }
}
