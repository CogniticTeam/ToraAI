import SwiftUI

struct ModelBrandIcon: View {
    let model: ChatModel?
    var size: CGFloat = 20

    var body: some View {
        let brand = ModelBrand.resolve(model)
        Group {
            if brand == .apple {
                Image(systemName: "apple.logo").resizable().scaledToFit()
            } else if brand == .unknown {
                Image(systemName: "cpu").resizable().scaledToFit()
            } else {
                Image("Model" + brand.rawValue).renderingMode(.template).resizable().scaledToFit()
            }
        }
        .frame(width: size, height: size)
        .accessibilityHidden(true)
    }
}
