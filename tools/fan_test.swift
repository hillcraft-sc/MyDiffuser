import CoreBluetooth
import Foundation
setbuf(stdout, nil)

func frame(_ cmd: UInt8, _ param: UInt8, _ data: [UInt8] = []) -> Data {
  let body = [cmd, param] + data
  let chk = body.reduce(UInt8(0), ^)
  return Data([0xA5,0xAA,0xAC, chk] + body + [0xC5,0xCC,0xCA])
}
func hex(_ d: Data) -> String { d.map{String(format:"%02x",$0)}.joined() }

class T: NSObject, CBCentralManagerDelegate, CBPeripheralDelegate {
  var m: CBCentralManager!; var p: CBPeripheral?
  var w: CBCharacteristic?; var rxBuf = Data()
  var queue: [(String, Data)] = []; var pending: String?
  var fanOriginal: UInt8?
  var replies: [Data] = []
  override init(){ super.init(); m = CBCentralManager(delegate:self, queue:nil) }

  func centralManagerDidUpdateState(_ c: CBCentralManager){ if c.state == .poweredOn { c.scanForPeripherals(withServices:nil) } }
  func centralManager(_ c: CBCentralManager, didDiscover x: CBPeripheral, advertisementData a: [String:Any], rssi: NSNumber){
    if (a[CBAdvertisementDataLocalNameKey] as? String) == "diffuser.A5.WIFI" || x.name == "diffuser.A5.WIFI" {
      print("found diffuser, rssi", rssi); p = x; c.stopScan(); x.delegate = self; c.connect(x) } }
  func centralManager(_ c: CBCentralManager, didConnect x: CBPeripheral){ print("connected"); x.discoverServices([CBUUID(string:"FFF0")]) }
  func centralManager(_ c: CBCentralManager, didFailToConnect x: CBPeripheral, error: Error?){ print("connect failed", error as Any); exit(1) }
  func centralManager(_ c: CBCentralManager, didDisconnectPeripheral x: CBPeripheral, error: Error?){ print("disconnected", error as Any); exit(0) }
  func peripheral(_ x: CBPeripheral, didDiscoverServices e: Error?){ for s in x.services ?? [] { x.discoverCharacteristics(nil, for: s) } }
  func peripheral(_ x: CBPeripheral, didDiscoverCharacteristicsFor s: CBService, error: Error?){
    for c in s.characteristics ?? [] {
      if c.uuid == CBUUID(string:"FFF2") { w = c }
      if c.uuid == CBUUID(string:"FFF1") { x.setNotifyValue(true, for: c) } } }
  func peripheral(_ x: CBPeripheral, didUpdateNotificationStateFor c: CBCharacteristic, error: Error?){
    print("notify on", c.uuid, error as Any)
    // read-only first
    queue = [("info", frame(0x52,0x01)), ("fan-state", frame(0x52,0x03))]
    next() }
  func next(){
    guard let w = w, let p = p else { return }
    if queue.isEmpty { return }
    let (name, f) = queue.removeFirst(); pending = name; rxBuf = Data()
    print("TX", name, hex(f)); p.writeValue(f, for: w, type: .withResponse) }
  func peripheral(_ x: CBPeripheral, didUpdateValueFor c: CBCharacteristic, error: Error?){
    guard c.uuid == CBUUID(string:"FFF1"), let v = c.value else { return }
    rxBuf.append(v)
    guard rxBuf.count >= 3, rxBuf.suffix(3) == Data([0xC5,0xCC,0xCA]) else { return }
    let f = rxBuf; rxBuf = Data()
    let body = Array(f.dropFirst(4).dropLast(3))
    print("RX", hex(f), "checksum", body.reduce(UInt8(0), ^) == f[3] ? "ok":"BAD")
    guard let name = pending else { return }
    // wait for the final reply of each step
    if name == "fan-state", body.count >= 3, body[0] == 0x52 {
      fanOriginal = body[2]; print("fan currently", body[2] == 0x10 ? "ON" : "OFF (\(body[2]))")
      let flip: UInt8 = (fanOriginal == 0x10) ? 0x00 : 0x10
      queue = [("fan-toggle", frame(0x57,0x03,[flip])), ("fan-restore", frame(0x57,0x03,[fanOriginal!]))]
      DispatchQueue.main.asyncAfter(deadline: .now()+1){ self.next() } }
    else if (name == "fan-toggle" || name == "fan-restore"), body.count >= 3, body[0] == 0x53, body[1] == 0x03 {
      print(name, "-> device reports fan =", String(body[2], radix:16))
      if name == "fan-restore" { print("DONE: fan back to original"); p?.delegate = nil; m.cancelPeripheralConnection(p!); return }
      DispatchQueue.main.asyncAfter(deadline: .now()+3){ self.next() } }
    else if name == "info", body.count >= 2, body[0] == 0x52 {
      print("   name/password bytes:", String(decoding: body.dropFirst(2), as: UTF8.self))
      DispatchQueue.main.asyncAfter(deadline: .now()+1){ self.next() } } }
}
let t = T(); RunLoop.main.run(until: Date().addingTimeInterval(60))
print("timeout; fanOriginal =", t.fanOriginal as Any)
