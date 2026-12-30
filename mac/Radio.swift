import Foundation
import CoreBluetooth

/// Main-queue client for the Android companion's GATT service. A fresh central
/// for each open prevents a previous peripheral's replies reaching a new session.
final class Radio: NSObject, CBCentralManagerDelegate, CBPeripheralDelegate {
    var onLoss: ((String) -> Void)?
    var select: (([(UUID, String)], @escaping (UUID?) -> Void) -> Void)?
    var known: Bool { remembered != nil }
    private(set) var retryable = true

    private static let service = CBUUID(string: "f79ab001-9f31-4834-ba1e-c81b04ec1a58")
    private static let rx = CBUUID(string: "f79ab002-9f31-4834-ba1e-c81b04ec1a58")
    private static let tx = CBUUID(string: "f79ab003-9f31-4834-ba1e-c81b04ec1a58")
    private static let saved = "suisheng.native.device.v1"
    private var remembered: UUID? {
        UserDefaults.standard.string(forKey: Self.saved).flatMap(UUID.init(uuidString:))
    }

    private enum Phase { case idle, waiting, scanning, selecting, connecting, service, characteristics, subscribing, ready }
    private var phase = Phase.idle
    private var central: CBCentralManager?
    private var phone: CBPeripheral?
    private var rx: CBCharacteristic?
    private var tx: CBCharacteristic?
    private var choices: [UUID: (CBPeripheral, String)] = [:]
    private var target: UUID?
    private var name = ""
    private var opening: ((String?, String?) -> Void)?
    private var deadline: DispatchWorkItem?
    private var shortlist: DispatchWorkItem?
    private var generation = 0
    private var firstWrite = true
    private var writeBytes = 20
    private var sequence: UInt8 = 0

    private final class Request {
        let bytes: Data
        let completion: (Data?, String?) -> Void
        let queued = ProcessInfo.processInfo.systemUptime
        var started: TimeInterval = 0
        var id: UInt8 = 0
        var offset = 0
        var ack = false
        var done = false
        var output = Data()

        init(_ bytes: Data, _ completion: @escaping (Data?, String?) -> Void) {
            self.bytes = bytes
            self.completion = completion
        }
    }
    private var queue: [Request] = []
    private var active: Request?

    func open(choose: Bool, completion: @escaping (String?, String?) -> Void) {
        close()
        retryable = true
        target = choose ? nil : remembered
        guard choose || target != nil else {
            completion(nil, "请先选择已开启蓝牙助手的手机。")
            return
        }
        opening = completion
        phase = .waiting
        arm(65, "等待蓝牙超时，请检查手机音乐遥控器的蓝牙权限。")
        central = CBCentralManager(delegate: self, queue: .main,
            options: [CBCentralManagerOptionShowPowerAlertKey: false])
    }

    func close() { stop("蓝牙连接已关闭。", deliberate: true) }

    func forget() {
        UserDefaults.standard.removeObject(forKey: Self.saved)
        close()
    }

    private func stop(_ reason: String, deliberate: Bool = false) {
        let report = !deliberate && phase == .ready
        generation &+= 1
        phase = .idle
        deadline?.cancel()
        deadline = nil
        shortlist?.cancel()
        shortlist = nil
        central?.delegate = nil
        if central?.isScanning == true { central?.stopScan() }
        phone?.delegate = nil
        if let phone = phone, central?.state == .poweredOn, phone.state != .disconnected {
            if let tx = tx, tx.isNotifying, phone.state == .connected {
                phone.setNotifyValue(false, for: tx)
            }
            central?.cancelPeripheralConnection(phone)
        }
        rx = nil
        tx = nil
        phone = nil
        central = nil
        choices.removeAll()
        target = nil
        firstWrite = true
        writeBytes = 20
        name = ""
        let callback = opening, current = active, pending = queue
        opening = nil
        active = nil
        queue.removeAll()
        if report { onLoss?(reason) }
        callback?(nil, reason)
        current?.completion(nil, reason + "请先在手机核对操作结果。")
        pending.forEach { $0.completion(nil, "手机连接已变化，排队中的操作已取消。") }
    }

    private func arm(_ seconds: TimeInterval, _ reason: String) {
        deadline?.cancel()
        let token = generation
        let item = DispatchWorkItem { [weak self] in
            guard let self = self, self.generation == token else { return }
            self.stop(reason)
        }
        deadline = item
        DispatchQueue.main.asyncAfter(deadline: .now() + max(0, seconds), execute: item)
    }

    func centralManagerDidUpdateState(_ c: CBCentralManager) {
        guard c === central else { return }
        switch c.state {
        case .poweredOn:
            guard phase == .waiting else { return }
            if let id = target, let p = c.retrievePeripherals(withIdentifiers: [id]).first {
                connect(p, name: p.name ?? "手机音乐遥控器")
                return
            }
            phase = .scanning
            arm(16, "未找到手机。请检查手机上的蓝牙助手，并断开其他控制端。")
            c.scanForPeripherals(withServices: [Self.service], options: nil)
        case .unauthorized:
            retryable = false
            stop("请在「系统设置 → 隐私与安全性 → 蓝牙」允许手机音乐遥控器访问蓝牙。")
        case .poweredOff: retryable=false; stop("请打开 Mac 蓝牙。")
        case .unsupported: retryable=false; stop("这台 Mac 无法使用低功耗蓝牙。")
        case .unknown, .resetting:
            if phase != .waiting { stop("蓝牙服务正在重置，请稍后再连接。") }
        @unknown default: stop("无法使用蓝牙，请检查系统设置。")
        }
    }

    func centralManager(_ c: CBCentralManager, didDiscover p: CBPeripheral,
                        advertisementData: [String: Any], rssi RSSI: NSNumber) {
        guard c === central, phase == .scanning else { return }
        if advertisementData[CBAdvertisementDataIsConnectable] as? Bool == false { return }
        // A BLE scan response may truncate a long UTF-8 name in the middle of the model number.
        let advertised = advertisementData[CBAdvertisementDataLocalNameKey] as? String
        let label = p.name ?? advertised ?? "手机音乐遥控器"
        if let target = target {
            if target == p.identifier { connect(p, name: label) }
            return
        }
        choices[p.identifier] = (p, label)
        guard shortlist == nil else { return }
        let item = DispatchWorkItem { [weak self, weak c] in
            guard let self = self, let c = c, self.central === c, self.phase == .scanning else { return }
            self.chooseDevice(c)
        }
        shortlist = item
        DispatchQueue.main.asyncAfter(deadline: .now() + 1.2, execute: item)
    }

    private func chooseDevice(_ c: CBCentralManager) {
        c.stopScan()
        phase = .selecting
        guard let present = self.select else { stop("请选择手机音乐遥控器。"); return }
        var rows: [(UUID, String)] = []
        for (id, item) in choices { rows.append((id, item.1)) }
        rows.sort { lhs, rhs in
            if lhs.1 == rhs.1 { return lhs.0.uuidString < rhs.0.uuidString }
            return lhs.1 < rhs.1
        }
        arm(120, "选择设备超时，请重新连接。")
        present(rows) { [weak self, weak c] id in
            guard let self = self, let c = c, self.central === c, self.phase == .selecting else { return }
            guard let id = id, let choice = self.choices[id] else {
                self.stop("已取消蓝牙连接。")
                return
            }
            self.connect(choice.0, name: choice.1)
        }
    }

    private func connect(_ p: CBPeripheral, name: String) {
        guard let c = central, c.state == .poweredOn else { stop("请检查 Mac 蓝牙。"); return }
        c.stopScan()
        phase = .connecting
        choices.removeAll()
        self.name = name
        phone = p
        p.delegate = self
        arm(22, "连接超时。请检查手机助手。若 Mac 蓝牙设置中手机已连接，先断开这台手机再重试，无需忽略设备。")
        c.connect(p)
    }

    func centralManager(_ c: CBCentralManager, didFailToConnect p: CBPeripheral, error: Error?) {
        guard c === central, p.identifier == phone?.identifier else { return }
        stop("无法连接手机，请检查手机助手和系统配对提示。")
    }

    func centralManager(_ c: CBCentralManager, didDisconnectPeripheral p: CBPeripheral, error: Error?) {
        guard c === central, p.identifier == phone?.identifier else { return }
        stop("手机蓝牙已断开。")
    }

    func centralManager(_ c: CBCentralManager, didConnect p: CBPeripheral) {
        guard c === central, p.identifier == phone?.identifier, phase == .connecting else { return }
        phone = p
        p.delegate = self
        phase = .service
        arm(15, "手机蓝牙服务未就绪，请重新开启手机助手。")
        p.discoverServices([Self.service])
    }

    func peripheral(_ p: CBPeripheral, didDiscoverServices error: Error?) {
        guard p === phone, phase == .service else { return }
        guard error == nil, let service = p.services?.first(where: { $0.uuid == Self.service }) else {
            stop("手机上未找到手机音乐遥控器服务，请检查蓝牙助手是否已开启。")
            return
        }
        phase = .characteristics
        p.discoverCharacteristics([Self.rx, Self.tx], for: service)
    }

    func peripheral(_ p: CBPeripheral, didModifyServices invalidatedServices: [CBService]) {
        guard p === phone, invalidatedServices.contains(where: { $0.uuid == Self.service }) else { return }
        stop("手机蓝牙服务已变化，请重新连接。")
    }

    func peripheral(_ p: CBPeripheral, didDiscoverCharacteristicsFor service: CBService, error: Error?) {
        guard p === phone, phase == .characteristics, service.uuid == Self.service else { return }
        guard error == nil,
              let rx = service.characteristics?.first(where: { $0.uuid == Self.rx && $0.properties.contains(.write) }),
              let tx = service.characteristics?.first(where: { $0.uuid == Self.tx && $0.properties.contains(.notify) })
        else { stop("手机端手机音乐遥控器版本不兼容，无法建立控制连接。"); return }
        self.rx = rx
        self.tx = tx
        phase = .subscribing
        p.setNotifyValue(true, for: tx)
    }

    func peripheral(_ p: CBPeripheral, didUpdateNotificationStateFor characteristic: CBCharacteristic, error: Error?) {
        guard p === phone, characteristic === tx, phase == .subscribing || phase == .ready else { return }
        guard error == nil, characteristic.isNotifying else {
            stop("无法接收手机的蓝牙响应，请先断开其他控制端。")
            return
        }
        guard phase == .subscribing else { return }
        deadline?.cancel()
        deadline = nil
        phase = .ready
        UserDefaults.standard.set(p.identifier.uuidString, forKey: Self.saved)
        let callback = opening
        opening = nil
        callback?(p.name ?? name, nil)
    }

    func request(_ bytes: Data, completion: @escaping (Data?, String?) -> Void) {
        guard phase == .ready else { completion(nil, "蓝牙未连接。"); return }
        guard (1...2048).contains(bytes.count),
              (try? JSONSerialization.jsonObject(with: bytes)) is [String: Any] else {
            completion(nil, "蓝牙请求格式或大小错误。")
            return
        }
        guard queue.count < 12 else { completion(nil, "请求过多，请稍后重试。"); return }
        queue.append(Request(Data(bytes), completion))
        pump()
    }

    private func pump() {
        guard phase == .ready, active == nil, !queue.isEmpty else { return }
        let job = queue.removeFirst()
        let now = ProcessInfo.processInfo.systemUptime
        guard now - job.queued < 4 else {
            // Expiration belongs to this unsent request, not to the live transport.
            job.completion(nil, "等待过久，未发送操作。请重试。")
            pump()
            return
        }
        sequence = sequence == 255 ? 1 : sequence + 1
        job.id = sequence
        job.started = now
        active = job
        writePart()
    }

    private func watch(_ job: Request) {
        let elapsed = ProcessInfo.processInfo.systemUptime - job.started
        arm(min(120 - elapsed, firstWrite ? 60 : 12), "手机蓝牙响应超时，连接已断开。")
    }

    private func writePart() {
        guard let job = active, let p = phone, let rx = rx else { return }
        let start = job.offset, end = min(start + writeBytes - 2, job.bytes.count)
        var packet = Data([job.id, (start == 0 ? 1 : 0) | (end == job.bytes.count ? 2 : 0)])
        packet.append(job.bytes[start..<end])
        job.offset = end
        watch(job)
        p.writeValue(packet, for: rx, type: .withResponse)
    }

    func peripheral(_ p: CBPeripheral, didWriteValueFor characteristic: CBCharacteristic, error: Error?) {
        guard p === phone, characteristic === rx, phase == .ready, let job = active else { return }
        guard error == nil else {
            stop("蓝牙写入失败，请核对手机与 Mac 上的配对请求。")
            return
        }
        firstWrite = false
        if job.offset < job.bytes.count {
            writePart()
        } else {
            job.ack = true
            watch(job)
            finishIfReady(job)
        }
    }

    func peripheral(_ p: CBPeripheral, didUpdateValueFor characteristic: CBCharacteristic, error: Error?) {
        guard p === phone, characteristic === tx, phase == .ready, let job = active,
              job.offset == job.bytes.count, !job.done else { return }
        guard error == nil, let packet = characteristic.value, packet.count >= 3, packet.count <= 512 else {
            stop("手机蓝牙返回的数据不完整，连接已断开。")
            return
        }
        guard packet.first == job.id else { return }
        let flags = packet[packet.startIndex + 1]
        guard flags <= 3, ((flags & 1) != 0) == job.output.isEmpty,
              job.output.count + packet.count - 2 <= 98304 else {
            stop("手机蓝牙返回的分包不完整，连接已断开。")
            return
        }
        job.output.append(packet.dropFirst(2))
        watch(job)
        if flags & 2 != 0 {
            guard String(data: job.output, encoding: .utf8) != nil,
                  (try? JSONSerialization.jsonObject(with: job.output)) is [String: Any] else {
                stop("手机蓝牙响应格式异常，连接已断开。")
                return
            }
            job.done = true
            finishIfReady(job)
        }
    }

    private func finishIfReady(_ job: Request) {
        // CoreBluetooth can deliver a reply before the final write callback.
        guard job.ack, job.done, active === job else { return }
        deadline?.cancel()
        deadline = nil
        active = nil
        // The first encrypted exchange always fits the minimum ATT MTU.
        // Android advertises its short-write limit only after approval.
        if let p = phone,
           let reply = try? JSONSerialization.jsonObject(with:job.output) as? [String:Any],
           reply["ready"] as? Bool == true, let limit = reply["maxWrite"] as? Int {
            writeBytes = max(20, min(180, limit, p.maximumWriteValueLength(for:.withoutResponse),
                                      p.maximumWriteValueLength(for:.withResponse)))
        }
        job.completion(job.output, nil)
        pump()
    }
}
