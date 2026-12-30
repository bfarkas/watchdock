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

/// What the app controls, one page each.
enum Kind: CaseIterable {
    case ventilation, blinds, light

    var entity: String {
        switch self {
        case .ventilation: "fan.vallox"
        case .blinds: "cover.rollo_kitchen"
        case .light: "light.shellydimmer2_48e72968d2fd"
        }
    }

    var name: String {
        switch self {
        case .ventilation: "Ventilation"
        case .blinds: "Kitchen blinds"
        case .light: "Living room"
        }
    }

    /// The ventilation's knob never goes lower, so it cannot switch it off by accident.
    var lowest: Double { self == .ventilation ? 10 : 0 }
    var states: Set<String> { self == .blinds ? ["open", "closed", "opening", "closing"] : ["on", "off"] }
    /// Longer for the blinds, so a pause in turning does not start the motor.
    var settle: Duration { self == .blinds ? .milliseconds(800) : .milliseconds(400) }

    /// The service that sets a value from 0 to 100.
    func command(_ value: Int) -> (service: String, data: [String: Any]) {
        switch self {
        case .ventilation: ("fan/set_percentage", ["percentage": value])
        case .blinds: ("cover/set_cover_position", ["position": value])
        case .light: value == 0 ? ("light/turn_off", [:]) : ("light/turn_on", ["brightness": Self.brightness(value)])
        }
    }

    // The lamp is not linear: the same gamma of 2 as the TRÅDFRI dimmer automation in Home Assistant.
    static func brightness(_ percent: Int) -> Int { max(1, Int((pow(Double(percent) / 100, 2) * 255).rounded())) }
    static func percent(brightness: Double) -> Double { max(1, (sqrt(brightness / 255) * 100).rounded()) }
}

@MainActor
final class Device: ObservableObject {
    /// The ventilation profiles whose speed can be set.
    static let profiles = ["home", "away", "boost"]

    let kind: Kind
    /// Fan speed, blind position (100 is open) or brightness, in percent.
    @Published private(set) var value = 0.0
    @Published private(set) var profile = ""
    @Published private(set) var isOn = false
    @Published private(set) var isLoaded = false
    @Published private(set) var error: String?
    /// A value that Home Assistant does not have yet.
    @Published private(set) var unsent: Int?

    private let home: HomeAssistant
    private let settle: Duration
    private var edits = 0
    private var sender: Task<Void, Never>?
    /// Home Assistant can report the old value for some seconds after a change.
    private var expected: (value: Int, until: Date)?

    init(_ kind: Kind, _ home: HomeAssistant, settle: Duration? = nil) {
        self.kind = kind
        self.home = home
        self.settle = settle ?? kind.settle
    }

    var isAdjustable: Bool {
        isLoaded && (kind != .ventilation || isOn && Self.profiles.contains(profile))
    }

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
            struct Attributes: Decodable {
                let percentage: Double?
                let preset_mode: String?
                let current_position: Double?
                let brightness: Double?
            }
            let state: String
            let attributes: Attributes
        }
        let before = edits
        do {
            let state = try JSONDecoder().decode(State.self, from: await home.request("states/\(kind.entity)"))
            guard edits == before, unsent == nil else { return }
            let attributes = state.attributes
            let reported: Double? = switch kind {
            case .ventilation: attributes.percentage ?? 0
            case .blinds: attributes.current_position
            // Home Assistant counts to 255 and sends nothing when the light is off.
            // The dimmer itself counts in whole percent, so a report this close is the value already shown.
            case .light: attributes.brightness.map {
                    value > 0 && abs($0 - Double(Kind.brightness(Int(value)))) <= 2 ? value : Kind.percent(brightness: $0)
                } ?? 0
            }
            guard kind.states.contains(state.state), let reported else {
                isLoaded = false
                error = "\(kind.name) is \(state.state)"
                return
            }
            if let expected, expected.value != Int(reported), expected.until > .now { return }
            expected = nil
            value = reported
            profile = attributes.preset_mode ?? ""
            isOn = state.state != "off"
            isLoaded = true
            error = nil
        } catch {
            guard !Task.isCancelled else { return }
            isLoaded = false
            self.error = error.localizedDescription
        }
    }

    /// Shows the value at once and sends it when the knob has come to rest.
    func turn(to target: Double) {
        let target = min(max(target.rounded(), kind.lowest), 100)
        guard isAdjustable, target != value else { return }
        value = target
        edits += 1
        let idle = unsent == nil
        unsent = Int(target)
        if idle { sender = Task { await sendWhenSettled() } }
    }

    private func sendWhenSettled() async {
        while let target = unsent {
            let edit = edits
            try? await Task.sleep(for: settle)
            if Task.isCancelled { return }
            guard edits == edit else { continue }
            let command = kind.command(target)
            let sent = await call(command.service, command.data)
            if Task.isCancelled { return }
            if edits == edit || !sent { unsent = nil }
            expected = sent ? (target, .now + 15) : nil
        }
    }

    /// A button. It waits for a turn that is still being sent.
    func press(_ service: String, _ data: [String: Any] = [:]) async {
        guard unsent == nil else { return }
        edits += 1
        expected = nil
        if await call(service, data) { await refresh() }
    }

    /// Stops the blinds, also dropping a position that has not been sent yet.
    func stop() async {
        sender?.cancel()
        unsent = nil
        await press("cover/stop_cover")
    }

    private func call(_ service: String, _ data: [String: Any]) async -> Bool {
        do {
            _ = try await home.request("services/\(service)", body: data.merging(["entity_id": kind.entity]) { $1 })
            error = nil
            return true
        } catch {
            guard !Task.isCancelled else { return false }
            isLoaded = false
            self.error = error.localizedDescription
            return false
        }
    }
}

/// The read-only pages: polls a few entities and shows nothing it did not get.
@MainActor
final class Board: ObservableObject {
    struct Reading: Decodable {
        struct Ignored: Decodable { init(from decoder: Decoder) {} }
        let state: String
        let attributes: [String: Ignored]
    }

    static let outside = "sensor.average_outdoor_temperature"
    static let humidity = "sensor.meter_f3fb_humidity"
    static let co2 = "sensor.meter_f3fb_carbon_dioxide"
    static let power = "sensor.powerfox_aktuell"
    /// The waste collection sensors. Their attribute names are the pickup dates.
    static let bins = [("Restabfall", "restabfall"), ("Bio", "bioabfall"), ("Papier", "papier"), ("Verpackung", "leichtverpackungen")]
        .map { (name: $0.0, entity: "sensor.kitchen_waste_collection_schedule_\($0.1)") }
    static let home = [outside, humidity, co2, power] + bins.map(\.entity)

    static let online = "binary_sensor.fritz_box_7530_ax_connection"
    static let since = "sensor.fritz_box_7530_ax_connection_uptime"
    static let down = "sensor.fritzbox_download_speed"
    static let up = "sensor.fritzbox_upload_speed"
    static let received = "sensor.fritz_box_7530_ax_internet_data_received_daily"
    static let sent = "sensor.fritz_box_7530_ax_internet_data_sent_daily"
    static let lineDown = "sensor.fritz_box_7530_ax_link_download_throughput"
    static let lineUp = "sensor.fritz_box_7530_ax_link_upload_throughput"
    static let internet = [online, since, down, up, received, sent, lineDown, lineUp]

    @Published private(set) var readings: [String: Reading] = [:]
    @Published private(set) var error: String?

    private let server: HomeAssistant
    private let entities: [String]

    init(_ entities: [String], _ server: HomeAssistant) {
        self.entities = entities
        self.server = server
    }

    func follow() async {
        readings = [:]
        while !Task.isCancelled {
            await refresh()
            try? await Task.sleep(for: .seconds(10))
        }
    }

    func refresh() async {
        var new: [String: Reading] = [:]
        do {
            for entity in entities {
                do {
                    new[entity] = try JSONDecoder().decode(Reading.self, from: await server.request("states/\(entity)"))
                } catch let failure as HomeAssistant.Failure where failure.status == 404 {}
            }
            readings = new
            error = nil
        } catch {
            guard !Task.isCancelled else { return }
            readings = [:]
            self.error = error.localizedDescription
        }
    }

    func text(_ entity: String) -> String? { readings[entity]?.state }

    func number(_ entity: String, decimals: Int = 0, scale: Double = 1) -> String {
        guard let value = text(entity).flatMap(Double.init) else { return "–" }
        return String(format: "%.*f", decimals, value * scale)
    }

    /// The first day from today on which a bin is collected, and every bin of that day.
    func pickup(from now: Date = .now) -> (day: Date, bins: String)? {
        let format = DateFormatter()
        format.locale = Locale(identifier: "en_US_POSIX")
        format.dateFormat = "yyyy-MM-dd"
        let today = format.string(from: now)
        let next = Self.bins.compactMap { bin in
            readings[bin.entity]?.attributes.keys
                .filter { $0 >= today && format.date(from: $0) != nil }
                .min()
                .map { (date: $0, name: bin.name) }
        }
        guard let first = next.map(\.date).min(), let day = format.date(from: first) else { return nil }
        return (day, next.filter { $0.date == first }.map(\.name).joined(separator: " + "))
    }
}
