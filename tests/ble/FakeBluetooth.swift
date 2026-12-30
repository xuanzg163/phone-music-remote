import Foundation

// Shadow Foundation defaults. No settings, file-backed defaults, or hardware.
final class UserDefaults {
    static let standard = UserDefaults()
    private var values: [String:String] = ["suisheng.native.device.v1":UUID().uuidString]
    func string(forKey key: String) -> String? { values[key] }
    func set(_ value: String, forKey key: String) { values[key] = value }
    func removeObject(forKey key: String) { values[key] = nil }
}
struct CBUUID: Equatable { let string: String }
protocol CBCentralManagerDelegate: AnyObject {}
protocol CBPeripheralDelegate: AnyObject {}
let CBCentralManagerOptionShowPowerAlertKey = "showPower"
let CBAdvertisementDataIsConnectable = "connectable"
let CBAdvertisementDataLocalNameKey = "name"
enum CBState { case poweredOn, unauthorized, poweredOff, unsupported, unknown, resetting }
enum PeerState { case connected, disconnected }
final class CBCentralManager {
    var state: CBState = .poweredOn
    weak var delegate: Radio?
    let isScanning = false
    static var latest: CBCentralManager?
    static var cancels = 0
    let device = CBPeripheral()
    init(delegate: Radio, queue: DispatchQueue, options: [String:Any]) {
        self.delegate=delegate
        Self.latest=self
    }
    func ready() { delegate?.centralManagerDidUpdateState(self) }
    func retrievePeripherals(withIdentifiers ids:[UUID]) -> [CBPeripheral] { [device] }
    func scanForPeripherals(withServices: [CBUUID], options: [String:Any]?) { fatalError() }
    func stopScan() {}
    func connect(_ p: CBPeripheral) { delegate?.centralManager(self,didConnect:p) }
    func cancelPeripheralConnection(_ p: CBPeripheral) { Self.cancels += 1; trace("LOCAL cancelPeripheralConnection") }
}
final class CBService {
    let uuid: CBUUID
    var characteristics: [CBCharacteristic]?
    init(_ uuid: CBUUID) { self.uuid=uuid }
}
final class CBCharacteristic {
    let uuid: CBUUID
    enum Property { case write, notify }
    let properties: Set<Property> = [.write, .notify]
    init(_ uuid: CBUUID) { self.uuid=uuid }
    var isNotifying=false
    var value: Data?
}
final class CBPeripheral {
    let name: String? = "offline"
    let state: PeerState = .connected
    let identifier = UUID()
    weak var delegate: Radio?
    var services: [CBService]?
    var tx: CBCharacteristic!
    var rx: CBCharacteristic!
    var id: UInt8 = 0
    var bytes = Data()
    var actions: [String] = []
    var current: String { actions.last ?? "-" }
    func discoverServices(_ uuids: [CBUUID]) {
        self.services = uuids.map(CBService.init)
        delegate?.peripheral(self,didDiscoverServices:nil)
    }
    func discoverCharacteristics(_ ids: [CBUUID], for service: CBService) {
        rx=CBCharacteristic(ids[0]); tx=CBCharacteristic(ids[1])
        service.characteristics = [rx,tx]
        delegate?.peripheral(self, didDiscoverCharacteristicsFor:service,error:nil)
    }
    func setNotifyValue(_ on: Bool, for c: CBCharacteristic) {
        c.isNotifying=on
        delegate?.peripheral(self,didUpdateNotificationStateFor:c,error:nil)
    }
    enum SendType { case withResponse, withoutResponse }
    func maximumWriteValueLength(for type: SendType) -> Int { 182 }
    var maxFrame = 0
    func writeValue(_ packet: Data, for c: CBCharacteristic, type: SendType) {
        let flags = packet[1]
        maxFrame = max(maxFrame, packet.count)
        if flags & 1 != 0 { id=packet[0]; bytes=Data() }
        bytes.append(packet.dropFirst(2))
        if flags & 2 != 0 {
            let body = try! JSONSerialization.jsonObject(with:bytes) as! [String:Any]
            actions.append(body["action"] as! String)
            trace("TX \(current)")
        }
        delegate?.peripheral(self,didWriteValueFor:c,error:nil)
    }
    func packet(_ p:Data) {
        tx.value=p
        delegate?.peripheral(self,didUpdateValueFor:tx,error:nil)
    }
    func reply(_ obj:[String:Any]) {
        let bytes=try! JSONSerialization.data(withJSONObject:obj)
        let begin=id
        for i in stride(from:0,to:bytes.count,by:18) {
            let end=min(i+18,bytes.count)
            packet(Data([begin,(i==0 ? 1 : 0) | (end==bytes.count ? 2 : 0)]) + bytes[i..<end])
        }
    }
}
