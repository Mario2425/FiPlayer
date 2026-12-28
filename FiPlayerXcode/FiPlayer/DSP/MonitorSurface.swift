import AppKit
import SwiftUI

struct MonitorSurface: NSViewRepresentable {
    let draw: (CGContext, CGRect) -> Void

    func makeNSView(context: Context) -> Surface {
        let surface = Surface()
        surface.wantsLayer = true
        return surface
    }

    func updateNSView(_ view: Surface, context: Context) {
        view.render = draw
        view.needsDisplay = true
    }

    final class Surface: NSView {
        var render: ((CGContext, CGRect) -> Void)?
        override var isFlipped: Bool { true }

        override func draw(_ dirtyRect: NSRect) {
            guard let context = NSGraphicsContext.current?.cgContext else { return }
            render?(context, bounds)
        }

        override func hitTest(_ point: NSPoint) -> NSView? { nil }
    }
}
