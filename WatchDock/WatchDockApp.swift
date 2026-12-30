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
                VentilationView(fan: Fan(home))
            } else {
                Text("Fill in Secrets.xcconfig and install again.")
            }
        }
    }
}

struct VentilationView: View {
    @StateObject private var fan: Fan
    @Environment(\.scenePhase) private var phase
    @FocusState private var hasCrown: Bool

    init(fan: @autoclosure @escaping () -> Fan) {
        _fan = StateObject(wrappedValue: fan())
    }

    var body: some View {
        VStack(spacing: 8) {
            Text("Ventilation").font(.headline)
            speed
            if let error = fan.error {
                Text(error).font(.footnote).foregroundStyle(.red).lineLimit(3).minimumScaleFactor(0.7)
            }
            if fan.isLoaded && !fan.isOn {
                Button("Turn on") { Task { await fan.turnOn() } }
            } else {
                HStack {
                    profile("home", "Home", "house.fill")
                    profile("away", "Away", "figure.walk")
                    profile("boost", "Boost", "wind")
                }
                .disabled(!fan.isLoaded || fan.unsent != nil)
            }
        }
        .task(id: phase) {
            guard phase == .active else { return }
            hasCrown = true
            await fan.follow()
        }
    }

    private var speed: some View {
        VStack(spacing: 4) {
            Text(!fan.isLoaded ? "–" : fan.isOn ? "\(Int(fan.speed)) %" : "Off")
                .font(.system(size: 48, weight: .semibold, design: .rounded))
                .monospacedDigit()
                .opacity(fan.unsent == nil ? 1 : 0.6)
            ProgressView(value: fan.isLoaded && fan.isOn ? fan.speed : 0, total: 100)
        }
        .accessibilityElement()
        .accessibilityLabel("Fan speed")
        .accessibilityValue(!fan.isLoaded ? "Unknown" : fan.isOn ? "\(Int(fan.speed)) percent" : "Off")
        .accessibilityAdjustableAction { fan.turn(to: fan.speed + ($0 == .increment ? 5 : -5)) }
        .focusable()
        .focused($hasCrown)
        .digitalCrownRotation(
            Binding(get: { fan.speed }, set: { fan.turn(to: $0) }),
            from: 0, through: 100, by: 1, sensitivity: .medium
        )
    }

    private func profile(_ id: String, _ name: String, _ icon: String) -> some View {
        Button { Task { await fan.select(id) } } label: { Image(systemName: icon) }
            .foregroundStyle(fan.profile == id ? .black : .white)
            .background(fan.profile == id ? .cyan : .clear, in: Capsule())
            .accessibilityLabel(name)
            .accessibilityAddTraits(fan.profile == id ? .isSelected : [])
    }
}
