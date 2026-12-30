// Checks Device against a fake Home Assistant: ./check/run
import Foundation

final class FakeHA: URLProtocol {
    nonisolated(unsafe) static var state = "on", percentage = 60, preset = "home", status = 200
    nonisolated(unsafe) static var calls: [String] = []
    nonisolated(unsafe) static var entity = "fan.vallox", position = 100, brightness: Int?
    /// Sensors answer with their own JSON; one that is listed as "" does not exist.
    nonisolated(unsafe) static var sensors: [String: String] = [:]
    /// Like the real one: accepts a new speed but keeps reporting the old one.
    nonisolated(unsafe) static var lags = false

    override class func canInit(with request: URLRequest) -> Bool { true }
    override class func canonicalRequest(for request: URLRequest) -> URLRequest { request }
    override func stopLoading() {}
    override func startLoading() {
        if request.httpMethod == "POST" {
            let stream = request.httpBodyStream!
            stream.open()
            let body = try! JSONSerialization.jsonObject(with: stream) as! [String: Any]
            precondition(body["entity_id"] as? String == Self.entity)
            Self.calls.append("\(request.url!.lastPathComponent) \(body["percentage"] ?? body["preset_mode"] ?? body["position"] ?? body["brightness"] ?? "")")
            if Self.status == 200, !Self.lags {
                if let value = body["position"] as? Int { Self.position = value }
                if let value = body["brightness"] as? Int { Self.brightness = value; Self.state = "on" }
                if request.url!.path.hasSuffix("light/turn_off") { Self.brightness = nil; Self.state = "off" }
                if let value = body["percentage"] as? Int { Self.percentage = value }
                if let value = body["preset_mode"] as? String { Self.preset = value; Self.percentage = 16 }
            }
        }
        let json = #"{"state":"\#(Self.state)","attributes":{"percentage":\#(Self.percentage),"current_position":\#(Self.position),"brightness":\#(Self.brightness.map(String.init) ?? "null"),"preset_mode":"\#(Self.preset)"}}"#
        let sensor = Self.sensors[request.url!.lastPathComponent]
        client!.urlProtocol(self, didReceive: HTTPURLResponse(url: request.url!, statusCode: sensor == "" ? 404 : Self.status, httpVersion: nil, headerFields: nil)!, cacheStoragePolicy: .notAllowed)
        client!.urlProtocol(self, didLoad: Data((sensor ?? json).utf8))
        client!.urlProtocolDidFinishLoading(self)
    }
}

let config = URLSessionConfiguration.ephemeral
config.protocolClasses = [FakeHA.self]
let home = HomeAssistant(url: URL(string: "http://ha.test")!, token: "x", session: URLSession(configuration: config))
let fan = Device(.ventilation, home, settle: .milliseconds(50))
func rest() async { try? await Task.sleep(for: .milliseconds(300)) }

fan.turn(to: 80)
await rest()
precondition(FakeHA.calls.isEmpty, "turning before the first answer must do nothing")

await fan.refresh()
precondition(fan.value == 60 && fan.profile == "home" && fan.isAdjustable)

for value in 61...75 { fan.turn(to: Double(value)) }
await fan.refresh()
precondition(fan.value == 75, "a poll must not undo an unsent turn")
await rest()
precondition(FakeHA.calls == ["set_percentage 75"], "fast turning must send only the last speed: \(FakeHA.calls)")

FakeHA.lags = true
fan.turn(to: 70)
await rest()
await fan.refresh()
precondition(fan.value == 70, "an old report must not undo a sent speed")
FakeHA.lags = false
FakeHA.percentage = 70

fan.turn(to: 0)
await rest()
precondition(FakeHA.calls.last == "set_percentage 10", "the knob must not switch off")

await fan.press("fan/set_preset_mode", ["preset_mode": "away"])
precondition(fan.profile == "away" && fan.value == 16)

FakeHA.status = 500
fan.turn(to: 30)
await rest()
precondition(fan.error != nil && !fan.isAdjustable && fan.unsent == nil, "a failed change must be shown")
FakeHA.status = 200
await fan.refresh()
precondition(fan.value == 16 && fan.error == nil, "must recover to the real speed")

let count = FakeHA.calls.count
FakeHA.preset = "fireplace"
await fan.refresh()
fan.turn(to: 50)
FakeHA.state = "unavailable"
await fan.refresh()
fan.turn(to: 50)
await rest()
precondition(FakeHA.calls.count == count && fan.error == "Ventilation is unavailable")

@MainActor func device(_ kind: Kind, state: String) async -> Device {
    FakeHA.entity = kind.entity; FakeHA.state = state; FakeHA.calls = []
    let device = Device(kind, home, settle: .milliseconds(50))
    await device.refresh()
    return device
}

let blinds = await device(.blinds, state: "open")
precondition(blinds.value == 100 && blinds.isAdjustable)
blinds.turn(to: 0)
await rest()
precondition(FakeHA.calls == ["set_cover_position 0"], "the blinds close fully: \(FakeHA.calls)")
FakeHA.calls = []
blinds.turn(to: 50)
await blinds.stop()
await rest()
precondition(FakeHA.calls == ["stop_cover "] && blinds.unsent == nil, "stop must drop an unsent position: \(FakeHA.calls)")
blinds.turn(to: 30)
await rest()
precondition(FakeHA.calls.last == "set_cover_position 30", "turning works again after stop")

FakeHA.brightness = nil
let light = await device(.light, state: "off")
precondition(light.value == 0 && light.isAdjustable, "a light that is off can be turned up")
light.turn(to: 40)
await rest()
await light.refresh()
precondition(FakeHA.calls == ["turn_on 41"] && light.value == 40 && light.isOn, "40 % is gamma corrected: \(FakeHA.calls)")
light.turn(to: 3)
await rest()
await light.refresh()
precondition(FakeHA.calls.last == "turn_on 1" && light.value == 3, "the lowest steps stay on and do not jump")
await light.press("light/turn_on", ["brightness": Kind.brightness(100)])
precondition(light.value == 100)
FakeHA.brightness = 64
await light.refresh()
precondition(light.value == 50, "a change from elsewhere is shown on the same curve")
light.turn(to: 0)
await rest()
precondition(FakeHA.calls.last == "turn_off ")

let gone = await device(.light, state: "unavailable")
gone.turn(to: 50)
await rest()
precondition(FakeHA.calls.isEmpty && gone.error == "Living room is unavailable")
func reading(_ state: String, _ attributes: String = "") -> String { #"{"state":"\#(state)","attributes":{\#(attributes)}}"# }
FakeHA.status = 200
FakeHA.sensors = Dictionary(uniqueKeysWithValues: Board.home.map { ($0, "") })
FakeHA.sensors[Board.outside] = reading("7.3275", #""unit_of_measurement":"°C""#)
FakeHA.sensors[Board.co2] = reading("unavailable")
FakeHA.sensors[Board.bins[0].entity] = reading("", #""2027-01-05":"Restabfall","2026-12-22":"Restabfall","icon":"x""#)
FakeHA.sensors[Board.bins[2].entity] = reading("", #""2027-01-05":"Papier""#)
FakeHA.sensors[Board.bins[3].entity] = reading("", #""2026-12-30":"Leichtverpackungen","2027-01-13":"x""#)
let board = Board(Board.home, home)
await board.refresh()
precondition(board.error == nil && board.number(Board.outside) == "7")
precondition(board.number(Board.co2) == "–" && board.number(Board.power) == "–", "missing values are not invented")
let date = ISO8601DateFormatter()
precondition(board.pickup(from: date.date(from: "2026-12-30T12:00:00Z")!)?.bins == "Verpackung", "today's pickup still counts")
precondition(board.pickup(from: date.date(from: "2026-12-31T12:00:00Z")!)?.bins == "Restabfall + Papier", "both bins of a day are named")
FakeHA.status = 500
await board.refresh()
precondition(board.error != nil && board.readings.isEmpty, "old values must not stay on a failure")
print("ok")
