import Foundation

struct HomeAssistant {
    let url: URL
    let token: String
    var session = URLSession.shared

    func request(_ path: String, body: [String: Any]? = nil) async throws -> Data {
        var request = URLRequest(url: url.appendingPathComponent("api/" + path), timeoutInterval: 8)
        request.setValue("Bearer \(token)", forHTTPHeaderField: "Authorization")
        if let body {
            request.httpMethod = "POST"
            request.setValue("application/json", forHTTPHeaderField: "Content-Type")
            request.httpBody = try JSONSerialization.data(withJSONObject: body)
        }
        let (data, response) = try await session.data(for: request)
        let status = (response as? HTTPURLResponse)?.statusCode ?? 0
        guard status == 200 else { throw Failure(status: status) }
        return data
    }

    struct Failure: LocalizedError {
        let status: Int
        var errorDescription: String? {
            status == 401 ? "Home Assistant rejected the token" : "Home Assistant error \(status)"
        }
    }
}

@MainActor
final class Fan: ObservableObject {
    static let entity = "fan.vallox"
    /// The profiles whose speed can be set.
    static let profiles = ["home", "away", "boost"]
    /// The knob never goes lower, so it cannot switch the ventilation off by accident.
    static let slowest = 10.0

    @Published private(set) var speed = 0.0
    @Published private(set) var profile = ""
    @Published private(set) var isOn = false
    @Published private(set) var isLoaded = false
    @Published private(set) var error: String?
    /// A speed that Home Assistant does not have yet.
    @Published private(set) var unsent: Int?

    private let home: HomeAssistant
    private let settle: Duration
    private var edits = 0
    /// Home Assistant can report the old speed for some seconds after a change.
    private var expected: (speed: Int, until: Date)?

    init(_ home: HomeAssistant, settle: Duration = .milliseconds(400)) {
        self.home = home
        self.settle = settle
    }

    var isAdjustable: Bool { isLoaded && isOn && Self.profiles.contains(profile) }

    /// Polls until cancelled. Turning is ignored until the first answer, so a woken watch never works from an old value.
    func follow() async {
        isLoaded = false
        while !Task.isCancelled {
            await refresh()
            try? await Task.sleep(for: .seconds(3))
        }
    }

    func refresh() async {
        struct State: Decodable {
            struct Attributes: Decodable { let percentage: Double?; let preset_mode: String? }
            let state: String
            let attributes: Attributes
        }
        let before = edits
        do {
            let state = try JSONDecoder().decode(State.self, from: await home.request("states/\(Self.entity)"))
            guard edits == before, unsent == nil else { return }
            guard state.state == "on" || state.state == "off" else {
                isLoaded = false
                error = "Ventilation is \(state.state)"
                return
            }
            let reported = state.attributes.percentage ?? 0
            if let expected, expected.speed != Int(reported), expected.until > .now { return }
            expected = nil
            speed = reported
            profile = state.attributes.preset_mode ?? ""
            isOn = state.state == "on"
            isLoaded = true
            error = nil
        } catch {
            guard !Task.isCancelled else { return }
            isLoaded = false
            self.error = error.localizedDescription
        }
    }

    /// Shows the speed at once and sends it when the knob has come to rest.
    func turn(to value: Double) {
        let value = min(max(value.rounded(), Self.slowest), 100)
        guard isAdjustable, value != speed else { return }
        speed = value
        edits += 1
        let idle = unsent == nil
        unsent = Int(value)
        if idle { Task { await sendWhenSettled() } }
    }

    private func sendWhenSettled() async {
        while let value = unsent {
            let edit = edits
            try? await Task.sleep(for: settle)
            guard edits == edit else { continue }
            let sent = await call("set_percentage", ["percentage": value])
            if edits == edit || !sent { unsent = nil }
            expected = sent ? (value, .now + 15) : nil
        }
    }

    func select(_ profile: String) async {
        guard unsent == nil else { return }
        if await call("set_preset_mode", ["preset_mode": profile]) { await refresh() }
    }

    func turnOn() async {
        if await call("turn_on") { await refresh() }
    }

    private func call(_ service: String, _ data: [String: Any] = [:]) async -> Bool {
        edits += service == "set_percentage" ? 0 : 1
        expected = nil
        do {
            _ = try await home.request("services/fan/\(service)", body: data.merging(["entity_id": Self.entity]) { $1 })
            error = nil
            return true
        } catch {
            isLoaded = false
            self.error = error.localizedDescription
            return false
        }
    }
}
