import AppKit
import QuartzCore

/// When a thumbnail size change moves items to other rows, they glide there instead of jumping.
/// Each item takes its new size at once and only its top-left corner travels, in a straight line,
/// so nothing grows from its center or fades. Size changes that keep every item in its row apply
/// at once, so dragging the slider never lags.
enum GridReflow {
    static let duration: CFTimeInterval = 0.22
    static let glideAnimationKey = "gridReflowGlide"

    /// Matches how NSCollectionViewFlowLayout fills a row: as many items as fit with the spacing
    /// between them, and always at least one.
    static func columnCount(availableWidth: Double, itemWidth: Double, interitemSpacing: Double) -> Int {
        guard itemWidth > 0 else { return 1 }
        return max(1, Int(((availableWidth + interitemSpacing) / (itemWidth + interitemSpacing)).rounded(.down)))
    }

    static func shouldGlide(fromColumns: Int, toColumns: Int, reduceMotion: Bool) -> Bool {
        reduceMotion == false && fromColumns != toColumns
    }

    /// A zoom step is longer than a rewrap so the eye can follow each thumbnail growing or shrinking.
    static let zoomDuration: CFTimeInterval = 0.3

    /// Where the layer is drawn relative to its frame right now; non-zero only mid-glide or mid-zoom.
    @MainActor
    static func currentOffset(of layer: CALayer, frame: CGRect) -> CGSize {
        let drawn = currentFrame(of: layer, frame: frame)
        return CGSize(width: drawn.minX - frame.minX, height: drawn.minY - frame.minY)
    }

    /// The rectangle a view whose frame is `frame` covers on screen right now. Worked out from the
    /// view's frame rather than its layer's, which AppKit may not have moved yet.
    @MainActor
    static func currentFrame(of layer: CALayer, frame: CGRect) -> CGRect {
        guard layer.animation(forKey: glideAnimationKey) != nil,
              let presentation = layer.presentation()
        else { return frame }
        // A thumbnail cell changes its size mid-zoom about its anchor point.
        let size = presentation.bounds.size
        let drawn = CGRect(
            x: frame.minX + layer.anchorPoint.x * (frame.width - size.width),
            y: frame.minY + layer.anchorPoint.y * (frame.height - size.height),
            width: size.width,
            height: size.height
        )
        let transform = presentation.transform
        guard CATransform3DIsIdentity(transform) == false else { return drawn }
        return apply(transform, to: drawn, position: position(of: layer, frame: drawn))
    }

    /// Where the layer's anchor point sits for a view frame, in the same flipped coordinates.
    static func position(of layer: CALayer, frame: CGRect) -> CGPoint {
        CGPoint(
            x: frame.minX + layer.anchorPoint.x * frame.width,
            y: frame.minY + layer.anchorPoint.y * frame.height
        )
    }

    /// The rectangle `rect` covers once `transform` is applied about `position`.
    static func apply(_ transform: CATransform3D, to rect: CGRect, position: CGPoint) -> CGRect {
        func map(_ point: CGPoint) -> CGPoint {
            let x = point.x - position.x
            let y = point.y - position.y
            return CGPoint(
                x: position.x + x * transform.m11 + y * transform.m21 + transform.m41,
                y: position.y + x * transform.m12 + y * transform.m22 + transform.m42
            )
        }
        let a = map(CGPoint(x: rect.minX, y: rect.minY))
        let b = map(CGPoint(x: rect.maxX, y: rect.maxY))
        return CGRect(x: min(a.x, b.x), y: min(a.y, b.y), width: abs(b.x - a.x), height: abs(b.y - a.y))
    }

    /// The transform that draws a layer whose frame is `end` over `start` instead, for a layer
    /// positioned at `position`. Corners map exactly, so animating it to identity moves every edge
    /// in a straight line, the way thumbnails grow and shrink in Photos.
    static func transform(drawing end: CGRect, at start: CGRect, position: CGPoint) -> CATransform3D {
        guard end.width > 0, end.height > 0 else { return CATransform3DIdentity }
        let scaleX = start.width / end.width
        let scaleY = start.height / end.height
        let translateX = start.minX - position.x - scaleX * (end.minX - position.x)
        let translateY = start.minY - position.y - scaleY * (end.minY - position.y)
        return CATransform3DConcat(
            CATransform3DMakeScale(scaleX, scaleY, 1),
            CATransform3DMakeTranslation(translateX, translateY, 0)
        )
    }

    /// Draws the layer over `start`, then grows or shrinks it into its frame. Replacing a running
    /// zoom starts from where that zoom had got to, so the next step continues without a jump.
    @MainActor
    static func zoom(_ layer: CALayer, from start: CGRect, to end: CGRect) {
        guard abs(start.minX - end.minX) >= 0.5 || abs(start.minY - end.minY) >= 0.5
                || abs(start.width - end.width) >= 0.5 || abs(start.height - end.height) >= 0.5 else {
            layer.removeAnimation(forKey: glideAnimationKey)
            return
        }
        let scaling = CABasicAnimation(keyPath: "transform")
        scaling.fromValue = NSValue(caTransform3D: transform(drawing: end, at: start, position: position(of: layer, frame: end)))
        scaling.toValue = NSValue(caTransform3D: CATransform3DIdentity)
        let group = CAAnimationGroup()
        group.animations = [scaling]
        if let corners = steadyCorners(of: layer, startScale: start.width / end.width) {
            group.animations?.append(corners)
        }
        group.duration = zoomDuration
        group.timingFunction = zoomTiming
        layer.add(group, forKey: glideAnimationKey)
    }

    /// Scaling a layer scales its rounded corners too. This runs the corner radius the other way,
    /// so the corners look the same on every frame. The scale changes linearly with the zoom's
    /// progress, so sampling that progress finely is enough.
    static func steadyCorners(of layer: CALayer, startScale: CGFloat) -> CAKeyframeAnimation? {
        let radius = layer.cornerRadius
        guard radius > 0, startScale > 0, abs(startScale - 1) > 0.001 else { return nil }
        let steps = 20
        let progress = (0...steps).map { CGFloat($0) / CGFloat(steps) }
        let corners = CAKeyframeAnimation(keyPath: "cornerRadius")
        corners.values = progress.map { radius / (startScale + (1 - startScale) * $0) }
        corners.keyTimes = progress.map { NSNumber(value: Double($0)) }
        return corners
    }

    /// Fades in a thumbnail that had no place on screen before the zoom step.
    @MainActor
    static func zoomFadeIn(_ layer: CALayer) {
        let animation = CABasicAnimation(keyPath: "opacity")
        animation.fromValue = 0
        animation.toValue = 1
        animation.duration = zoomDuration
        animation.timingFunction = zoomTiming
        layer.add(animation, forKey: glideAnimationKey)
    }

    static var zoomTiming: CAMediaTimingFunction { CAMediaTimingFunction(controlPoints: 0.25, 0.1, 0.25, 1) }

    /// Draws the layer `offset` away from its frame, then glides it home. Replacing a running glide
    /// starts from where that glide had got to, so a second column change turns the item mid-way.
    @MainActor
    static func glide(_ layer: CALayer, from offset: CGSize, zooming: Bool = false) {
        guard abs(offset.width) >= 0.5 || abs(offset.height) >= 0.5 else {
            layer.removeAnimation(forKey: glideAnimationKey)
            return
        }
        let animation = CABasicAnimation(keyPath: "transform.translation")
        animation.fromValue = NSValue(size: offset)
        animation.toValue = NSValue(size: .zero)
        animation.duration = zooming ? zoomDuration : duration
        animation.timingFunction = zooming ? zoomTiming : CAMediaTimingFunction(name: .easeOut)
        layer.add(animation, forKey: glideAnimationKey)
    }

    /// Moves a thumbnail cell from `start` to its frame and grows or shrinks its outline there,
    /// without scaling what it holds: its picture and labels animate on their own, so the text
    /// never stretches.
    @MainActor
    static func glideResizing(_ layer: CALayer, from start: CGRect, to end: CGRect) {
        // Resizing happens about the anchor point; the move makes up for it so the outline's
        // corners travel in straight lines.
        let anchor = layer.anchorPoint
        let move = CABasicAnimation(keyPath: "transform.translation")
        move.fromValue = NSValue(size: CGSize(
            width: start.minX - end.minX - anchor.x * (end.width - start.width),
            height: start.minY - end.minY - anchor.y * (end.height - start.height)
        ))
        move.toValue = NSValue(size: .zero)
        let resize = CABasicAnimation(keyPath: "bounds.size")
        resize.fromValue = NSValue(size: start.size)
        resize.toValue = NSValue(size: end.size)
        let group = CAAnimationGroup()
        group.animations = [move, resize]
        group.duration = zoomDuration
        group.timingFunction = zoomTiming
        layer.add(group, forKey: glideAnimationKey)
    }
}

/// Zoom works in whole columns, as in Photos: every step changes the number of thumbnails per row,
/// and the thumbnails take the width that fills the row exactly, so the grid never ends in a gap.
enum GridColumns {
    /// The most columns that fit with every thumbnail at least `minimumItemWidth` wide.
    static func maximumCount(availableWidth: Double, minimumItemWidth: Double, interitemSpacing: Double) -> Int {
        GridReflow.columnCount(availableWidth: availableWidth, itemWidth: minimumItemWidth, interitemSpacing: interitemSpacing)
    }

    /// The column count a thumbnail width gives, the way the flow layout fills a row.
    static func count(forItemWidth itemWidth: Double, availableWidth: Double, interitemSpacing: Double) -> Int {
        GridReflow.columnCount(availableWidth: availableWidth, itemWidth: itemWidth, interitemSpacing: interitemSpacing)
    }

    /// The thumbnail width at which `columns` thumbnails and the spacing between them fill the row.
    /// Rounded down to whole points so the flow layout never wraps the last one.
    static func itemWidth(columns: Int, availableWidth: Double, interitemSpacing: Double) -> Double {
        let columns = max(1, columns)
        let width = (availableWidth - Double(columns - 1) * interitemSpacing) / Double(columns)
        return max(1, width.rounded(.down))
    }

    static func clamped(_ columns: Int, maximum: Int) -> Int {
        min(max(1, maximum), max(1, columns))
    }

    /// Zoom In: one column fewer, so the thumbnails get larger.
    static func zoomedIn(from columns: Int, maximum: Int) -> Int {
        clamped(columns - 1, maximum: maximum)
    }

    /// Zoom Out: one column more, so the thumbnails get smaller.
    static func zoomedOut(from columns: Int, maximum: Int) -> Int {
        clamped(columns + 1, maximum: maximum)
    }

    /// The toolbar slider runs from the most columns (left, smallest thumbnails) to one column
    /// (right, largest). Its value is a position 1…maximum; this maps it to a column count, snapping
    /// to the nearest whole column.
    static func columns(forSliderValue value: Double, maximum: Int) -> Int {
        clamped(maximum + 1 - Int(value.rounded()), maximum: maximum)
    }

    static func sliderValue(forColumns columns: Int, maximum: Int) -> Double {
        Double(maximum + 1 - clamped(columns, maximum: maximum))
    }
}

/// In Aspect Ratio Grid each row is as tall as its tallest picture, so a row of landscape videos
/// takes no more height than they need; a portrait or unknown shape keeps the row square.
enum GridRowLayout {
    static func slotHeight(slotWidth: Double, aspects: [Double?]) -> Double {
        aspects.map { aspect -> Double in
            guard let aspect, aspect > 1 else { return slotWidth }
            return (slotWidth / aspect).rounded(.up)
        }.max() ?? slotWidth
    }
}
