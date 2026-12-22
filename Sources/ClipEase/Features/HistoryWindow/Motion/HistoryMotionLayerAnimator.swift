import AppKit
import QuartzCore

@MainActor
enum HistoryMotionLayerAnimator {
    static func currentTranslationY(of layer: CALayer) -> CGFloat {
        (layer.presentation() ?? layer).transform.m42
    }

    static func currentTransform(of layer: CALayer) -> CATransform3D {
        (layer.presentation() ?? layer).transform
    }

    static func currentOpacity(of layer: CALayer) -> Float {
        (layer.presentation() ?? layer).opacity
    }

    static func makeTransform(scale: CGFloat, translateY: CGFloat = 0) -> CATransform3D {
        var transform = CATransform3DMakeTranslation(0, translateY, 0)
        if abs(scale - 1) > 0.0001 {
            transform = CATransform3DScale(transform, scale, scale, 1)
        }
        return transform
    }

    static func setAnchorPoint(_ anchorPoint: CGPoint, on layer: CALayer) {
        guard layer.anchorPoint != anchorPoint else {
            return
        }

        CATransaction.begin()
        CATransaction.setDisableActions(true)
        let oldOrigin = layer.frame.origin
        layer.anchorPoint = anchorPoint
        let newOrigin = layer.frame.origin
        layer.position = CGPoint(
            x: layer.position.x - newOrigin.x + oldOrigin.x,
            y: layer.position.y - newOrigin.y + oldOrigin.y
        )
        CATransaction.commit()
    }

    static func resetLayer(_ layer: CALayer, restoreCenterAnchor: Bool = false) {
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        layer.removeAllAnimations()
        layer.transform = CATransform3DIdentity
        layer.opacity = 1
        if restoreCenterAnchor {
            setAnchorPoint(CGPoint(x: 0.5, y: 0.5), on: layer)
        }
        CATransaction.commit()
    }

    static func animateTranslationY(
        on layer: CALayer,
        from startY: CGFloat,
        to endY: CGFloat,
        duration: TimeInterval,
        curve: HistoryMotionCurve,
        spring: HistoryMotionSpring? = nil,
        key: String,
        completion: (@MainActor () -> Void)? = nil
    ) {
        let complete: () -> Void = {
            guard let completion else { return }
            if Thread.isMainThread {
                MainActor.assumeIsolated {
                    completion()
                }
            } else {
                Task { @MainActor in
                    completion()
                }
            }
        }

        guard duration > 0, abs(startY - endY) > 0.01 else {
            CATransaction.begin()
            CATransaction.setDisableActions(true)
            layer.removeAnimation(forKey: key)
            layer.transform = CATransform3DMakeTranslation(0, endY, 0)
            CATransaction.commit()
            completion?()
            return
        }

        let animation: CAPropertyAnimation
        if let spring {
            let springAnimation = spring.makeCASpringAnimation(keyPath: "transform.translation.y")
            springAnimation.fromValue = startY
            springAnimation.toValue = endY
            animation = springAnimation
        } else {
            let basic = CABasicAnimation(keyPath: "transform.translation.y")
            basic.fromValue = startY
            basic.toValue = endY
            basic.duration = duration
            basic.timingFunction = curve.timingFunction
            animation = basic
        }

        CATransaction.begin()
        if completion != nil {
            CATransaction.setCompletionBlock(complete)
        }
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        layer.removeAnimation(forKey: key)
        layer.transform = CATransform3DMakeTranslation(0, endY, 0)
        CATransaction.commit()
        layer.add(animation, forKey: key)
        CATransaction.commit()
    }

    static func animateTransformAndOpacity(
        on layer: CALayer,
        fromTransform: CATransform3D,
        toTransform: CATransform3D,
        fromOpacity: Float,
        toOpacity: Float,
        duration: TimeInterval,
        curve: HistoryMotionCurve,
        spring: HistoryMotionSpring? = nil,
        opacityDuration: TimeInterval? = nil,
        keyPrefix: String,
        completion: (@MainActor () -> Void)? = nil
    ) {
        let transformKey = "\(keyPrefix).transform"
        let opacityKey = "\(keyPrefix).opacity"
        let complete: () -> Void = {
            guard let completion else { return }
            if Thread.isMainThread {
                MainActor.assumeIsolated {
                    completion()
                }
            } else {
                Task { @MainActor in
                    completion()
                }
            }
        }

        guard duration > 0 else {
            CATransaction.begin()
            CATransaction.setDisableActions(true)
            layer.removeAllAnimations()
            layer.transform = toTransform
            layer.opacity = toOpacity
            CATransaction.commit()
            completion?()
            return
        }

        let transformAnimation: CAPropertyAnimation
        if let spring {
            let springAnimation = spring.makeCASpringAnimation(keyPath: "transform")
            springAnimation.fromValue = NSValue(caTransform3D: fromTransform)
            springAnimation.toValue = NSValue(caTransform3D: toTransform)
            transformAnimation = springAnimation
        } else {
            let basic = CABasicAnimation(keyPath: "transform")
            basic.fromValue = NSValue(caTransform3D: fromTransform)
            basic.toValue = NSValue(caTransform3D: toTransform)
            basic.duration = duration
            basic.timingFunction = curve.timingFunction
            transformAnimation = basic
        }

        let opacityAnimation = CABasicAnimation(keyPath: "opacity")
        opacityAnimation.fromValue = fromOpacity
        opacityAnimation.toValue = toOpacity
        opacityAnimation.duration = opacityDuration ?? duration
        opacityAnimation.timingFunction = curve.timingFunction

        CATransaction.begin()
        if completion != nil {
            CATransaction.setCompletionBlock(complete)
        }
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        layer.removeAllAnimations()
        layer.transform = toTransform
        layer.opacity = toOpacity
        CATransaction.commit()
        layer.add(transformAnimation, forKey: transformKey)
        layer.add(opacityAnimation, forKey: opacityKey)
        CATransaction.commit()
    }

    static func animateOpacity(
        on layer: CALayer,
        from startOpacity: Float,
        to endOpacity: Float,
        duration: TimeInterval,
        curve: HistoryMotionCurve,
        key: String,
        completion: (@MainActor () -> Void)? = nil
    ) {
        let complete: () -> Void = {
            guard let completion else { return }
            if Thread.isMainThread {
                MainActor.assumeIsolated {
                    completion()
                }
            } else {
                Task { @MainActor in
                    completion()
                }
            }
        }

        guard duration > 0, abs(startOpacity - endOpacity) > 0.001 else {
            CATransaction.begin()
            CATransaction.setDisableActions(true)
            layer.removeAnimation(forKey: key)
            layer.opacity = endOpacity
            CATransaction.commit()
            completion?()
            return
        }

        let animation = CABasicAnimation(keyPath: "opacity")
        animation.fromValue = startOpacity
        animation.toValue = endOpacity
        animation.duration = duration
        animation.timingFunction = curve.timingFunction

        CATransaction.begin()
        if completion != nil {
            CATransaction.setCompletionBlock(complete)
        }
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        layer.removeAnimation(forKey: key)
        layer.opacity = endOpacity
        CATransaction.commit()
        layer.add(animation, forKey: key)
        CATransaction.commit()
    }
}
