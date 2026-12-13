import AppKit
import SwiftUI
import PlanariumDomain
import PlanariumKit

/// Pure presentation of a send level: the fader law of the strip (−∞…+6 dB),
/// so a send and a fader at the same position play the same gain.
enum SendDisplay {
    static func position(forDecibels decibels: Double) -> Double {
        decibels <= -120 ? 0 : FaderLaw.position(forGain: pow(10, decibels / 20))
    }
    static func decibels(forPosition position: Double) -> Double {
        let gain = FaderLaw.gain(forPosition: min(1, max(0, position)))
        return gain <= 0 ? -120 : max(-120, min(InstrumentChannel.maximumLevelDecibels, 20 * log10(gain)))
    }
    /// Vertical drag: 120 pt cover the whole travel, upwards is louder.
    static func dragged(startDecibels: Double, translationY: Double) -> Double {
        decibels(forPosition: position(forDecibels: startDecibels) - translationY / 120)
    }
    /// One scroll step of 1 dB (0.1 with Option). At −∞ only an upward step
    /// opens the send, at its entry level of −60 dB.
    static func scrolled(_ decibels: Double, up: Bool, fine: Bool) -> Double {
        if decibels <= -120 { return up ? -60 : -120 }
        return min(InstrumentChannel.maximumLevelDecibels, max(-120, decibels + (up ? 1 : -1) * (fine ? 0.1 : 1)))
    }
    static func label(_ decibels: Double) -> String {
        decibels <= -120 ? "−∞" : String(format: "%.1f", decibels)
    }
    static func busTitle(_ bus: Int, aux: [AuxChannel]) -> String {
        let name = aux.first { $0.bus == bus }?.name ?? ""
        return name.isEmpty || name == "Aux \(bus)" ? "Bus \(bus)" : "Bus \(bus) · \(name)"
    }
    static func help(_ send: ChannelSend, aux: [AuxChannel]) -> String {
        "Send to \(busTitle(send.bus, aux: aux)) · \(label(send.levelDecibels)) dB · \(send.preFader ? "pre fader" : "post fader")"
            + (send.bypassed ? " · off" : "") + " · drag the knob, double-click for 0 dB, click the bus for choices"
    }
}

/// Up to eight sends of a playing strip, Logic-like: a small level knob and a
/// bus chip per slot, one empty chip to add a send. Choosing a new bus adds its
/// aux strip (model). The bus choice and tap are authoring; level and on/off
/// are mixer moves and stay available while performing.
struct SendSlotsView: View {
    let sends: [ChannelSend]
    let aux: [AuxChannel]
    let locked: Bool
    let chooseBus: (UUID?, Int?) -> Void
    let update: (ChannelSend) -> Void
    var onEditing: (Bool) -> Void = { _ in }
    /// Sends the audio host could not build, and a change waiting for audio.
    var failures: [UUID: String] = [:]
    var notice: String? = nil
    var retry: () -> Void = {}

    var body: some View {
        VStack(spacing: 2) {
            ForEach(sends) { send in row(send) }
            if notice != nil || !failures.isEmpty {
                Button(action: retry) {
                    Image(systemName: notice != nil ? "hourglass" : "arrow.clockwise")
                        .font(.system(size: StudioMaterials.labelSize)).foregroundColor(.orange)
                        .frame(maxWidth: .infinity, minHeight: 20)
                }
                .buttonStyle(.plain)
                .help((notice ?? "A send could not be built") + " · click to try again")
                .accessibilityLabel("Try sends again")
                .accessibilityIdentifier("strip.send.retry")
            }
            if sends.count < ChannelSend.maximumPerChannel && !locked {
                Menu { busItems(current: nil) } label: {
                    Text("Sends").font(.system(size: StudioMaterials.labelSize, weight: .semibold)).foregroundColor(.white.opacity(0.6))
                        .accessibilityLabel("Add send")
                }
                .menuStyle(.borderlessButton).menuIndicator(.hidden)
                .frame(maxWidth: .infinity, minHeight: 20, maxHeight: 20)
                .background(StudioPlastic(tint: HelmutChrome.controlRaised, pressed: false)).cornerRadius(3)
                .help("Add a send to a bus. The first send to a bus adds its aux channel.")
                .accessibilityIdentifier("strip.send.add")
                .inspectorLayoutProbe("mixer.send.add")
            }
        }
    }
    private func row(_ send: ChannelSend) -> some View {
        HStack(spacing: 3) {
            SendLevelKnob(decibels: send.levelDecibels, set: { value in var next = send; next.levelDecibels = value; update(next) },
                          onEditing: onEditing)
                .frame(width: 20, height: 20)
            Menu {
                if !locked { busItems(current: send) ; Divider() }
                if failures[send.id] != nil { Button("Try again") { retry() } }
                Button(send.bypassed ? "Turn send on" : "Turn send off") { var next = send; next.bypassed.toggle(); update(next) }
                if !locked {
                    SelectionMenuItem("Pre fader", selected: send.preFader) { var next = send; next.preFader.toggle(); update(next) }
                    Divider()
                    Button("Remove send") { chooseBus(send.id, nil) }
                }
            } label: {
                Text("B\(send.bus)" + (send.preFader ? "ᵖ" : "") + (failures[send.id] == nil ? "" : " !"))
                    .font(.system(size: StudioMaterials.labelSize, weight: .semibold).monospacedDigit()).lineLimit(1)
                    .foregroundColor(.white.opacity(send.bypassed ? 0.5 : 1))
            }
            .menuStyle(.borderlessButton).menuIndicator(.hidden)
            .frame(maxWidth: .infinity, minHeight: 20, maxHeight: 20)
            .background(StudioPlastic(tint: failures[send.id] != nil ? .orange : send.bypassed ? HelmutChrome.controlRaised : HelmutChrome.blue,
                                      pressed: send.bypassed))
            .cornerRadius(3)
        }
        .help(failures[send.id].map { "Send unavailable: \($0)" } ?? SendDisplay.help(send, aux: aux))
        .accessibilityElement(children: .contain)
        .accessibilityIdentifier("strip.send.\(send.bus)")
    }
    @ViewBuilder private func busItems(current: ChannelSend?) -> some View {
        let taken = Set(sends.filter { $0.id != current?.id }.map(\.bus))
        ForEach(Array(AuxChannel.busRange), id: \.self) { bus in
            SelectionMenuItem(SendDisplay.busTitle(bus, aux: aux), selected: current?.bus == bus) { chooseBus(current?.id, bus) }
                .disabled(taken.contains(bus))
        }
    }
}

/// The input slot of an aux return, Logic-like at the top of the strip: its
/// bus and how many strips send to it; the menu names the senders.
enum AuxInputDisplay {
    /// Sending strips in mixer order, by name or number; a switched-off send is marked.
    static func senders(bus: Int, channels: [InstrumentChannel]) -> [String] {
        channels.enumerated().compactMap { index, channel in
            guard let send = channel.sends.first(where: { $0.bus == bus }) else { return nil }
            let name = channel.name.isEmpty ? "Channel \(index + 1)" : channel.name
            return name + (send.bypassed ? " (off)" : "")
        }
    }
    static func title(bus: Int, senders: Int) -> String { senders == 0 ? "Bus \(bus)" : "Bus \(bus) · \(senders)" }
    static func help(bus: Int, senders: Int) -> String {
        "Input: bus \(bus) · " + (senders == 0 ? "no send yet" : senders == 1 ? "1 send" : "\(senders) sends") + " · click to see which channels send here"
    }
}

struct AuxInputSlot: View {
    let bus: Int
    let channels: [InstrumentChannel]
    var body: some View {
        let senders = AuxInputDisplay.senders(bus: bus, channels: channels)
        Menu {
            if senders.isEmpty { Text("No channel sends to bus \(bus)") }
            ForEach(Array(senders.enumerated()), id: \.offset) { _, name in Text("◂ " + name) }
        } label: {
            Text(AuxInputDisplay.title(bus: bus, senders: senders.count))
                .font(.system(size: StudioMaterials.labelSize, weight: .semibold).monospacedDigit()).lineLimit(1)
                .foregroundColor(.white)
        }
        .menuStyle(.borderlessButton).menuIndicator(.hidden)
        .frame(maxWidth: .infinity, minHeight: 20, maxHeight: 20)
        .background(StudioPlastic(tint: HelmutChrome.aux, pressed: false)).cornerRadius(3)
        .padding(.vertical, 4)
        .help(AuxInputDisplay.help(bus: bus, senders: senders.count))
        .accessibilityLabel("Aux input, bus \(bus), \(senders.count) sends")
        .accessibilityIdentifier("strip.aux.input")
        .inspectorLayoutProbe("mixer.aux.input")
    }
}

/// A send's level knob: vertical drag over the strip's fader law, Option for
/// fine moves, double-click for 0 dB, scroll steps of 1 dB.
struct SendLevelKnob: View {
    let decibels: Double
    let set: (Double) -> Void
    var onEditing: (Bool) -> Void = { _ in }
    @StateObject private var drag = ControlDragSession()
    var body: some View {
        let shown = drag.displayed ?? decibels
        let position = SendDisplay.position(forDecibels: shown)
        ZStack {
            Circle().fill(Color.black.opacity(0.4))
            Circle().trim(from: 0, to: 0.75 * position).stroke(HelmutChrome.blue, lineWidth: 2)
                .rotationEffect(.degrees(135)).padding(1)
            Capsule().fill(Color.white.opacity(0.75)).frame(width: 1.5, height: 5).offset(y: -5)
                .rotationEffect(.degrees(-135 + 270 * position))
        }
        .contentShape(Circle())
        .gesture(DragGesture(minimumDistance: 1)
            .onChanged { event in
                drag.begin(decibels, write: set, editing: onEditing)
                let translation = drag.translated(Double(event.translation.height), fine: NSEvent.modifierFlags.contains(.option))
                drag.change(SendDisplay.dragged(startDecibels: drag.initial ?? decibels, translationY: translation), live: true)
            }
            .onEnded { _ in drag.finish() })
        .onDisappear { drag.cancel(); drag.finish() }
        .simultaneousGesture(TapGesture(count: 2).onEnded { drag.cancel(); drag.finish(); set(0) })
        .modifier(ControlScrollAction { delta, fine in set(SendDisplay.scrolled(decibels, up: delta > 0, fine: fine)) })
        .accessibilityElement(children: .ignore)
        .accessibilityLabel("Send level")
        .accessibilityValue(SendDisplay.label(shown) + " dB")
        .accessibilityAdjustableAction { direction in
            switch direction {
            case .increment: set(SendDisplay.scrolled(decibels, up: true, fine: false))
            case .decrement: set(SendDisplay.scrolled(decibels, up: false, fine: false))
            @unknown default: break
            }
        }
    }
}
