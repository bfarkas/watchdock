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
    private enum Page: Hashable { case device(Kind), dashboard, internet }

    @State private var devices: [Device]
    @State private var dashboard: Board
    @State private var internet: Board
    @State private var page = Page.device(.ventilation)

    init(home: HomeAssistant) {
        _devices = State(initialValue: Kind.allCases.map { Device($0, home) })
        _dashboard = State(initialValue: Board(Board.home, home))
        _internet = State(initialValue: Board(Board.internet, home))
    }

    var body: some View {
        TabView(selection: $page) {
            ForEach(devices, id: \.kind) { device in
                // Built only while shown, so the visible page has the crown and is the only one polling.
                Group {
                    if page == .device(device.kind) { DeviceView(device: device) } else { Color.clear }
                }
                .tag(Page.device(device.kind))
            }
            Group {
                if page == .dashboard { DashboardView(board: dashboard) } else { Color.clear }
            }
            .tag(Page.dashboard)
            Group {
                if page == .internet { InternetView(board: internet) } else { Color.clear }
            }
            .tag(Page.internet)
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

struct Tile: View {
    let name: String, value: String, color: Color

    var body: some View {
        VStack(spacing: 0) {
            Text(value).font(.system(size: 22, weight: .semibold, design: .rounded)).monospacedDigit().foregroundStyle(color)
            Text(name).font(.system(size: 11)).foregroundStyle(.secondary)
        }
        .lineLimit(1)
        .minimumScaleFactor(0.6)
        .frame(maxWidth: .infinity)
        .accessibilityElement(children: .combine)
    }
}

/// Keeps polling while the screen is only dimmed, so a docked watch stays current.
private struct Following: ViewModifier {
    @ObservedObject var board: Board
    @Environment(\.scenePhase) private var phase

    func body(content: Content) -> some View {
        VStack(spacing: 6) {
            content
            if let error = board.error {
                Text(error).font(.footnote).foregroundStyle(.red).lineLimit(2).minimumScaleFactor(0.7)
            }
        }
        .padding(.horizontal, 4)
        .task(id: phase == .background) {
            guard phase != .background else { return }
            await board.follow()
        }
    }
}

struct DashboardView: View {
    @ObservedObject var board: Board

    var body: some View {
        let pickup = board.pickup()
        VStack(spacing: 6) {
            HStack {
                Tile(name: "Outside", value: board.number(Board.outside) + "°", color: .cyan)
                Tile(name: "Humidity in", value: board.number(Board.humidity) + " %", color: .blue)
            }
            HStack {
                Tile(name: "CO₂ ppm", value: board.number(Board.co2),
                     color: (board.text(Board.co2).flatMap(Double.init) ?? 0) < 1000 ? .green : .orange)
                Tile(name: "Power", value: board.number(Board.power) + " W", color: .yellow)
            }
            Tile(name: pickup?.bins ?? "Trash", value: pickup.map { day($0.day) } ?? "–", color: .white)
        }
        .modifier(Following(board: board))
    }

    private func day(_ date: Date) -> String {
        if Calendar.current.isDateInToday(date) { return "Today" }
        if Calendar.current.isDateInTomorrow(date) { return "Tomorrow" }
        return date.formatted(.dateTime.weekday(.abbreviated).day().month(.abbreviated))
    }
}

struct InternetView: View {
    @ObservedObject var board: Board

    var body: some View {
        VStack(spacing: 8) {
            Label(status, systemImage: "globe")
                .font(.system(size: 13))
                .foregroundStyle(board.text(Board.online) == "on" ? .green : .red)
                .lineLimit(1).minimumScaleFactor(0.7)
            HStack {
                Tile(name: "↓ Mbit/s", value: board.number(Board.down, decimals: 1), color: .cyan)
                Tile(name: "↑ Mbit/s", value: board.number(Board.up, decimals: 1), color: .pink)
            }
            VStack(spacing: 2) {
                Text("Today").foregroundStyle(.secondary)
                Text("↓ \(board.number(Board.received)) GB   ↑ \(board.number(Board.sent)) GB").fontWeight(.semibold)
                    .lineLimit(1).minimumScaleFactor(0.7)
            }
            .font(.system(size: 15, design: .rounded))
            // The sensors count in kbit/s.
            Text("Line \(board.number(Board.lineDown, scale: 0.001)) / \(board.number(Board.lineUp, scale: 0.001)) Mbit/s")
                .font(.system(size: 12)).foregroundStyle(.secondary)
        }
        .monospacedDigit()
        .modifier(Following(board: board))
    }

    private var status: String {
        switch board.text(Board.online) {
        case "on":
            guard let since = board.text(Board.since).flatMap({ ISO8601DateFormatter().date(from: $0) }) else { return "Online" }
            let format: Date.FormatStyle = Calendar.current.isDateInToday(since)
                ? .dateTime.hour().minute() : .dateTime.day().month(.abbreviated)
            return "Online since " + since.formatted(format)
        case "off": return "Offline"
        default: return "–"
        }
    }
}
