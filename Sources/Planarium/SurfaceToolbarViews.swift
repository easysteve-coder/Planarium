import SwiftUI
import PlanariumApplication
import PlanariumDomain
import PlanariumKit

/// The draw tools of the surface editor; the cell editor shows its own cell tools instead.
struct SurfaceDrawTools: View {
    @ObservedObject var model: SurfaceEditorModel
    @ObservedObject var editor: CanvasSession
    var body: some View {
        HStack(spacing: 4) {
            ForEach(SurfaceTool.allCases, id: \.self) { tool in
                let on = model.tool == tool && editor.presentation.tool == .select
                FieldToolbarToolButton(title: tool.label, symbol: tool.symbol, on: on, id: "field.surface.\(tool.rawValue)") { model.select(tool: tool) }
            }
        }.fixedSize()
    }
}

/// Hand or audition in the surface editor.
struct SurfaceCanvasToolButton: View {
    @ObservedObject var editor: CanvasSession
    let tool: MetricCanvasTool
    var body: some View {
        FieldToolbarToolButton(title: tool.label, symbol: tool.symbol, on: editor.presentation.tool == tool, id: "field.tool.\(tool.rawValue)") { editor.select(tool: tool) }
            .fixedSize()
    }
}

struct FieldToolbarToolButton: View {
    let title: String, symbol: String, on: Bool, id: String
    let action: () -> Void
    var body: some View {
        Button(action: action) { FieldToolbarIconLabel(title: title, symbol: symbol) }
            .buttonStyle(.plain).help(title).iconAccessibility(title).padding(6)
            .foregroundColor(on ? .black : .white)
            .background(on ? StageTheme.amber : HelmutChrome.control)
            .cornerRadius(4)
            .accessibilityValue(on ? "selected" : "not selected")
            .accessibilityIdentifier(id)
    }
}

/// A themed toolbar section (Owner 22.11.2026): a framed group whose header folds it to one button.
/// The fold state lives in the workspace preferences; folding never changes the selected tool. A section
/// that does not fit the field (`overflow`) stays folded and its header opens the tools in a popover.
struct FieldToolbarSection<Content: View>: View {
    let title: String
    let symbol: String
    let id: String
    let collapsed: Bool
    let overflow: Bool
    let labels: Bool
    let toggle: () -> Void
    let content: Content
    @State private var panel = false
    init(title: String, symbol: String, id: String, collapsed: Bool, overflow: Bool = false, labels: Bool = false,
         toggle: @escaping () -> Void, @ViewBuilder content: () -> Content) {
        self.title = title; self.symbol = symbol; self.id = id; self.collapsed = collapsed; self.overflow = overflow
        self.labels = labels; self.toggle = toggle; self.content = content()
    }
    private var folded: Bool { collapsed || overflow }
    private var help: String {
        if overflow { return "\(title) · the field is too narrow to open these tools here · click shows them in a panel" }
        return collapsed ? "\(title) · click to show these tools" : "\(title) · click to fold these tools away"
    }
    var body: some View {
        HStack(spacing: 4) {
            Button { if overflow { panel.toggle() } else { toggle() } } label: {
                HStack(spacing: 3) {
                    Image(systemName: folded ? "chevron.right" : "chevron.down")
                        .font(.system(size: 8, weight: .bold)).frame(width: 8)
                    FieldToolbarIconLabel(title: title, symbol: symbol)
                }
                .padding(.vertical, 6).padding(.horizontal, 3)
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .foregroundColor(.secondary)
            .help(help)
            .iconAccessibility(title)
            .accessibilityValue(overflow ? "in a panel" : collapsed ? "collapsed" : "expanded")
            .accessibilityHint(overflow ? "Shows the \(title.lowercased()) tools in a panel"
                               : collapsed ? "Shows the \(title.lowercased()) tools" : "Folds the \(title.lowercased()) tools away")
            .accessibilityIdentifier("field.section.\(id)")
            .popover(isPresented: Binding(get: { panel && overflow }, set: { panel = $0 }), arrowEdge: .bottom) {
                HStack(spacing: 4) { content }
                    .padding(8).fixedSize()
                    .environment(\.fieldToolbarLabels, labels)
                    .controlSize(.small)
                    .accessibilityIdentifier("field.section.\(id).panel")
            }
            if !folded { content }
        }
        // Horizontal inset only: a section row is exactly as tall as a button row.
        .padding(.horizontal, 2)
        .background(RoundedRectangle(cornerRadius: 6).fill(Color.white.opacity(0.04)))
        .overlay(RoundedRectangle(cornerRadius: 6).stroke(Color.white.opacity(0.14), lineWidth: 1))
        .fixedSize()
    }
}

/// Toggle switch between the cell editor and the surface editor (Owner 18.11.2026: a switch like on
/// hardware, not buttons). The lever points to the active mode; both mode names stay visible.
/// One click flips it. Its width is fixed so the toolbar layout can reserve it exactly.
struct SurfaceModeButton: View {
    @ObservedObject var model: SurfaceEditorModel
    @Environment(\.fieldToolbarLabels) private var labels
    /// Outer width including padding; `FieldToolbarLayout` reserves exactly this.
    nonisolated static func width(labels: Bool) -> CGFloat { labels ? 92 : 118 }

    var body: some View {
        let surfaces = model.mode == .surfaces
        Button { model.setMode(surfaces ? .cells : .surfaces) } label: {
            Group {
                if labels {
                    VStack(spacing: 3) {
                        ModeSwitch(right: surfaces).frame(width: 32, height: 18)
                        HStack(spacing: 0) { name("Cells", on: !surfaces); Spacer(minLength: 6); name("Surfaces", on: surfaces) }
                    }
                } else {
                    HStack(spacing: 7) { name("Cells", on: !surfaces); ModeSwitch(right: surfaces).frame(width: 30, height: 16); name("Surfaces", on: surfaces) }
                }
            }
            .padding(6)
            .frame(width: Self.width(labels: labels))
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .background(HelmutChrome.control).cornerRadius(4)
        .help(surfaces ? "Surface editor: draw and edit whole surfaces · click to switch to the cell editor"
                       : "Cell editor: edit single cells like in older presets · click to switch to the surface editor")
        .accessibilityLabel("Editor mode").accessibilityValue(surfaces ? "Surfaces" : "Cells")
        .accessibilityHint("Switches between the cell editor and the surface editor")
        .accessibilityIdentifier("field.surface.mode")
    }

    private func name(_ text: String, on: Bool) -> some View {
        Text(text).font(.system(size: 10, weight: on ? .semibold : .regular)).lineLimit(1).fixedSize()
            .foregroundColor(on ? StageTheme.amber : .secondary)
    }
}

/// A plain slide switch: a pill-shaped track with a filled knob on the active side.
struct ModeSwitch: View {
    let right: Bool
    var body: some View {
        GeometryReader { proxy in
            let size = proxy.size
            let inset: CGFloat = 2
            let knob = size.height - inset * 2
            ZStack(alignment: right ? .trailing : .leading) {
                Capsule().fill(Color(white: 0.22)).overlay(Capsule().stroke(Color(white: 0.5), lineWidth: 1))
                Circle().fill(StageTheme.amber).frame(width: knob, height: knob).padding(inset)
            }
        }
        .animation(.easeOut(duration: 0.12), value: right)
        .accessibilityHidden(true)
    }
}

/// Replaces the cell-size group in the surface editor: the measuring grid is an optional aid, off by default.
struct SurfaceGridGroup: View {
    @ObservedObject var model: SurfaceEditorModel
    let cells: AnyView
    var body: some View {
        if model.mode == .surfaces {
            IconToggle("Measuring grid", symbol: "grid", isOn: Binding(get: { model.showsGrid }, set: { model.setShowsGrid($0) }))
                .help("Show a 10 cm / 10° measuring grid as an alignment aid. It changes nothing in the instrument.")
                .fixedSize()
        } else { cells }
    }
}

/// What is selected, in the words the surface editor uses.
struct SurfaceSummaryText: View {
    @ObservedObject var model: SurfaceEditorModel
    @ObservedObject var editor: CanvasSession
    var body: some View {
        let count = editor.selection.surfaceIDs.count
        let all = editor.workspace.layers.count
        Text(count == 0 ? "\(all) \(all == 1 ? "layer" : "layers")" : "\(count) \(count == 1 ? "surface" : "surfaces") selected")
            .font(.caption.monospacedDigit()).lineLimit(1).foregroundColor(.secondary)
    }
}
