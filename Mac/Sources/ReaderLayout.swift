import SwiftUI
import AppKit

struct ReaderLayout {
    static let sidebarRange: ClosedRange<Double> = 165...320
    static let listRange: ClosedRange<Double> = 235...490
    static let divider = 1.0
    private let columnBudget: Double
    let sidebar: Double
    let list: Double

    init(width: Double, sidebar preferredSidebar: Double, list preferredList: Double) {
        columnBudget = width - 300 - 2 * Self.divider
        sidebar = Self.fit(preferredSidebar, in: Self.sidebarRange, available: columnBudget - Self.listRange.lowerBound)
        list = Self.fit(preferredList, in: Self.listRange, available: columnBudget - sidebar)
    }

    private static func fit(_ value: Double, in range: ClosedRange<Double>, available: Double) -> Double {
        max(range.lowerBound, min(value, range.upperBound, available))
    }

    func resizingSidebar(to width: Double) -> Double {
        Self.fit(width, in: Self.sidebarRange, available: columnBudget - list)
    }

    func resizingList(to width: Double) -> Double {
        Self.fit(width, in: Self.listRange, available: columnBudget - sidebar)
    }
}

// Read pointer positions in window coordinates so moving the divider beneath the
// pointer doesn't change the distance measured from the beginning of the drag.
struct ReaderDivider: NSViewRepresentable {
    let width: Double
    let resize: (Double) -> Void

    final class Handle: NSView {
        var width = 0.0
        var resize: ((Double) -> Void)?
        private var start: (x: Double, width: Double)?

        override func resetCursorRects() {
            super.resetCursorRects()
            addCursorRect(bounds, cursor: .resizeLeftRight)
        }

        override func mouseDown(with event: NSEvent) {
            start = (event.locationInWindow.x, width)
        }

        override func mouseDragged(with event: NSEvent) {
            guard let start else { return }
            resize?(start.width + event.locationInWindow.x - start.x)
        }

        override func mouseUp(with event: NSEvent) {
            start = nil
        }
    }

    func makeNSView(context: Context) -> Handle { Handle() }

    func updateNSView(_ view: Handle, context: Context) {
        view.width = width
        view.resize = resize
    }
}
