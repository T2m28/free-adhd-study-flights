import SwiftUI

struct FlightSoundControl: View {
    static let defaultVolume = 0.4
    @Binding var volume: Double
    @Binding var muted: Bool
    var outputNotice: String?
    @Environment(\.locale) private var locale
    @State private var isOpen = false

    private var soundOn: Bool { !muted && volume > 0 }
    private var volumeLabel: String {
        volume.formatted(.percent.precision(.fractionLength(0)).locale(locale))
    }

    var body: some View {
        MapButton(icon: soundOn && outputNotice == nil ? "speaker.wave.2.fill" : "speaker.slash.fill",
                  title: outputNotice.map { "Adjust flight sounds · " + $0 } ?? "Adjust flight sounds") { isOpen.toggle() }
            .accessibilityValue(soundOn ? [volumeLabel, outputNotice].compactMap { $0 }.joined(separator: ", ") : "Muted")
            .popover(isPresented: $isOpen) { settings }
    }

    private var settings: some View {
        VStack(alignment: .leading, spacing: 14) {
            Toggle("Flight sounds", isOn: Binding(get: { soundOn }, set: { enabled in
                if enabled && volume <= 0 { volume = Self.defaultVolume }
                muted = !enabled
            }))
            .font(.headline).toggleStyle(.switch)
            HStack {
                Text("Volume")
                Spacer()
                Text(verbatim: volumeLabel).monospacedDigit()
            }
            Slider(value: Binding(get: { volume }, set: { level in
                let percent = (level * 100).rounded()
                volume = percent / 100
                muted = percent == 0
            }), in: 0...1)
            .accessibilityLabel("Flight sound volume")
            .accessibilityValue(volumeLabel)
            if let outputNotice {
                Divider()
                Label(outputNotice, systemImage: "speaker.slash")
                    .font(.callout).fixedSize(horizontal: false, vertical: true)
                if let settings = URL(string: "x-apple.systempreferences:com.apple.Sound-Settings.extension") {
                    Link("Open sound settings", destination: settings)
                }
            }
        }
        .padding(16).frame(width: 232)
    }
}
