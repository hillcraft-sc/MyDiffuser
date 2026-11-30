// Watch the diffuser's status block (read 25) over Bluetooth, once a second, and show what changes. Used to work out the spray/rest phase.
// Usage: blewatch [seconds]      (default 240). Close every app that is connected to the diffuser first: it accepts only one Bluetooth connection.
// Prints: time since start, the whole block as hex, and which bytes changed since the last reading.
import CoreBluetooth
import Foundation
setbuf(stdout, nil)
func frame(_ cmd: UInt8, _ param: UInt8, _ data: [UInt8] = []) -> Data {
  let body = [cmd, param] + data
  return Data([0xA5,0xAA,0xAC, body.reduce(UInt8(0), ^)] + body + [0xC5,0xCC,0xCA]) }
let total = Double(CommandLine.arguments.dropFirst().first ?? "240") ?? 240
class W: NSObject, CBCentralManagerDelegate, CBPeripheralDelegate {
  var m: CBCentralManager!; var p: CBPeripheral?; var w: CBCharacteristic?; var rx = Data()
  var start = Date(); var last: [UInt8] = []; var sentAt = Date(); var readings = 0
  override init(){ super.init(); m = CBCentralManager(delegate:self, queue:nil) }
  func centralManagerDidUpdateState(_ c: CBCentralManager){ if c.state == .poweredOn { c.scanForPeripherals(withServices:nil) } }
  func centralManager(_ c: CBCentralManager, didDiscover x: CBPeripheral, advertisementData a: [String:Any], rssi: NSNumber){
    let n = (a[CBAdvertisementDataLocalNameKey] as? String) ?? x.name ?? ""
    if n.hasPrefix("diffuser.") { p = x; c.stopScan(); x.delegate = self; c.connect(x) } }
  func centralManager(_ c: CBCentralManager, didConnect x: CBPeripheral){ x.discoverServices([CBUUID(string:"FFF0")]) }
  func centralManager(_ c: CBCentralManager, didDisconnectPeripheral x: CBPeripheral, error: Error?){ print("disconnected after \(readings) readings"); exit(2) }
  func peripheral(_ x: CBPeripheral, didDiscoverServices e: Error?){ for s in x.services ?? [] { x.discoverCharacteristics(nil, for: s) } }
  func peripheral(_ x: CBPeripheral, didDiscoverCharacteristicsFor s: CBService, error: Error?){
    for c in s.characteristics ?? [] { if c.uuid == CBUUID(string:"FFF2") { w = c }; if c.uuid == CBUUID(string:"FFF1") { x.setNotifyValue(true, for: c) } } }
  func peripheral(_ x: CBPeripheral, didUpdateNotificationStateFor c: CBCharacteristic, error: Error?){ start = Date(); ask() }
  func ask(){
    if Date().timeIntervalSince(start) > total { print("done: \(readings) readings"); exit(0) }
    rx = Data(); sentAt = Date(); p!.writeValue(frame(0x52, 0x25), for: w!, type: .withResponse) }
  func peripheral(_ x: CBPeripheral, didUpdateValueFor c: CBCharacteristic, error: Error?){
    guard c.uuid == CBUUID(string:"FFF1"), let v = c.value else { return }
    rx.append(v); guard rx.count >= 7, rx.suffix(3) == Data([0xC5,0xCC,0xCA]) else { return }
    let b = Array(rx.dropFirst(4).dropLast(3)); rx = Data()
    if b.count > 2, b[1] == 0x25 {
      let data = Array(b.dropFirst(2)); readings += 1
      let t = Date().timeIntervalSince(start)
      let changed = data.indices.filter { $0 >= last.count || data[$0] != last[$0] }
      let hex = data.map { String(format:"%02x",$0) }.joined(separator: " ")
      print(String(format:"t=%6.1fs  ", t) + hex + (last.isEmpty ? "" : "   changed:" + changed.map(String.init).joined(separator: ",")))
      last = data
    }
    let wait = max(0.05, 1.0 - Date().timeIntervalSince(sentAt))
    DispatchQueue.main.asyncAfter(deadline: .now() + wait) { self.ask() } }
}
let watcher = W(); RunLoop.main.run(until: Date().addingTimeInterval(total + 30)); print("timeout"); exit(1)
