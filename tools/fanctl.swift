// Read or set the fan over Bluetooth. Usage: fanctl read | on | off      (prints: fan=ON|OFF)
import CoreBluetooth
import Foundation
setbuf(stdout, nil)
func frame(_ cmd: UInt8, _ param: UInt8, _ data: [UInt8] = []) -> Data {
  let body = [cmd, param] + data
  return Data([0xA5,0xAA,0xAC, body.reduce(UInt8(0), ^)] + body + [0xC5,0xCC,0xCA]) }
let mode = CommandLine.arguments.count > 1 ? CommandLine.arguments[1] : "read"
class F: NSObject, CBCentralManagerDelegate, CBPeripheralDelegate {
  var m: CBCentralManager!; var p: CBPeripheral?; var w: CBCharacteristic?; var rx = Data(); var stage = 0
  override init(){ super.init(); m = CBCentralManager(delegate:self, queue:nil) }
  func centralManagerDidUpdateState(_ c: CBCentralManager){ if c.state == .poweredOn { c.scanForPeripherals(withServices:nil) } }
  func centralManager(_ c: CBCentralManager, didDiscover x: CBPeripheral, advertisementData a: [String:Any], rssi: NSNumber){
    let n = (a[CBAdvertisementDataLocalNameKey] as? String) ?? x.name ?? ""
    if n.hasPrefix("diffuser.") { p = x; c.stopScan(); x.delegate = self; c.connect(x) } }
  func centralManager(_ c: CBCentralManager, didConnect x: CBPeripheral){ x.discoverServices([CBUUID(string:"FFF0")]) }
  func centralManager(_ c: CBCentralManager, didFailToConnect x: CBPeripheral, error: Error?){ print("fan=UNKNOWN (ble connect failed)"); exit(1) }
  func peripheral(_ x: CBPeripheral, didDiscoverServices e: Error?){ for s in x.services ?? [] { x.discoverCharacteristics(nil, for: s) } }
  func peripheral(_ x: CBPeripheral, didDiscoverCharacteristicsFor s: CBService, error: Error?){
    for c in s.characteristics ?? [] { if c.uuid == CBUUID(string:"FFF2") { w = c }; if c.uuid == CBUUID(string:"FFF1") { x.setNotifyValue(true, for: c) } } }
  func peripheral(_ x: CBPeripheral, didUpdateNotificationStateFor c: CBCharacteristic, error: Error?){
    if mode == "read" { x.writeValue(frame(0x52,0x03), for: w!, type: .withResponse) }
    else { x.writeValue(frame(0x57,0x03,[mode == "on" ? 0x10 : 0x00]), for: w!, type: .withResponse) } }
  func peripheral(_ x: CBPeripheral, didUpdateValueFor c: CBCharacteristic, error: Error?){
    guard c.uuid == CBUUID(string:"FFF1"), let v = c.value else { return }
    rx.append(v)
    guard rx.count >= 7, rx.suffix(3) == Data([0xC5,0xCC,0xCA]) else { return }
    let body = Array(rx.dropFirst(4).dropLast(3)); rx = Data()
    if (body[0] == 0x52 || body[0] == 0x53), body[1] == 0x03 { print("fan=" + (body[2] == 0x10 ? "ON" : "OFF")); m.cancelPeripheralConnection(x); exit(0) } }
}
let f = F(); RunLoop.main.run(until: Date().addingTimeInterval(25)); print("fan=UNKNOWN (timeout)"); exit(1)
