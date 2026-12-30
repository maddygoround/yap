import SwiftUI

struct YapLogoView: View {
    let fontSize: CGFloat

    init(fontSize: CGFloat = 24) {
        self.fontSize = fontSize
    }

    var body: some View {
        HStack(alignment: .firstTextBaseline, spacing: fontSize * 0.08) {
            ZStack {
                Text("yap")
                    .font(.system(size: fontSize, weight: .bold, design: .default))
                    .tracking(-fontSize * 0.05)
                    .foregroundStyle(.primary)

                Rectangle()
                    .fill(Color.black)
                    .frame(height: max(1.15, fontSize * 0.048))
                    .offset(y: -fontSize * 0.02)
                    .blendMode(.destinationOut)
            }
            .compositingGroup()
            .fixedSize()

            Circle()
                .fill(.primary)
                .frame(width: max(3.0, fontSize * 0.145), height: max(3.0, fontSize * 0.145))
                .offset(y: -fontSize * 0.04)
        }
        .accessibilityElement(children: .ignore)
        .accessibilityLabel("yap")
    }
}
