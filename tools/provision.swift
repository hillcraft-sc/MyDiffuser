// Points an Aroma-Link "diffuser.*" device at your Wi-Fi and your own MQTT broker, over Bluetooth.
// Usage: provision <path-to-config.local.env> [--send]
// Without --send it only validates the config and prints a summary (passwords hidden).
import CoreBluetooth
import Foundation
setbuf(stdout, nil)

func loadEnv(_ path: String) -> [String:String] {
  guard let s = try? String(contentsOfFile: path, encoding: .utf8) else { print("cannot read \(path)"); exit(2) }
  var r = [String:String]()
  for line in s.split(separator: "\n") {
    let t = line.trimmingCharacters(in: .whitespaces)
    if t.isEmpty || t.hasPrefix("#") { continue }
    guard let i = t.firstIndex(of: "=") else { continue }
    r[String(t[..<i])] = String(t[t.index(after: i)...])
  }
  return r
}
func frame(_ cmd: UInt8, _ param: UInt8, _ data: [UInt8] = []) -> Data {
  let body = [cmd, param] + data
  return Data([0xA5,0xAA,0xAC, body.reduce(UInt8(0), ^)] + body + [0xC5,0xCC,0xCA])
}
func padded(_ s: String, _ n: Int) -> [UInt8] { var b = Array(s.utf8); b += [UInt8](repeating: 0, count: n - b.count); return b }
func lp(_ s: String) -> [UInt8] { [UInt8(s.utf8.count)] + Array(s.utf8) }
func mask(_ s: String) -> String { s.isEmpty ? "(empty)" : "\(s.utf8.count) chars, hidden" }

let args = CommandLine.arguments
guard args.count >= 2 else { print("usage: provision <config.local.env> [--send]"); exit(2) }
let send = args.contains("--send")
let c = loadEnv(args[1])
let ssid = c["WIFI_SSID"] ?? "", wpw = c["WIFI_PASSWORD"] ?? "", host = c["MQTT_HOST"] ?? ""
let port = c["MQTT_PORT"] ?? "1883", user = c["MQTT_USER"] ?? "", mpw = c["MQTT_PASSWORD"] ?? ""
let server = "\(host):\(port)"

var problems = [String]()
if ssid.isEmpty { problems.append("WIFI_SSID is empty") }
if ssid.utf8.count > 20 { problems.append("WIFI_SSID is \(ssid.utf8.count) bytes; the device allows 20") }
if wpw.utf8.count > 20 { problems.append("WIFI_PASSWORD is \(wpw.utf8.count) bytes; the device allows 20") }
if host.isEmpty { problems.append("MQTT_HOST is empty") }
if server.utf8.count > 27 { problems.append("MQTT_HOST:PORT is \(server.utf8.count) bytes; keep it to 27 or fewer (longest seen)") }
if user.isEmpty || user.utf8.count > 16 { problems.append("MQTT_USER must be 1-16 bytes") }
if mpw.isEmpty || mpw.utf8.count > 16 { problems.append("MQTT_PASSWORD must be 1-16 bytes") }
print("Wi-Fi network : \(ssid)  (password: \(mask(wpw)))")
print("MQTT server   : \(server)")
print("MQTT user     : \(user)  (password: \(mask(mpw)))")
if !problems.isEmpty { print("\nProblems:"); problems.forEach { print(" - \($0)") }; exit(1) }
if !send { print("\nDry run OK. Nothing was sent. Re-run with --send to configure the device."); exit(0) }

let steps: [(String, Data)] = [
  ("read info",   frame(0x52, 0x01)),
  ("read model",  frame(0x52, 0x0d)),
  ("read MAC",    frame(0x52, 0x0c)),
  ("wi-fi",       frame(0x57, 0x0e, padded(ssid, 20) + padded(wpw, 20))),
  ("mqtt server", frame(0x57, 0x1a, lp(server))),
  ("mqtt user",   frame(0x57, 0x1b, lp(user))),
  ("mqtt pass",   frame(0x57, 0x1c, lp(mpw))),
]

class P: NSObject, CBCentralManagerDelegate, CBPeripheralDelegate {
  var m: CBCentralManager!; var p: CBPeripheral?; var w: CBCharacteristic?
  var queue = steps; var cur = ""; var rx = Data(); var gotAck = false
  override init(){ super.init(); m = CBCentralManager(delegate:self, queue:nil) }
  func centralManagerDidUpdateState(_ c: CBCentralManager){ if c.state == .poweredOn { c.scanForPeripherals(withServices:nil) } }
  func centralManager(_ c: CBCentralManager, didDiscover x: CBPeripheral, advertisementData a: [String:Any], rssi: NSNumber){
    let n = (a[CBAdvertisementDataLocalNameKey] as? String) ?? x.name ?? ""
    if n.hasPrefix("diffuser.") { print("found \(n), rssi \(rssi)"); p = x; c.stopScan(); x.delegate = self; c.connect(x) } }
  func centralManager(_ c: CBCentralManager, didConnect x: CBPeripheral){ x.discoverServices([CBUUID(string:"FFF0")]) }
  func centralManager(_ c: CBCentralManager, didFailToConnect x: CBPeripheral, error: Error?){ print("connect failed"); exit(1) }
  func peripheral(_ x: CBPeripheral, didDiscoverServices e: Error?){ for s in x.services ?? [] { x.discoverCharacteristics(nil, for: s) } }
  func peripheral(_ x: CBPeripheral, didDiscoverCharacteristicsFor s: CBService, error: Error?){
    for c in s.characteristics ?? [] { if c.uuid == CBUUID(string:"FFF2") { w = c }; if c.uuid == CBUUID(string:"FFF1") { x.setNotifyValue(true, for: c) } } }
  func peripheral(_ x: CBPeripheral, didUpdateNotificationStateFor c: CBCharacteristic, error: Error?){ next() }
  func next(){
    if queue.isEmpty { print("all steps sent"); DispatchQueue.main.asyncAfter(deadline: .now()+1){ exit(0) }; return }
    let (n, f) = queue.removeFirst(); cur = n; rx = Data(); gotAck = false
    print("-> \(n)"); p!.writeValue(f, for: w!, type: .withResponse) }
  func peripheral(_ x: CBPeripheral, didUpdateValueFor c: CBCharacteristic, error: Error?){
    guard c.uuid == CBUUID(string:"FFF1"), let v = c.value else { return }
    rx.append(v)
    guard rx.count >= 7, rx.suffix(3) == Data([0xC5,0xCC,0xCA]) else { return }
    let body = Array(rx.dropFirst(4).dropLast(3)); rx = Data()
    if body[0] == 0x52 { print("   ok"); DispatchQueue.main.asyncAfter(deadline: .now()+0.5){ self.next() }; return }
    if body[0] == 0x57, body.count >= 5 { print("   ack"); gotAck = true; if cur != "wi-fi" { DispatchQueue.main.asyncAfter(deadline: .now()+0.5){ self.next() } }; return }
    if body[0] == 0x53, body[1] == 0x0e { print("   wi-fi status byte: \(String(body[2], radix:16))  (00 = accepted in the capture)")
      DispatchQueue.main.asyncAfter(deadline: .now()+0.5){ self.next() } }
  }
}
let pr = P()
RunLoop.main.run(until: Date().addingTimeInterval(60))
print("timed out"); exit(1)
