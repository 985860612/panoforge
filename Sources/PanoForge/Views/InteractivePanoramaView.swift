import AppKit
import SwiftUI

struct InteractivePanoramaView: NSViewRepresentable {
    let url: URL
    @Binding var zoom: CGFloat
    let resetToken: Int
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
        view.display(url: url, resetToken: resetToken)
    }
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

    override var acceptsFirstResponder: Bool { true }

    func display(url: URL, resetToken: Int) {
        if imageURL != url {
            imageURL = url
            image = NSImage(contentsOf: url)
            resetView()
        } else if lastResetToken != resetToken {
            resetView()
        }
        lastResetToken = resetToken
        needsDisplay = true
    }

    override func draw(_ dirtyRect: NSRect) {
        super.draw(dirtyRect)
        guard let image, image.size.width > 0, image.size.height > 0 else { return }

        let availableWidth = max(bounds.width - 44, 1)
        let availableHeight = max(bounds.height - 44, 1)
        let fitScale = min(availableWidth / image.size.width, availableHeight / image.size.height)
        let drawSize = NSSize(
            width: image.size.width * fitScale * zoom,
            height: image.size.height * fitScale * zoom
        )
        let origin = NSPoint(
            x: bounds.midX - drawSize.width / 2 + translation.x,
            y: bounds.midY - drawSize.height / 2 + translation.y
        )

        NSGraphicsContext.current?.imageInterpolation = .high
        image.draw(
            in: NSRect(origin: origin, size: drawSize),
            from: .zero,
            operation: .sourceOver,
            fraction: 1,
            respectFlipped: true,
            hints: nil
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
