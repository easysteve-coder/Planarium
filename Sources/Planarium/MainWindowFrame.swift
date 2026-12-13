import SwiftUI
import AppKit

/// Size of the main window (Owner 18.11.2026, „wie bei FoF“; taken over from FIRSTofFIFTH,
/// same author and licence): without a saved frame the window fills 92 % of width and
/// height of the visible screen, centred. Afterwards the size and position the user set
/// are kept under their own autosave name. Full screen is left alone.
struct MainWindowFrame: NSViewRepresentable {
    static let autosaveName = "PlanariumMainWindow"
    static let screenFraction: CGFloat = 0.92

    func makeNSView(context: Context) -> NSView { Probe() }
    func updateNSView(_ nsView: NSView, context: Context) {}

    /// Frame for the first start: share of the visible area, centred; at least `minSize`, unless the screen is smaller.
    static func initialFrame(visible v: NSRect, minSize: NSSize) -> NSRect {
        let w = min(v.width, max(minSize.width, (v.width * screenFraction).rounded()))
        let h = min(v.height, max(minSize.height, (v.height * screenFraction).rounded()))
        return NSRect(x: (v.midX - w / 2).rounded(), y: (v.midY - h / 2).rounded(), width: w, height: h)
    }

    final class Probe: NSView {
        private var applied = false

        override func viewDidMoveToWindow() {
            super.viewDidMoveToWindow()
            guard !applied, let window else { return }
            applied = true
            // After SwiftUI's own initial size, otherwise it overrides this frame.
            DispatchQueue.main.async {
                defer { window.setFrameAutosaveName(MainWindowFrame.autosaveName) }
                guard !window.styleMask.contains(.fullScreen),
                      !window.setFrameUsingName(MainWindowFrame.autosaveName),
                      let visible = (window.screen ?? NSScreen.main)?.visibleFrame else { return }
                window.setFrame(MainWindowFrame.initialFrame(visible: visible, minSize: window.minSize), display: true)
            }
        }
    }
}
