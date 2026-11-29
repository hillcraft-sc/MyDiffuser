// Send raw read/write frames over Bluetooth and print every reply. Usage: blecmd "R 25" "R 08" "W 03 10" ...
// Each argument is: <R|W|S> <param hex> [data hex]. Replies are printed as cmd+param and data hex.
import CoreBluetooth
import Foundation
setbuf(stdout, nil)
func frame(_ cmd: UInt8, _ param: UInt8, _ data: [UInt8] = []) -> Data {
  let body = [cmd, param] + data
  return Data([0xA5,0xAA,0xAC, body.reduce(UInt8(0), ^)] + body + [0xC5,0xCC,0xCA]) }
func bytes(_ hex: String) -> [UInt8] { stride(from: 0, to: hex.count - 1, by: 2).compactMap { i in UInt8(hex[hex.index(hex.startIndex, offsetBy: i)...hex.index(hex.startIndex, offsetBy: i+1)], radix: 16) } }
let jobs: [Data] = CommandLine.arguments.dropFirst().map { a in
  let f = a.split(separator: " ").map(String.init)
  return frame(f[0].utf8.first!, UInt8(f[1], radix: 16)!, f.count > 2 ? bytes(f[2]) : []) }
class B: NSObject, CBCentralManagerDelegate, CBPeripheralDelegate {
  var m: CBCentralManager!; var p: CBPeripheral?; var w: CBCharacteristic?; var rx = Data(); var i = 0
  override init(){ super.init(); m = CBCentralManager(delegate:self, queue:nil) }
  func centralManagerDidUpdateState(_ c: CBCentralManager){ if c.state == .poweredOn { c.scanForPeripherals(withServices:nil) } }
  func centralManager(_ c: CBCentralManager, didDiscover x: CBPeripheral, advertisementData a: [String:Any], rssi: NSNumber){
    let n = (a[CBAdvertisementDataLocalNameKey] as? String) ?? x.name ?? ""
    if n.hasPrefix("diffuser.") { p = x; c.stopScan(); x.delegate = self; c.connect(x) } }
  func centralManager(_ c: CBCentralManager, didConnect x: CBPeripheral){ x.discoverServices([CBUUID(string:"FFF0")]) }
  func peripheral(_ x: CBPeripheral, didDiscoverServices e: Error?){ for s in x.services ?? [] { x.discoverCharacteristics(nil, for: s) } }
  func peripheral(_ x: CBPeripheral, didDiscoverCharacteristicsFor s: CBService, error: Error?){
    for c in s.characteristics ?? [] { if c.uuid == CBUUID(string:"FFF2") { w = c }; if c.uuid == CBUUID(string:"FFF1") { x.setNotifyValue(true, for: c) } } }
  func peripheral(_ x: CBPeripheral, didUpdateNotificationStateFor c: CBCharacteristic, error: Error?){ next() }
  func next(){ if i >= jobs.count { print("done"); exit(0) }; rx = Data(); let j = jobs[i]; i += 1
    print("-> \(j.dropFirst(4).dropLast(3).map{String(format:"%02x",$0)}.joined())"); p!.writeValue(j, for: w!, type: .withResponse)
    DispatchQueue.main.asyncAfter(deadline: .now()+2.5){ self.next() } }
  func peripheral(_ x: CBPeripheral, didUpdateValueFor c: CBCharacteristic, error: Error?){
    guard c.uuid == CBUUID(string:"FFF1"), let v = c.value else { return }
    rx.append(v); guard rx.count >= 7, rx.suffix(3) == Data([0xC5,0xCC,0xCA]) else { return }
    let b = Array(rx.dropFirst(4).dropLast(3)); rx = Data()
    print("   <- \(Character(UnicodeScalar(b[0])))\(String(format:"%02x", b[1])) data=\(b.dropFirst(2).map{String(format:"%02x",$0)}.joined())") }
}
let b = B(); RunLoop.main.run(until: Date().addingTimeInterval(60)); print("timeout"); exit(1)
