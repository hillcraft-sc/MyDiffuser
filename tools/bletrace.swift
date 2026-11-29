// Timing trace: send a command, then read the state at fixed delays, printing every frame with milliseconds since the write.
// Usage: bletrace <fan|diffuser>   (turns it OFF, traces, turns it ON, traces; ends with it ON)
import CoreBluetooth
import Foundation
setbuf(stdout, nil)
func frame(_ cmd: UInt8, _ param: UInt8, _ data: [UInt8] = []) -> Data {
  let body = [cmd, param] + data
  return Data([0xA5,0xAA,0xAC, body.reduce(UInt8(0), ^)] + body + [0xC5,0xCC,0xCA]) }
let target = CommandLine.arguments.count > 1 ? CommandLine.arguments[1] : "fan"
let param: UInt8 = target == "fan" ? 0x03 : 0x08
let onValue: UInt8 = target == "fan" ? 0x10 : 0x01
class T: NSObject, CBCentralManagerDelegate, CBPeripheralDelegate {
  var m: CBCentralManager!; var p: CBPeripheral?; var w: CBCharacteristic?; var rx = Data(); var t0 = DispatchTime.now()
  override init(){ super.init(); m = CBCentralManager(delegate:self, queue:nil) }
  func ms() -> Int { Int((DispatchTime.now().uptimeNanoseconds - t0.uptimeNanoseconds) / 1_000_000) }
  func centralManagerDidUpdateState(_ c: CBCentralManager){ if c.state == .poweredOn { c.scanForPeripherals(withServices:nil) } }
  func centralManager(_ c: CBCentralManager, didDiscover x: CBPeripheral, advertisementData a: [String:Any], rssi: NSNumber){
    let n = (a[CBAdvertisementDataLocalNameKey] as? String) ?? x.name ?? ""
    if n.hasPrefix("diffuser.") { p = x; c.stopScan(); x.delegate = self; c.connect(x) } }
  func centralManager(_ c: CBCentralManager, didConnect x: CBPeripheral){ x.discoverServices([CBUUID(string:"FFF0")]) }
  func peripheral(_ x: CBPeripheral, didDiscoverServices e: Error?){ for s in x.services ?? [] { x.discoverCharacteristics(nil, for: s) } }
  func peripheral(_ x: CBPeripheral, didDiscoverCharacteristicsFor s: CBService, error: Error?){
    for c in s.characteristics ?? [] { if c.uuid == CBUUID(string:"FFF2") { w = c }; if c.uuid == CBUUID(string:"FFF1") { x.setNotifyValue(true, for: c) } } }
  func peripheral(_ x: CBPeripheral, didUpdateNotificationStateFor c: CBCharacteristic, error: Error?){ run() }
  func write(_ f: Data, _ label: String){ print(String(format: "%5d ms  TX %@", ms(), label)); p!.writeValue(f, for: w!, type: .withResponse) }
  func at(_ delay: Double, _ block: @escaping () -> Void){ DispatchQueue.main.asyncAfter(deadline: .now() + delay, execute: block) }
  func run(){
    t0 = DispatchTime.now()
    print("--- baseline read"); write(frame(0x52, param), "read")
    at(1.5){ print("--- \(target) OFF"); self.t0 = DispatchTime.now(); self.write(frame(0x57, param, [0x00]), "write OFF")
      for d in [0.4, 0.8, 1.2, 2.0, 3.0] { self.at(d){ self.write(frame(0x52, param), "read") } } }
    at(6.0){ print("--- \(target) ON"); self.t0 = DispatchTime.now(); self.write(frame(0x57, param, [onValue]), "write ON")
      for d in [0.4, 0.8, 1.2, 2.0, 3.0] { self.at(d){ self.write(frame(0x52, param), "read") } } }
    at(11.0){ print("--- done"); exit(0) }
  }
  func peripheral(_ x: CBPeripheral, didUpdateValueFor c: CBCharacteristic, error: Error?){
    guard c.uuid == CBUUID(string:"FFF1"), let v = c.value else { return }
    rx.append(v); guard rx.count >= 7, rx.suffix(3) == Data([0xC5,0xCC,0xCA]) else { return }
    let b = Array(rx.dropFirst(4).dropLast(3)); rx = Data()
    let text = b.count == 5 && b[2...] == [0x41,0x43,0x4b][0...] ? "ACK" : b.dropFirst(2).map{String(format:"%02x",$0)}.joined()
    print(String(format: "%5d ms     RX %@%02x %@", ms(), String(UnicodeScalar(b[0])), b[1], text)) }
}
let t = T(); RunLoop.main.run(until: Date().addingTimeInterval(40)); print("timeout"); exit(1)
