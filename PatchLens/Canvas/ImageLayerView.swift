import SwiftUI

/// ソース画像（または before/after）を描画する最背面レイヤー。
struct ImageLayerView: View {
    let image: CGImage?
    let mapper: CoordinateMapper
    let imageSize: CGSize

    init(
        image: CGImage? = nil,
        mapper: CoordinateMapper = CoordinateMapper(),
        imageSize: CGSize = CGSize(width: 1, height: 1)
    ) {
        self.image = image
        self.mapper = mapper
        self.imageSize = imageSize
    }

    var body: some View {
        if let image {
            Image(decorative: image, scale: 1.0, orientation: .up)
                .resizable()
                .interpolation(.none)
                .frame(width: imageFrame.width, height: imageFrame.height)
                .position(x: imageFrame.midX, y: imageFrame.midY)
                .allowsHitTesting(false)
        }
    }

    private var imageFrame: CGRect {
        mapper.imageToView(RectValue(x: 0, y: 0, width: imageSize.width, height: imageSize.height))
    }
}
