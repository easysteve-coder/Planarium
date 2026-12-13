import AppKit
import PlanariumDomain
import PlanariumPresets

final class PresetMenuTarget: NSObject {
    let chooseName: (String) -> Void
    let chooseFilter: (PresetSourceFilter) -> Void
    init(_ chooseName: @escaping (String) -> Void, filter chooseFilter: @escaping (PresetSourceFilter) -> Void = { _ in }) {
        self.chooseName = chooseName; self.chooseFilter = chooseFilter
    }
    /// Loads by the item's identity, never by its shown title.
    @objc func choose(_ sender: NSMenuItem) {
        guard let identity = sender.representedObject as? String else { return }
        chooseName(identity)
    }
    @objc func filter(_ sender: NSMenuItem) {
        guard let raw = sender.representedObject as? String, let value = PresetSourceFilter(rawValue: raw) else { return }
        chooseFilter(value)
    }
}

/// AppKit's actual menu tooltip, including before a preset is loaded.
/// SwiftUI picker-row help does not provide a reliable native menu tooltip.
/// Grouped (owner 18.11.2026): the input filter on top, then one submenu per
/// category and the owner's presets; a section header is never loadable.
enum PresetSelectionMenu {
    static func make(sections: [PresetMenuSection], filter: PresetSourceFilter, summaries: [String: String],
                     selected: String?, target: PresetMenuTarget) -> NSMenu {
        let menu = NSMenu(); menu.autoenablesItems = false
        for option in PresetSourceFilter.allCases {
            let item = NSMenuItem(title: option.title, action: #selector(PresetMenuTarget.filter(_:)), keyEquivalent: "")
            item.target = target; item.representedObject = option.rawValue
            item.state = option == filter ? .on : .off
            menu.addItem(item)
        }
        menu.addItem(.separator())
        for section in sections {
            let submenu = NSMenu(title: section.title); submenu.autoenablesItems = false
            for entry in section.entries {
                submenu.addItem(item(entry, summaries: summaries, selected: selected, target: target))
            }
            let header = NSMenuItem(title: "\(section.title) (\(section.entries.count))", action: nil, keyEquivalent: "")
            header.submenu = submenu
            // The section holding the loaded preset carries the mark.
            header.state = section.entries.contains { $0.identity == selected } ? .on : .off
            menu.addItem(header)
        }
        return menu
    }

    private static func item(_ entry: PresetMenuEntry, summaries: [String: String], selected: String?, target: PresetMenuTarget) -> NSMenuItem {
        let item = NSMenuItem(title: entry.title, action: #selector(PresetMenuTarget.choose(_:)), keyEquivalent: "")
        item.target = target; item.representedObject = entry.identity
        item.state = entry.identity == selected ? .on : .off
        let summary = PresetSummaryPresentation(summaries[entry.identity] ?? "").tooltip
        let input = entry.source.map { "Plays with: \($0.title)" }
        let tooltip = [input, summary.isEmpty ? nil : summary].compactMap { $0 }.joined(separator: "\n\n")
        item.toolTip = tooltip.isEmpty ? nil : tooltip
        return item
    }
}
