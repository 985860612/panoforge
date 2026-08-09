import AppKit
import SwiftUI

struct InteractivePanoramaView: NSViewRepresentable {
    let url: URL
    @Binding var zoom: CGFloat
    let resetToken: Int
    let yawDegrees: Double
    let pitchDegrees: Double
    let rollDegrees: Double
    let cropPercent: Double
    let fanPercent: Double
    let centerBulgePercent: Double
    let edgeAnchoring: Bool
    let onGeometryChange: (Double, Double) -> Void

    func makeNSView(context: Context) -> PanoramaImageView {
        PanoramaImageView()
    }

    func updateNSView(_ view: PanoramaImageView, context: Context) {
        view.onZoomChange = { value in
            DispatchQueue.main.async {
                zoom = value
            }
        }
        view.onGeometryChange = onGeometryChange
        view.display(
            url: url,
            resetToken: resetToken,
            geometry: PanoramaPreviewGeometry(
                yawDegrees: yawDegrees,
                pitchDegrees: pitchDegrees,
                rollDegrees: rollDegrees,
                cropPercent: cropPercent,
                fanPercent: fanPercent,
                centerBulgePercent: centerBulgePercent,
                edgeAnchoring: edgeAnchoring
            )
        )
    }
}

private struct PanoramaPreviewGeometry: Equatable {
    let yawDegrees: Double
    let pitchDegrees: Double
    let rollDegrees: Double
    let cropPercent: Double
    let fanPercent: Double
    let centerBulgePercent: Double
    let edgeAnchoring: Bool
}

final class PanoramaImageView: NSView {
    var onZoomChange: ((CGFloat) -> Void)?
    var onGeometryChange: ((Double, Double) -> Void)?

    private var image: NSImage?
    private var imageURL: URL?
    private var zoom: CGFloat = 1
    private var translation = CGPoint.zero
    private var lastDragPoint: CGPoint?
    private var lastResetToken = 0
    private var geometry = PanoramaPreviewGeometry(
        yawDegrees: 0,
        pitchDegrees: 0,
        rollDegrees: 0,
        cropPercent: 0,
        fanPercent: 0,
        centerBulgePercent: 0,
        edgeAnchoring: true
    )

    override var acceptsFirstResponder: Bool { true }

    fileprivate func display(url: URL, resetToken: Int, geometry: PanoramaPreviewGeometry) {
        if imageURL != url {
            imageURL = url
            image = NSImage(contentsOf: url)
            resetView()
        } else if lastResetToken != resetToken {
            resetView()
        }
        lastResetToken = resetToken
        self.geometry = geometry
        needsDisplay = true
    }

    override func draw(_ dirtyRect: NSRect) {
        super.draw(dirtyRect)
        guard let image, image.size.width > 0, image.size.height > 0 else { return }

        let cropFraction = CGFloat(min(max(geometry.cropPercent, 0), 40)) / 100
        let uncropScale = geometry.cropPercent < 0
            ? CGFloat(max(0.6, 1 + geometry.cropPercent / 100))
            : 1
        let cropX = image.size.width * cropFraction
        let cropY = image.size.height * cropFraction
        let sourceRect = NSRect(
            x: cropX,
            y: cropY,
            width: max(image.size.width - cropX * 2, 1),
            height: max(image.size.height - cropY * 2, 1)
        )
        let availableWidth = max(bounds.width - 44, 1)
        let availableHeight = max(bounds.height - 44, 1)
        let fitScale = min(availableWidth / sourceRect.width, availableHeight / sourceRect.height)
        let drawSize = NSSize(
            width: sourceRect.width * fitScale * zoom * uncropScale,
            height: sourceRect.height * fitScale * zoom * uncropScale
        )
        let geometryOffset = NSPoint(
            x: CGFloat(geometry.yawDegrees / 100) * drawSize.width,
            y: CGFloat(geometry.pitchDegrees / 60) * drawSize.height
        )
        let origin = NSPoint(
            x: bounds.midX - drawSize.width / 2 + translation.x + geometryOffset.x,
            y: bounds.midY - drawSize.height / 2 + translation.y + geometryOffset.y
        )

        guard let context = NSGraphicsContext.current else { return }
        context.saveGraphicsState()
        let center = NSPoint(x: bounds.midX, y: bounds.midY)
        context.cgContext.translateBy(x: center.x, y: center.y)
        context.cgContext.rotate(by: CGFloat(geometry.rollDegrees * .pi / 180))
        context.cgContext.translateBy(x: -center.x, y: -center.y)
        context.imageInterpolation = .high
        let destinationRect = NSRect(origin: origin, size: drawSize)
        if abs(geometry.fanPercent) < 0.01 &&
            abs(geometry.centerBulgePercent) < 0.01 {
            image.draw(
                in: destinationRect,
                from: sourceRect,
                operation: .sourceOver,
                fraction: 1,
                respectFlipped: true,
                hints: nil
            )
        } else if geometry.edgeAnchoring {
            drawAnchoredGeometry(
                image: image,
                sourceRect: sourceRect,
                destinationRect: destinationRect
            )
        } else {
            NSBezierPath(rect: destinationRect).addClip()
            let sliceCount = min(192, max(48, Int(drawSize.width / 10)))
            let fanStrength = CGFloat(min(max(geometry.fanPercent, -100), 100)) / 100
            let bulgeStrength = CGFloat(
                min(max(geometry.centerBulgePercent, -100), 100)
            ) / 100
            func bulgeSourcePosition(_ position: CGFloat) -> CGFloat {
                let normalizedX = position * 2 - 1
                let influence = pow(max(0, 1 - normalizedX * normalizedX), 2)
                let sourceX = normalizedX * (1 - bulgeStrength * 0.42 * influence)
                return (sourceX + 1) * 0.5
            }
            for index in 0..<sliceCount {
                let start = CGFloat(index) / CGFloat(sliceCount)
                let end = CGFloat(index + 1) / CGFloat(sliceCount)
                let normalizedX = ((start + end) * 0.5 * 2) - 1
                let influence = pow(max(0, 1 - normalizedX * normalizedX), 2)
                let verticalOffset = fanStrength * drawSize.height * 0.22 *
                    normalizedX * normalizedX
                let verticalScale = max(0.58, 1 + bulgeStrength * 0.42 * influence)
                let sourceStart = bulgeSourcePosition(start)
                let sourceEnd = bulgeSourcePosition(end)
                let sourceSlice = NSRect(
                    x: sourceRect.minX + sourceRect.width * sourceStart,
                    y: sourceRect.minY,
                    width: sourceRect.width * max(sourceEnd - sourceStart, 0.0001),
                    height: sourceRect.height
                )
                let destinationY = destinationRect.midY -
                    destinationRect.height * verticalScale * 0.5 + verticalOffset
                let destinationSlice = NSRect(
                    x: destinationRect.minX + destinationRect.width * start,
                    y: destinationY,
                    width: destinationRect.width * (end - start) + 1,
                    height: destinationRect.height * verticalScale
                )
                image.draw(
                    in: destinationSlice,
                    from: sourceSlice,
                    operation: .sourceOver,
                    fraction: 1,
                    respectFlipped: true,
                    hints: nil
                )
            }
        }
        context.restoreGraphicsState()
    }

    private func drawAnchoredGeometry(
        image: NSImage,
        sourceRect: NSRect,
        destinationRect: NSRect
    ) {
        NSBezierPath(rect: destinationRect).addClip()
        let columnCount = min(80, max(48, Int(destinationRect.width / 18)))
        let rowCount = min(32, max(16, Int(destinationRect.height / 18)))
        let fanStrength = CGFloat(min(max(geometry.fanPercent, -100), 100)) / 100
        let bulgeStrength = CGFloat(
            min(max(geometry.centerBulgePercent, -100), 100)
        ) / 100

        for row in 0..<rowCount {
            let startY = CGFloat(row) / CGFloat(rowCount)
            let endY = CGFloat(row + 1) / CGFloat(rowCount)
            for column in 0..<columnCount {
                let startX = CGFloat(column) / CGFloat(columnCount)
                let endX = CGFloat(column + 1) / CGFloat(columnCount)
                let topLeft = anchoredSourcePoint(
                    x: startX, y: startY, fanStrength: fanStrength,
                    bulgeStrength: bulgeStrength
                )
                let topRight = anchoredSourcePoint(
                    x: endX, y: startY, fanStrength: fanStrength,
                    bulgeStrength: bulgeStrength
                )
                let bottomLeft = anchoredSourcePoint(
                    x: startX, y: endY, fanStrength: fanStrength,
                    bulgeStrength: bulgeStrength
                )
                let bottomRight = anchoredSourcePoint(
                    x: endX, y: endY, fanStrength: fanStrength,
                    bulgeStrength: bulgeStrength
                )
                let minimumX = min(min(topLeft.x, topRight.x), min(bottomLeft.x, bottomRight.x))
                let maximumX = max(max(topLeft.x, topRight.x), max(bottomLeft.x, bottomRight.x))
                let minimumY = min(min(topLeft.y, topRight.y), min(bottomLeft.y, bottomRight.y))
                let maximumY = max(max(topLeft.y, topRight.y), max(bottomLeft.y, bottomRight.y))
                let mappedSource = NSRect(
                    x: sourceRect.minX + sourceRect.width * minimumX,
                    y: sourceRect.minY + sourceRect.height * minimumY,
                    width: max(sourceRect.width * (maximumX - minimumX), 0.0001),
                    height: max(sourceRect.height * (maximumY - minimumY), 0.0001)
                )
                let destinationCell = NSRect(
                    x: destinationRect.minX + destinationRect.width * startX,
                    y: destinationRect.minY + destinationRect.height * startY,
                    width: destinationRect.width * (endX - startX) + 0.75,
                    height: destinationRect.height * (endY - startY) + 0.75
                )
                image.draw(
                    in: destinationCell,
                    from: mappedSource,
                    operation: .sourceOver,
                    fraction: 1,
                    respectFlipped: true,
                    hints: nil
                )
            }
        }
    }

    private func anchoredSourcePoint(
        x: CGFloat,
        y: CGFloat,
        fanStrength: CGFloat,
        bulgeStrength: CGFloat
    ) -> NSPoint {
        let normalizedX = x * 2 - 1
        let fanInfluence = max(0, 1 - normalizedX * normalizedX)
        let fanY = min(
            max(y - fanStrength * 0.22 * fanInfluence * sin(.pi * y), 0),
            1
        )
        let normalizedY = fanY * 2 - 1
        let radiusSquared = normalizedX * normalizedX + normalizedY * normalizedY
        let edgeDistance = max(0, 1 - radiusSquared)
        let influence = edgeDistance * edgeDistance
        let sourceScale = 1 - bulgeStrength * 0.42 * influence
        return NSPoint(
            x: min(max((normalizedX * sourceScale + 1) * 0.5, 0), 1),
            y: min(max((normalizedY * sourceScale + 1) * 0.5, 0), 1)
        )
    }

    override func mouseDown(with event: NSEvent) {
        if event.clickCount == 2 {
            resetView()
            return
        }
        window?.makeFirstResponder(self)
        lastDragPoint = convert(event.locationInWindow, from: nil)
    }

    override func mouseDragged(with event: NSEvent) {
        let point = convert(event.locationInWindow, from: nil)
        guard let previous = lastDragPoint else {
            lastDragPoint = point
            return
        }
        let deltaX = point.x - previous.x
        let deltaY = point.y - previous.y
        if event.modifierFlags.contains(.command) {
            onGeometryChange?(Double(deltaX) * 0.08, Double(deltaY) * 0.08)
        } else {
            translation.x += deltaX
            translation.y += deltaY
        }
        lastDragPoint = point
        needsDisplay = true
    }

    override func mouseUp(with event: NSEvent) {
        lastDragPoint = nil
    }

    override func scrollWheel(with event: NSEvent) {
        let sensitivity: CGFloat = event.hasPreciseScrollingDeltas ? 0.012 : 0.08
        let factor = exp(event.scrollingDeltaY * sensitivity)
        updateZoom(to: zoom * factor, around: convert(event.locationInWindow, from: nil))
    }

    override func magnify(with event: NSEvent) {
        updateZoom(
            to: zoom * (1 + event.magnification),
            around: convert(event.locationInWindow, from: nil)
        )
    }

    override func resetCursorRects() {
        addCursorRect(bounds, cursor: .openHand)
    }

    private func updateZoom(to requestedZoom: CGFloat, around point: CGPoint) {
        let newZoom = min(max(requestedZoom, 1), 8)
        guard newZoom != zoom else { return }

        let center = CGPoint(x: bounds.midX, y: bounds.midY)
        let contentX = (point.x - center.x - translation.x) / zoom
        let contentY = (point.y - center.y - translation.y) / zoom
        translation.x = point.x - center.x - contentX * newZoom
        translation.y = point.y - center.y - contentY * newZoom
        zoom = newZoom
        onZoomChange?(zoom)
        needsDisplay = true
    }

    private func resetView() {
        zoom = 1
        translation = .zero
        onZoomChange?(zoom)
        needsDisplay = true
    }
}
