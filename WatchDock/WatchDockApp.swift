import SwiftUI

@main
struct WatchDockApp: App {
    private let home: HomeAssistant? = {
        let info = Bundle.main.infoDictionary
        guard let token = info?["HAToken"] as? String, !token.isEmpty,
              let address = info?["HAURL"] as? String, let url = URL(string: address) else { return nil }
        return HomeAssistant(url: url, token: token)
    }()

    var body: some Scene {
        WindowGroup {
            if let home {
                PagesView(home: home)
            } else {
                Text("Fill in Secrets.xcconfig and install again.")
            }
        }
    }
}

/// Swipe sideways between the devices. A crown press cannot be used to go back, so there is nothing to go back from.
struct PagesView: View {
    @State private var devices: [Device]
    @State private var page = Kind.ventilation

    init(home: HomeAssistant) {
        _devices = State(initialValue: Kind.allCases.map { Device($0, home) })
    }

    var body: some View {
        TabView(selection: $page) {
            ForEach(devices, id: \.kind) { device in
                // Built only while shown, so the visible page has the crown and is the only one polling.
                Group {
                    if page == device.kind { DeviceView(device: device) } else { Color.clear }
                }
                .tag(device.kind)
            }
        }
        .tabViewStyle(.page)
    }
}

struct DeviceView: View {
    @ObservedObject var device: Device
    @Environment(\.scenePhase) private var phase
    @FocusState private var hasCrown: Bool

    var body: some View {
        VStack(spacing: 6) {
            Text(device.kind.name).font(.headline).lineLimit(1).minimumScaleFactor(0.8)
            dial
            if let error = device.error {
                Text(error).font(.footnote).foregroundStyle(.red).lineLimit(2).minimumScaleFactor(0.7)
            }
            buttons
        }
        .padding(.horizontal, 4)
        .task(id: phase) {
            guard phase == .active else { return }
            hasCrown = true
            await device.follow()
        }
    }

    private var isOff: Bool {
        switch device.kind {
        case .ventilation: !device.isOn
        case .light: device.value == 0
        case .blinds: false
        }
    }

    private var text: String {
        !device.isLoaded ? "–" : isOff ? "Off" : "\(Int(device.value)) %"
    }

    private var color: Color {
        switch device.kind {
        case .ventilation: .cyan
        case .blinds: .orange
        case .light: .yellow
        }
    }

    private var dial: some View {
        VStack(spacing: 4) {
            Text(text)
                .font(.system(size: 46, weight: .semibold, design: .rounded))
                .monospacedDigit()
                .opacity(device.unsent == nil ? 1 : 0.6)
            ProgressView(value: device.isLoaded && !isOff ? device.value : 0, total: 100).tint(color)
        }
        .accessibilityElement()
        .accessibilityLabel(device.kind.name)
        .accessibilityValue(device.isLoaded ? text : "Unknown")
        .accessibilityAdjustableAction { device.turn(to: device.value + ($0 == .increment ? 5 : -5)) }
        .focusable()
        .focused($hasCrown)
        .digitalCrownRotation(
            Binding(get: { device.value }, set: { device.turn(to: $0) }),
            from: 0, through: 100, by: 1, sensitivity: .medium
        )
    }

    @ViewBuilder
    private var buttons: some View {
        let idle = device.isLoaded && device.unsent == nil
        switch device.kind {
        case .ventilation:
            if device.isLoaded && !device.isOn {
                Button("Turn on") { Task { await device.press("fan/turn_on") } }
            } else {
                HStack {
                    profile("home", "Home", "house.fill")
                    profile("away", "Away", "figure.walk")
                    profile("boost", "Boost", "wind")
                }
                .disabled(!idle)
            }
        case .blinds:
            HStack {
                button("Open", "chevron.up", "cover/open_cover").disabled(!idle)
                // Always usable: stopping must never wait.
                Button { Task { await device.stop() } } label: { Image(systemName: "stop.fill") }
                    .accessibilityLabel("Stop")
                button("Close", "chevron.down", "cover/close_cover").disabled(!idle)
            }
        case .light:
            HStack {
                button("Off", "power", "light/turn_off")
                button("Dim", "sun.min.fill", "light/turn_on", ["brightness": Kind.brightness(50)])
                button("Full", "sun.max.fill", "light/turn_on", ["brightness": Kind.brightness(100)])
            }
            .disabled(!idle)
        }
    }

    private func button(_ name: String, _ icon: String, _ service: String, _ data: [String: Any] = [:]) -> some View {
        Button { Task { await device.press(service, data) } } label: { Image(systemName: icon) }
            .accessibilityLabel(name)
    }

    private func profile(_ id: String, _ name: String, _ icon: String) -> some View {
        button(name, icon, "fan/set_preset_mode", ["preset_mode": id])
            .foregroundStyle(device.profile == id ? .black : .white)
            .background(device.profile == id ? .cyan : .clear, in: Capsule())
            .accessibilityAddTraits(device.profile == id ? .isSelected : [])
    }
}
