// Checks Fan against a fake Home Assistant: ./check/run
import Foundation

final class FakeHA: URLProtocol {
    nonisolated(unsafe) static var state = "on", percentage = 60, preset = "home", status = 200
    nonisolated(unsafe) static var calls: [String] = []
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
            precondition(body["entity_id"] as? String == "fan.vallox")
            Self.calls.append("\(request.url!.lastPathComponent) \(body["percentage"] ?? body["preset_mode"] ?? "")")
            if Self.status == 200, !Self.lags {
                if let value = body["percentage"] as? Int { Self.percentage = value }
                if let value = body["preset_mode"] as? String { Self.preset = value; Self.percentage = 16 }
            }
        }
        let json = #"{"state":"\#(Self.state)","attributes":{"percentage":\#(Self.percentage),"preset_mode":"\#(Self.preset)"}}"#
        client!.urlProtocol(self, didReceive: HTTPURLResponse(url: request.url!, statusCode: Self.status, httpVersion: nil, headerFields: nil)!, cacheStoragePolicy: .notAllowed)
        client!.urlProtocol(self, didLoad: Data(json.utf8))
        client!.urlProtocolDidFinishLoading(self)
    }
}

let config = URLSessionConfiguration.ephemeral
config.protocolClasses = [FakeHA.self]
let fan = Fan(HomeAssistant(url: URL(string: "http://ha.test")!, token: "x", session: URLSession(configuration: config)), settle: .milliseconds(50))
func rest() async { try? await Task.sleep(for: .milliseconds(300)) }

fan.turn(to: 80)
await rest()
precondition(FakeHA.calls.isEmpty, "turning before the first answer must do nothing")

await fan.refresh()
precondition(fan.speed == 60 && fan.profile == "home" && fan.isAdjustable)

for value in 61...75 { fan.turn(to: Double(value)) }
await fan.refresh()
precondition(fan.speed == 75, "a poll must not undo an unsent turn")
await rest()
precondition(FakeHA.calls == ["set_percentage 75"], "fast turning must send only the last speed: \(FakeHA.calls)")

FakeHA.lags = true
fan.turn(to: 70)
await rest()
await fan.refresh()
precondition(fan.speed == 70, "an old report must not undo a sent speed")
FakeHA.lags = false
FakeHA.percentage = 70

fan.turn(to: 0)
await rest()
precondition(FakeHA.calls.last == "set_percentage 10", "the knob must not switch off")

await fan.select("away")
precondition(fan.profile == "away" && fan.speed == 16)

FakeHA.status = 500
fan.turn(to: 30)
await rest()
precondition(fan.error != nil && !fan.isAdjustable && fan.unsent == nil, "a failed change must be shown")
FakeHA.status = 200
await fan.refresh()
precondition(fan.speed == 16 && fan.error == nil, "must recover to the real speed")

let count = FakeHA.calls.count
FakeHA.preset = "fireplace"
await fan.refresh()
fan.turn(to: 50)
FakeHA.state = "unavailable"
await fan.refresh()
fan.turn(to: 50)
await rest()
precondition(FakeHA.calls.count == count && fan.error == "Ventilation is unavailable")
print("ok")
