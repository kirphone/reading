import CoreGraphics
import QuartzCore
import UIKit

@MainActor
enum ReaderEPUBPaperStyle {
    static func configurePaperView(_ paperView: UIView) {
        paperView.backgroundColor = .white
    }

    static func configureSpineShadow(
        clipContainer: UIView,
        shadowContainer: UIView,
        leftGradient: CAGradientLayer,
        rightGradient: CAGradientLayer,
        hairline: UIView,
        in parentView: UIView
    ) {
        clipContainer.isUserInteractionEnabled = false
        clipContainer.backgroundColor = .clear
        clipContainer.clipsToBounds = true

        shadowContainer.isUserInteractionEnabled = false
        shadowContainer.backgroundColor = .clear

        leftGradient.colors = [
            UIColor.clear.cgColor,
            UIColor.black.withAlphaComponent(0.03).cgColor,
            UIColor.black.withAlphaComponent(0.09).cgColor
        ]
        leftGradient.startPoint = CGPoint(x: 0, y: 0.5)
        leftGradient.endPoint = CGPoint(x: 1, y: 0.5)

        rightGradient.colors = [
            UIColor.black.withAlphaComponent(0.09).cgColor,
            UIColor.black.withAlphaComponent(0.03).cgColor,
            UIColor.clear.cgColor
        ]
        rightGradient.startPoint = CGPoint(x: 0, y: 0.5)
        rightGradient.endPoint = CGPoint(x: 1, y: 0.5)

        hairline.backgroundColor = UIColor.black.withAlphaComponent(0.12)

        shadowContainer.layer.addSublayer(leftGradient)
        shadowContainer.layer.addSublayer(rightGradient)
        shadowContainer.addSubview(hairline)
        clipContainer.addSubview(shadowContainer)
        parentView.addSubview(clipContainer)
    }

    static func applyTwoPageAppearance(
        leftPaperView: UIView,
        rightPaperView: UIView,
        isBackgroundVisible: Bool,
        showRightPaper: Bool
    ) {
        leftPaperView.isHidden = false
        rightPaperView.isHidden = false
        if isBackgroundVisible {
            leftPaperView.backgroundColor = .clear
            rightPaperView.backgroundColor = .clear
        } else {
            leftPaperView.backgroundColor = .white
            rightPaperView.backgroundColor = showRightPaper ? .white : .clear
        }
    }
}
