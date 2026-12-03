//
// PiPPreviewHostView.swift
// DoudizhuCounter (Alpha v0.1.1 - Immediate layer bounds sync & initial frame callback)
// Hosts AVSampleBufferDisplayLayer inside the active UIView hierarchy, which is required
// by iOS AVPictureInPictureController(contentSource:) to start Picture-in-Picture on device.
//
#if canImport(SwiftUI) && canImport(AVFoundation) && canImport(UIKit)
import AVFoundation
import QuartzCore
import SwiftUI
import UIKit

final class SampleBufferContainerView: UIView {
    let displayLayer: AVSampleBufferDisplayLayer
    var onBoundsReady: (() -> Void)?
    private var didNotifyReady = false

    init(displayLayer: AVSampleBufferDisplayLayer, onBoundsReady: (() -> Void)? = nil) {
        self.displayLayer = displayLayer
        self.onBoundsReady = onBoundsReady
        super.init(frame: .zero)
        let charcoal = UIColor(red: 0.11, green: 0.115, blue: 0.135, alpha: 1.0)
        isOpaque = true
        backgroundColor = charcoal
        layer.isOpaque = true
        layer.backgroundColor = charcoal.cgColor
        layer.cornerRadius = 8
        clipsToBounds = true
        displayLayer.isOpaque = true
        displayLayer.backgroundColor = charcoal.cgColor
        displayLayer.videoGravity = .resizeAspect
        layer.addSublayer(displayLayer)
    }

    required init?(coder: NSCoder) {
        fatalError("init(coder:) has not been implemented")
    }

    override func layoutSubviews() {
        super.layoutSubviews()
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        displayLayer.frame = bounds
        CATransaction.commit()
        if !didNotifyReady && bounds.width > 1 && bounds.height > 1 {
            didNotifyReady = true
            onBoundsReady?()
        }
    }
}

struct PiPPreviewHostView: UIViewRepresentable {
    let displayLayer: AVSampleBufferDisplayLayer
    var onBoundsReady: (() -> Void)? = nil

    func makeUIView(context: Context) -> SampleBufferContainerView {
        SampleBufferContainerView(displayLayer: displayLayer, onBoundsReady: onBoundsReady)
    }

    func updateUIView(_ uiView: SampleBufferContainerView, context: Context) {
        uiView.onBoundsReady = onBoundsReady
        uiView.setNeedsLayout()
    }
}
#endif
