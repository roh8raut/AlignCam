import CoreImage

extension PhotoFilter {
    func apply(to image: CIImage) -> CIImage {
        switch self {
        case .none: return image
        case .vivid: return image.applyingFilter("CIColorControls", parameters: ["inputSaturation": 1.35, "inputContrast": 1.1])
        case .warm: return tint(image, red: 1.08, blue: 0.92)
        case .cool: return tint(image, red: 0.92, blue: 1.08)
        case .film: return image.applyingFilter("CIPhotoEffectTransfer")
        case .fade: return image.applyingFilter("CIPhotoEffectFade")
        case .mono: return image.applyingFilter("CIPhotoEffectMono")
        case .noir: return image.applyingFilter("CIPhotoEffectNoir")
        }
    }

    private func tint(_ image: CIImage, red: CGFloat, blue: CGFloat) -> CIImage {
        image.applyingFilter("CIColorMatrix", parameters: [
            "inputRVector": CIVector(x: red, y: 0, z: 0, w: 0),
            "inputBVector": CIVector(x: 0, y: 0, z: blue, w: 0),
        ])
    }
}
