// Bluetooth link: talks to the real treadmill (an FTMS device, named FS-…) as a central, and republishes it to Zwift as a virtual
// FTMS treadmill (peripheral role). Commands to the belt go through send(); nothing Zwift writes is forwarded.
import CoreBluetooth
import Foundation

private let ftms = CBUUID(string: "1826"), dataUUID = CBUUID(string: "2ACD"), featureUUID = CBUUID(string: "2ACC")
private let speedRangeUUID = CBUUID(string: "2AD4"), controlUUID = CBUUID(string: "2AD9"), inclineRangeUUID = CBUUID(string: "2AD5")

/// What the user saved for one treadmill: a nickname and the limits the app may command.
struct Profile: Codable, Equatable {
    var nickname = ""
    var minSpeed = 1.0, maxSpeed = 6.0     // km/h
    var maxIncline = 0.0                   // percent, 0 = none
}

struct Device: Identifiable, Equatable {
    let id: UUID
    var advertised: String
    var rssi: Int
}

struct Reading {
    var speed = 0.0        // km/h
    var incline = 0.0      // %
    var distance = 0       // metres, device odometer
    var heartRate = 0
    var elapsed = 0        // seconds
}

func decode(_ d: Data) -> Reading? {
    let b = [UInt8](d); guard b.count >= 4 else { return nil }
    var r = Reading(); let flags = Int(b[0]) | Int(b[1]) << 8; var i = 2
    func u8() -> Int { defer { i += 1 }; return i < b.count ? Int(b[i]) : 0 }
    func u16() -> Int { u8() | u8() << 8 }
    func s16() -> Int { let v = u16(); return v > 32767 ? v - 65536 : v }
    if flags & 1 == 0 { r.speed = Double(u16()) / 100 }
    if flags & 2 != 0 { i += 2 }
    if flags & 4 != 0 { r.distance = u8() | u8() << 8 | u8() << 16 }
    if flags & 8 != 0 { r.incline = Double(s16()) / 10; i += 2 }
    if flags & 16 != 0 { i += 4 }
    if flags & 32 != 0 { i += 1 }
    if flags & 64 != 0 { i += 1 }
    if flags & 128 != 0 { i += 5 }
    if flags & 256 != 0 { r.heartRate = u8() }
    if flags & 512 != 0 { i += 1 }
    if flags & 1024 != 0 { r.elapsed = u16() }
    return r
}

func encode(_ r: Reading) -> Data {
    let flags: UInt16 = 0x0004 | 0x0008 | 0x0100 | 0x0400
    var out = [UInt8(flags & 0xff), UInt8(flags >> 8)]
    let sp = UInt16(max(0, r.speed * 100)); out += [UInt8(sp & 0xff), UInt8(sp >> 8)]
    let d = UInt32(r.distance); out += [UInt8(d & 0xff), UInt8((d >> 8) & 0xff), UInt8((d >> 16) & 0xff)]
    let inc = UInt16(bitPattern: Int16((r.incline * 10).rounded())); out += [UInt8(inc & 0xff), UInt8(inc >> 8), 0, 0]
    out.append(UInt8(min(255, r.heartRate)))
    let t = UInt16(min(65535, r.elapsed)); out += [UInt8(t & 0xff), UInt8(t >> 8)]
    return Data(out)
}

final class TreadmillLink: NSObject, ObservableObject, CBCentralManagerDelegate, CBPeripheralDelegate, CBPeripheralManagerDelegate {
    @Published var bluetoothOn = false
    @Published var connected = false          // real treadmill, control point ready
    @Published var parked = false             // disconnected on purpose: no searching until Connect
    @Published var zwiftSubscribers = 0
    @Published var reading = Reading()
    @Published var lastSampleAt: Date?
    @Published var messages: [String] = []
    @Published var devices: [Device] = []        // treadmills seen in the last scan
    @Published var selectedID: UUID? = UserDefaults.standard.string(forKey: "treadmillID").flatMap(UUID.init)
    @Published var profiles: [String: Profile] = TreadmillLink.loadProfiles()
    @Published var setupFor: UUID?                // asks the UI to show the nickname-and-limits sheet
    @Published var suggestion: Profile?           // the limits as the connected treadmill reports them
    @Published var limitsText = ""
    @Published var limitsVersion = 0              // bumps when the treadmill's limits are (re)read

    /// Called on the main queue for every treadmill data packet.
    var onSample: ((Reading, Date) -> Void)?

    private var central: CBCentralManager!
    private var real: CBPeripheral?
    private var reconnectPause = 2.0     // seconds to stay away after a disconnect before looking again
    private var realControl: CBCharacteristic?
    private var realData: CBCharacteristic?
    var needsControl = false                      // true after a reconnection: control must be requested again
    private var manager: CBPeripheralManager!
    private var dataChar: CBMutableCharacteristic?
    private var pendingOp: UInt8?
    private var onResponse: ((Bool) -> Void)?
    private var readsLeft = 0, limitsGen = 0
    private var inclineFeature: Bool?, speedRange: (Double, Double)?, inclineMax: Double?

    override init() {
        super.init()
        central = CBCentralManager(delegate: self, queue: nil)
        manager = CBPeripheralManager(delegate: self, queue: nil)
    }

    func note(_ s: String) {
        let f = DateFormatter(); f.dateFormat = "HH:mm:ss"
        messages.append("\(f.string(from: Date()))  \(s)")
        if messages.count > 200 { messages.removeFirst(messages.count - 200) }
        Self.writeLog(s)
    }

    /// The same lines go to ~/Library/Logs/Treadmill Bridge/bridge.log, so they survive closing the app.
    private static let logQueue = DispatchQueue(label: "bridge-log", qos: .utility)
    private static let logURL: URL = {
        let dir = FileManager.default.urls(for: .libraryDirectory, in: .userDomainMask)[0].appendingPathComponent("Logs/Treadmill Bridge", isDirectory: true)
        try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        return dir.appendingPathComponent("bridge.log")
    }()
    private static func writeLog(_ s: String) {
        let f = DateFormatter(); f.dateFormat = "yyyy-MM-dd HH:mm:ss.SSS"; f.locale = Locale(identifier: "en_US_POSIX")
        let line = "\(f.string(from: Date()))  \(s)\n"
        logQueue.async {
            if let size = (try? FileManager.default.attributesOfItem(atPath: logURL.path)[.size]) as? Int, size > 2_000_000 { try? FileManager.default.removeItem(at: logURL) }
            if let h = try? FileHandle(forWritingTo: logURL) { h.seekToEndOfFile(); h.write(Data(line.utf8)); try? h.close() }
            else { try? Data(line.utf8).write(to: logURL) }
        }
    }

    // MARK: real treadmill
    func centralManagerDidUpdateState(_ c: CBCentralManager) {
        bluetoothOn = c.state == .poweredOn
        guard c.state == .poweredOn else { note("Bluetooth is not on"); return }
        scan()
    }
    private func scan() {
        guard central.state == .poweredOn, !parked else { return }
        if real == nil, let id = selectedID, let p = central.retrievePeripherals(withIdentifiers: [id]).first { note("Connecting to \(name(for: id))…"); connect(p) }
        else if selectedID == nil { note("Choose a treadmill from the Treadmill menu.") }
        central.scanForPeripherals(withServices: [ftms], options: nil)
    }
    private func connect(_ p: CBPeripheral) { real = p; p.delegate = self; central.connect(p, options: nil) }
    func centralManager(_ c: CBCentralManager, didDiscover p: CBPeripheral, advertisementData a: [String: Any], rssi: NSNumber) {
        let n = p.name ?? (a[CBAdvertisementDataLocalNameKey] as? String) ?? ""
        guard n.hasPrefix("FS-") else { return }
        let d = Device(id: p.identifier, advertised: n, rssi: rssi.intValue)
        if let i = devices.firstIndex(where: { $0.id == d.id }) { devices[i] = d } else { devices.append(d) }
        if p.identifier == selectedID, real == nil, !parked { note("Found \(name(for: d.id))"); connect(p) }
    }

    // MARK: choosing and naming treadmills
    private static func loadProfiles() -> [String: Profile] {
        UserDefaults.standard.data(forKey: "treadmillProfiles").flatMap { try? JSONDecoder().decode([String: Profile].self, from: $0) } ?? [:]
    }
    func name(for id: UUID) -> String {
        if let n = profiles[id.uuidString]?.nickname, !n.isEmpty { return n }
        return devices.first { $0.id == id }?.advertised ?? "Saved treadmill"
    }
    var currentName: String { selectedID.map(name(for:)) ?? "Choose a treadmill" }
    /// The treadmills seen, plus every saved one (and the selected one) that is not in range right now.
    var choices: [Device] {
        var out = devices
        let saved = profiles.keys.compactMap(UUID.init(uuidString:)) + (selectedID.map { [$0] } ?? [])
        for id in saved where !out.contains(where: { $0.id == id }) { out.append(Device(id: id, advertised: "not in range", rssi: 0)) }
        return out
    }
    func choose(_ id: UUID) {
        guard id != selectedID else { return }
        selectedID = id; UserDefaults.standard.set(id.uuidString, forKey: "treadmillID")
        if parked { note("Selected \(name(for: id)): press Connect when you want it"); return }
        if let p = real {
            let wasConnected = p.state == .connected
            central.cancelPeripheralConnection(p)
            if !wasConnected { real = nil; scan() }   // a pending connection gives no disconnect callback
        } else { scan() }
    }
    /// Lets go of the treadmill on purpose (so a phone can see it) and stops looking for it until connectNow().
    func disconnectOnPurpose() {
        guard !parked else { return }
        parked = true
        central.stopScan()
        note("Disconnected on purpose: the treadmill is free for other devices")
        if let p = real { central.cancelPeripheralConnection(p); if p.state != .connected { real = nil; connected = false } }
    }
    func connectNow() {
        guard parked else { return }
        parked = false
        note("Connecting again…")
        scan()
    }
    /// Keeps the nickname and limits for a treadmill and applies them at once if it is the connected one.
    func save(_ id: UUID, _ p: Profile) {
        profiles[id.uuidString] = p
        if let d = try? JSONEncoder().encode(profiles) { UserDefaults.standard.set(d, forKey: "treadmillProfiles") }
        if connected, real?.identifier == id { apply(p) }
        setupFor = nil
    }
    private func apply(_ p: Profile) {
        Limits.minSpeed = p.minSpeed; Limits.maxSpeed = p.maxSpeed; Limits.maxIncline = p.maxIncline
        limitsText = String(format: "%.1f–%.1f km/h · ", p.minSpeed, p.maxSpeed) + (p.maxIncline > 0 ? String(format: "incline up to %.0f%%", p.maxIncline) : "no incline")
        note("Limits in use: " + limitsText)
        limitsVersion += 1
    }

    func centralManager(_ c: CBCentralManager, didConnect p: CBPeripheral) { central.stopScan(); note("Treadmill connected"); p.discoverServices([ftms]) }
    func centralManager(_ c: CBCentralManager, didFailToConnect p: CBPeripheral, error: Error?) {
        real = nil; note("Connection failed, retrying"); DispatchQueue.main.asyncAfter(deadline: .now() + 3) { self.scan() }
    }
    func centralManager(_ c: CBCentralManager, didDisconnectPeripheral p: CBPeripheral, error: Error?) {
        guard p === real else { return }
        real = nil; connected = false; realControl = nil; realData = nil; needsControl = true; pendingOp = nil; onResponse = nil; limitsText = ""
        reading = Reading(); lastSampleAt = nil
        note("Treadmill disconnected, looking again…")
        let wait = reconnectPause; reconnectPause = 2
        DispatchQueue.main.asyncAfter(deadline: .now() + wait) { self.scan() }
    }
    func peripheral(_ p: CBPeripheral, didDiscoverServices error: Error?) {
        if let s = p.services?.first(where: { $0.uuid == ftms }) { p.discoverCharacteristics([dataUUID, controlUUID], for: s) }
    }
    func peripheral(_ p: CBPeripheral, didDiscoverCharacteristicsFor s: CBService, error: Error?) {
        var reads: [CBCharacteristic] = []
        for c in s.characteristics ?? [] {
            if c.uuid == dataUUID { realData = c; p.setNotifyValue(true, for: c) }
            if c.uuid == controlUUID { realControl = c; p.setNotifyValue(true, for: c) }
            if [featureUUID, speedRangeUUID, inclineRangeUUID].contains(c.uuid), c.properties.contains(.read) { reads.append(c) }
        }
        // The treadmill is ready once its own limits are known (or 3 s have passed).
        limitsGen += 1; let gen = limitsGen
        inclineFeature = nil; speedRange = nil; inclineMax = nil; readsLeft = reads.count
        reads.forEach { p.readValue(for: $0) }
        if reads.isEmpty { finishLimits() }
        DispatchQueue.main.asyncAfter(deadline: .now() + 3) { if self.limitsGen == gen { self.finishLimits() } }
    }
    private func finishLimits() {
        guard real != nil, !connected, realControl != nil else { return }
        limitsGen += 1
        let r = speedRange ?? (1, 6)
        if speedRange == nil { note("Speed range not readable: suggesting a safe 1–6 km/h") }
        let read = Profile(nickname: "", minSpeed: r.0, maxSpeed: r.1, maxIncline: inclineFeature == true ? (inclineMax ?? 12) : 0)
        suggestion = read
        if let id = real?.identifier, let saved = profiles[id.uuidString] { apply(saved) }
        else { apply(read); setupFor = real?.identifier }      // a new treadmill: ask for a nickname and confirm the limits
        connected = true
    }
    private func readDone() { readsLeft -= 1; if readsLeft <= 0 { finishLimits() } }
    private func parseLimits(_ id: CBUUID, _ b: [UInt8]) {
        func u(_ i: Int) -> Int { Int(b[i]) | Int(b[i + 1]) << 8 }
        func s16(_ i: Int) -> Int { Int(Int16(bitPattern: UInt16(u(i)))) }
        if id == featureUUID, b.count >= 8 {
            let machine = UInt32(b[0]) | UInt32(b[1]) << 8 | UInt32(b[2]) << 16 | UInt32(b[3]) << 24
            let target = UInt32(b[4]) | UInt32(b[5]) << 8
            inclineFeature = machine & 0x08 != 0 && target & 0x02 != 0      // inclination readable and settable
        }
        if id == speedRangeUUID, b.count >= 4 { speedRange = (Double(u(0)) / 100, Double(u(2)) / 100) }
        if id == inclineRangeUUID, b.count >= 4 { inclineMax = max(0, Double(s16(2)) / 10) }
    }
    func peripheral(_ p: CBPeripheral, didUpdateValueFor c: CBCharacteristic, error: Error?) {
        guard let v = c.value else { return }
        if [featureUUID, speedRangeUUID, inclineRangeUUID].contains(c.uuid) { parseLimits(c.uuid, [UInt8](v)); readDone(); return }
        if c.uuid == controlUUID {
            let b = [UInt8](v)
            note("← " + b.map { String(format: "%02x", $0) }.joined(separator: " "))
            if b.count >= 3, b[0] == 0x80, b[1] == pendingOp, let cb = onResponse { onResponse = nil; pendingOp = nil; cb(b[2] == 0x01) }
            return
        }
        guard c.uuid == dataUUID, let r = decode(v) else { return }
        let now = Date()
        reading = r; lastSampleAt = now
        forwardToZwift(r)
        onSample?(r, now)
    }

    // MARK: what Zwift is sent
    private var zwiftSent = 0, zwiftRefused = 0, zwiftWaiting = false, zwiftReportAt = Date.distantPast, zwiftFirstLogged = false
    /// One packet for Zwift for each packet of the treadmill. When the Bluetooth queue is full the packet is kept and sent again as soon as there is room.
    private func forwardToZwift(_ r: Reading) {
        guard let ch = dataChar, zwiftSubscribers > 0 else { return }
        if zwiftWaiting { zwiftRefused += 1; return }       // the queue is full: the latest reading goes out when it is ready
        if manager.updateValue(encode(r), for: ch, onSubscribedCentrals: nil) {
            zwiftSent += 1
            if !zwiftFirstLogged { zwiftFirstLogged = true; note(String(format: "Sending to Zwift: %.1f km/h", r.speed)) }
        } else {
            zwiftWaiting = true; zwiftRefused += 1
            note("Zwift is not taking data right now (Bluetooth queue full): the latest speed is sent as soon as it can")
        }
        // A line every 30 s while Zwift is connected, so that a missing speed can be told from a missing connection.
        if Date().timeIntervalSince(zwiftReportAt) > 30 {
            zwiftReportAt = Date()
            note(String(format: "Zwift link: %d packets sent, %d held back, speed now %.1f km/h", zwiftSent, zwiftRefused, r.speed))
        }
    }
    func peripheralManagerIsReady(toUpdateSubscribers m: CBPeripheralManager) {
        guard zwiftWaiting else { return }
        zwiftWaiting = false
        note("Zwift is taking data again")
        if zwiftSubscribers > 0 { forwardToZwift(reading) }
    }

    // MARK: commands (FTMS control point)
    var canSend: Bool { connected && pendingOp == nil }

    func send(_ bytes: [UInt8], _ done: @escaping (Bool) -> Void) {
        guard let c = realControl, pendingOp == nil else { note("→ \(bytes.map { String(format: "%02x", $0) }.joined(separator: " ")) not sent (busy or no control point)"); done(false); return }
        note("→ " + bytes.map { String(format: "%02x", $0) }.joined(separator: " "))
        pendingOp = bytes[0]; onResponse = done
        real?.writeValue(Data(bytes), for: c, type: .withResponse)
        DispatchQueue.main.asyncAfter(deadline: .now() + 5) {
            if self.pendingOp == bytes[0], self.onResponse != nil {
                self.note("No answer to command \(bytes[0])"); self.onResponse = nil; self.pendingOp = nil; done(false)
            }
        }
    }
    func requestControl(_ done: @escaping (Bool) -> Void) { send([0x00]) { ok in if ok { self.needsControl = false }; done(ok) } }
    /// Asks the treadmill again for its data packets (when they stop while the connection is still up).
    func resubscribe() {
        guard let p = real, p.state == .connected, let c = realData else { return }
        note("Subscribing to the treadmill data again")
        p.setNotifyValue(false, for: c); p.setNotifyValue(true, for: c)
    }
    /// Drops the connection so that the app's own reconnection starts from scratch.
    func forceReconnect(pause: Double = 2) { reconnectPause = pause; if let p = real { central.cancelPeripheralConnection(p) } }
    /// For the log, when the data stops: how the link looks from here.
    func diagnose() {
        let state = real.map { $0.state == .connected ? "connected" : "not connected" } ?? "no treadmill held"
        note("Link: \(state), Zwift subscribers \(zwiftSubscribers), Bluetooth \(bluetoothOn ? "on" : "off")")
        real?.readRSSI()
    }
    func peripheral(_ p: CBPeripheral, didReadRSSI RSSI: NSNumber, error: Error?) {
        if error == nil { note("Signal from the treadmill: \(RSSI) dBm") }
    }
    func startBelt(_ done: @escaping (Bool) -> Void) { send([0x07], done) }
    func setSpeed(_ kmh: Double, _ done: @escaping (Bool) -> Void) {
        let v = UInt16((min(max(kmh, Limits.minSpeed), Limits.maxSpeed) * 100).rounded()); send([0x02, UInt8(v & 0xff), UInt8(v >> 8)], done)
    }
    func setIncline(_ pct: Double, _ done: @escaping (Bool) -> Void) {
        let v = UInt16(bitPattern: Int16((min(max(pct, 0), Limits.maxIncline) * 10).rounded())); send([0x03, UInt8(v & 0xff), UInt8(v >> 8)], done)
    }

    /// Stops the belt and waits until the treadmill reports zero speed. Retries up to three times.
    func stopVerified(_ then: @escaping (Bool) -> Void) {
        func attempt(_ n: Int) {
            func tryStop() {
                guard self.canSend else {
                    if !self.connected { then(false); return }      // the treadmill is gone: nothing more can be sent
                    DispatchQueue.main.asyncAfter(deadline: .now() + 0.3, execute: tryStop); return
                }
                self.send([0x08, 0x01]) { _ in
                    let deadline = Date().addingTimeInterval(10)
                    func wait() {
                        if self.reading.speed == 0 { self.note("Belt at zero, verified"); then(true) }
                        else if Date() > deadline { if n < 3 { attempt(n + 1) } else { self.note("Could not verify zero speed: use Stop on the console"); then(false) } }
                        else { DispatchQueue.main.asyncAfter(deadline: .now() + 0.3, execute: wait) }
                    }
                    wait()
                }
            }
            tryStop()
        }
        if !connected { then(false); return }
        attempt(1)
    }

    // MARK: virtual treadmill for Zwift
    func peripheralManagerDidUpdateState(_ m: CBPeripheralManager) {
        guard m.state == .poweredOn else { return }
        let data = CBMutableCharacteristic(type: dataUUID, properties: [.notify], value: nil, permissions: [.readable])
        let feature = CBMutableCharacteristic(type: featureUUID, properties: [.read], value: Data([0x0C, 0x14, 0, 0, 0, 0, 0, 0]), permissions: [.readable])
        let range = CBMutableCharacteristic(type: speedRangeUUID, properties: [.read], value: Data([100, 0, 0x98, 0x08, 10, 0]), permissions: [.readable])
        let control = CBMutableCharacteristic(type: controlUUID, properties: [.write, .indicate], value: nil, permissions: [.writeable])
        dataChar = data
        let service = CBMutableService(type: ftms, primary: true)
        service.characteristics = [feature, data, range, control]
        m.add(service)
    }
    func peripheralManager(_ m: CBPeripheralManager, didAdd service: CBService, error: Error?) {
        if let e = error { note("Could not publish the Zwift treadmill: \(e.localizedDescription)"); return }
        m.startAdvertising([CBAdvertisementDataLocalNameKey: "TL Treadmill", CBAdvertisementDataServiceUUIDsKey: [ftms]])
        note("Visible to Zwift (it shows as this Mac's name)")
    }
    func peripheralManager(_ m: CBPeripheralManager, central c: CBCentral, didSubscribeTo ch: CBCharacteristic) {
        if ch.uuid == dataUUID { zwiftSubscribers += 1; zwiftWaiting = false; zwiftFirstLogged = false; zwiftSent = 0; zwiftRefused = 0; zwiftReportAt = .distantPast; note("Zwift connected") }
    }
    func peripheralManager(_ m: CBPeripheralManager, central c: CBCentral, didUnsubscribeFrom ch: CBCharacteristic) {
        if ch.uuid == dataUUID { zwiftSubscribers = max(0, zwiftSubscribers - 1); note("Zwift disconnected") }
    }
    func peripheralManager(_ m: CBPeripheralManager, didReceiveWrite requests: [CBATTRequest]) {
        for r in requests {
            let op = r.value?.first ?? 0
            m.respond(to: r, withResult: .success)
            let reply: [UInt8] = op == 0x00 ? [0x80, 0x00, 0x01] : [0x80, op, 0x02]   // control granted; the rest unsupported
            if let cp = r.characteristic as? CBMutableCharacteristic { m.updateValue(Data(reply), for: cp, onSubscribedCentrals: nil) }
        }
    }
    func peripheralManager(_ m: CBPeripheralManager, didReceiveRead r: CBATTRequest) {
        if let v = (r.characteristic as? CBMutableCharacteristic)?.value, r.offset <= v.count {
            r.value = v.subdata(in: r.offset..<v.count); m.respond(to: r, withResult: .success)
        } else { m.respond(to: r, withResult: .attributeNotFound) }
    }
}
