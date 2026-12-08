import Testing
import AppKit
@testable import RedpenBar

@MainActor
struct PanelGeometryTests {
    /// Closing a section must shrink the window back, still hanging from the
    /// same top edge, rather than leaving the content adrift in a tall window.
    @Test func shrinksToContentAndKeepsTheTopEdge() {
        let window = NSPanel(contentRect: NSRect(x: 100, y: 200, width: 400, height: 900),
                             styleMask: [.nonactivatingPanel], backing: .buffered, defer: true)
        let frame = PanelGeometry.frame(for: window, contentHeight: 300, top: 1000)
        #expect(frame.maxY == 1000)
        #expect(window.contentRect(forFrameRect: frame).height == 300)
        #expect(frame.minX == 100 && frame.width == window.frame.width)
    }
}
