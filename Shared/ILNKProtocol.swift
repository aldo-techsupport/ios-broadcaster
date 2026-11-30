import Foundation
import Network
import Darwin

enum ILNKConstants {
    static let magic: [UInt8] = [0x49, 0x4C, 0x4E, 0x4B] // "ILNK"
    static let defaultPort: UInt16 = 19360
    static let bonjourType = "_iphonelink._tcp"

    static let pktHello: UInt8 = 0x01
    static let pktVideoConfig: UInt8 = 0x02
    static let pktVideoFrame: UInt8 = 0x03
    static let pktAudioPcm: UInt8 = 0x04
    static let pktPing: UInt8 = 0x05

    static let manualHostDefaultsKey = "ilnk_manual_host_v1"
}

struct ILNKDiscoveredHost: Equatable {
    let host: String
    let port: UInt16
    let source: String
    let supportsDualChannel: Bool

    init(host: String, port: UInt16, source: String, supportsDualChannel: Bool = false) {
        self.host = host
        self.port = port
        self.source = source
        self.supportsDualChannel = supportsDualChannel
    }

    var displayAddress: String { "\(host):\(port)" }
}

enum ILNKPacketBuilder {
    static func build(type: UInt8, flags: UInt32, payload: Data) -> Data {
        var packet = Data(capacity: 13 + payload.count)
        packet.append(contentsOf: ILNKConstants.magic)
        packet.append(type)
        var lenBE = UInt32(payload.count).bigEndian
        var flagsBE = flags.bigEndian
        withUnsafeBytes(of: &lenBE) { packet.append(contentsOf: $0) }
        withUnsafeBytes(of: &flagsBE) { packet.append(contentsOf: $0) }
        if !payload.isEmpty {
            packet.append(payload)
        }
        return packet
    }

    static func parseHostPort(_ raw: String) -> (String, UInt16)? {
        let trimmed = raw
            .trimmingCharacters(in: .whitespacesAndNewlines)
            .replacingOccurrences(of: "iphonelink://", with: "")
            .replacingOccurrences(of: "airstream://", with: "")
            .replacingOccurrences(of: "ilnk://", with: "")
            .replacingOccurrences(of: "rtmp://", with: "")
        guard !trimmed.isEmpty else { return nil }
        let hostPart = trimmed.split(separator: "/").first.map(String.init) ?? trimmed
        let parts = hostPart.split(separator: ":")
        guard let h = parts.first, !h.isEmpty else { return nil }
        let hostStr = String(h)
        var addr = in_addr()
        let validIPv4 = hostStr.withCString { inet_pton(AF_INET, $0, &addr) == 1 }
        if !validIPv4 && !hostStr.hasSuffix(".local") {
            return nil
        }
        if parts.count >= 2, let p = UInt16(parts[1]), p >= 1024 {
            return (hostStr, p)
        }
        return (hostStr, ILNKConstants.defaultPort)
    }
}

/// Discovers an active AirStream PC / iPhone Link receiver on the same Wi-Fi/LAN without requiring App Groups.
/// Runs UDP broadcast (global + Wi-Fi en0 directed broadcast) and Bonjour `_iphonelink._tcp` in parallel.
final class ILNKDiscovery {
    private let queue = DispatchQueue(label: "com.airstream.discovery")
    private var browser: NWBrowser?
    private var finished = false
    private let lock = NSLock()

    func discoverFirst(timeout: TimeInterval = 4.0, completion: @escaping (ILNKDiscoveredHost?) -> Void) {
        lock.lock()
        finished = false
        lock.unlock()

        func finishOnce(_ result: ILNKDiscoveredHost?) {
            lock.lock()
            guard !finished else {
                lock.unlock()
                return
            }
            finished = true
            let b = browser
            browser = nil
            lock.unlock()
            b?.cancel()
            completion(result)
        }

        // 1. UDP Broadcast Discovery (works even when routers filter mDNS/Bonjour)
        queue.async { [weak self] in
            guard let self = self else { return }
            if let udpFound = self.probeUdpBroadcast(timeoutSeconds: min(timeout, 3.0)) {
                finishOnce(udpFound)
            }
        }

        // 2. Bonjour / mDNS Discovery (`_iphonelink._tcp`)
        let params = NWParameters()
        params.includePeerToPeer = true
        let nwBrowser = NWBrowser(for: .bonjourWithTXTRecord(type: ILNKConstants.bonjourType, domain: "local."), using: params)
        lock.lock()
        self.browser = nwBrowser
        lock.unlock()

        nwBrowser.browseResultsChangedHandler = { results, _ in
            for result in results {
                if case .bonjour(let txt) = result.metadata {
                    let dict = txt.dictionary
                    if let ip = dict["ip"], !ip.isEmpty {
                        let port = UInt16(dict["port"] ?? "") ?? ILNKConstants.defaultPort
                        let isV2 = (dict["ver"] == "2") || (dict["app"] == "AirStreamPC")
                        finishOnce(ILNKDiscoveredHost(host: ip, port: port, source: "Bonjour", supportsDualChannel: isV2))
                        return
                    }
                }
            }
        }
        nwBrowser.start(queue: queue)

        // Timeout guard
        queue.asyncAfter(deadline: .now() + timeout) {
            finishOnce(nil)
        }
    }

    func cancel() {
        lock.lock()
        finished = true
        let b = browser
        browser = nil
        lock.unlock()
        b?.cancel()
    }

    private func probeUdpBroadcast(timeoutSeconds: TimeInterval) -> ILNKDiscoveredHost? {
        let fd = socket(AF_INET, SOCK_DGRAM, IPPROTO_UDP)
        if fd < 0 { return nil }
        defer { Darwin.close(fd) }

        var yes: Int32 = 1
        setsockopt(fd, SOL_SOCKET, SO_BROADCAST, &yes, socklen_t(MemoryLayout<Int32>.size))

        var tv = timeval(tv_sec: 0, tv_usec: 350_000)
        setsockopt(fd, SOL_SOCKET, SO_RCVTIMEO, &tv, socklen_t(MemoryLayout<timeval>.size))

        let targets = localBroadcastAddresses()
        let probeData = Array("ILNK_DISCOVER".utf8)
        let deadline = Date().addingTimeInterval(timeoutSeconds)

        var rxBuf = [UInt8](repeating: 0, count: 256)
        while Date() < deadline {
            lock.lock()
            let isDone = finished
            lock.unlock()
            if isDone { return nil }

            for bcast in targets {
                var dest = sockaddr_in()
                dest.sin_len = UInt8(MemoryLayout<sockaddr_in>.size)
                dest.sin_family = sa_family_t(AF_INET)
                dest.sin_port = ILNKConstants.defaultPort.bigEndian
                bcast.withCString { _ = inet_pton(AF_INET, $0, &dest.sin_addr) }
                _ = withUnsafePointer(to: &dest) { ptr in
                    ptr.withMemoryRebound(to: sockaddr.self, capacity: 1) { sa in
                        sendto(fd, probeData, probeData.count, 0, sa, socklen_t(MemoryLayout<sockaddr_in>.size))
                    }
                }
            }

            var fromAddr = sockaddr_in()
            var fromLen = socklen_t(MemoryLayout<sockaddr_in>.size)
            let n = withUnsafeMutablePointer(to: &fromAddr) { ptr in
                ptr.withMemoryRebound(to: sockaddr.self, capacity: 1) { sa in
                    recvfrom(fd, &rxBuf, rxBuf.count, 0, sa, &fromLen)
                }
            }
            if n > 0, let reply = String(bytes: rxBuf[0..<n], encoding: .utf8), reply.hasPrefix("IPHONELINK:") {
                let parts = reply.split(separator: ":")
                if parts.count >= 3 {
                    let ip = String(parts[1])
                    let port = UInt16(parts[2]) ?? ILNKConstants.defaultPort
                    let isV2 = (parts.count >= 4 && parts[3] == "v2")
                    return ILNKDiscoveredHost(host: ip, port: port, source: "UDP LAN", supportsDualChannel: isV2)
                }
            }
        }
        return nil
    }

    private func localBroadcastAddresses() -> [String] {
        var result: [String] = []
        var ifaddrPtr: UnsafeMutablePointer<ifaddrs>?
        if getifaddrs(&ifaddrPtr) == 0, let first = ifaddrPtr {
            defer { freeifaddrs(first) }
            var cur: UnsafeMutablePointer<ifaddrs>? = first
            while let ifa = cur?.pointee {
                let flags = Int32(ifa.ifa_flags)
                let isUp = (flags & IFF_UP) != 0
                let hasBcast = (flags & IFF_BROADCAST) != 0
                if isUp, hasBcast, let addr = ifa.ifa_addr, addr.pointee.sa_family == UInt8(AF_INET),
                   let dst = ifa.ifa_dstaddr, dst.pointee.sa_family == UInt8(AF_INET) {
                    var sin = dst.withMemoryRebound(to: sockaddr_in.self, capacity: 1) { $0.pointee }
                    var cbuf = [CChar](repeating: 0, count: Int(INET_ADDRSTRLEN))
                    if inet_ntop(AF_INET, &sin.sin_addr, &cbuf, socklen_t(INET_ADDRSTRLEN)) != nil {
                        let ipStr = String(cString: cbuf)
                        if !ipStr.isEmpty && !ipStr.hasPrefix("127.") && !result.contains(ipStr) {
                            result.append(ipStr)
                        }
                    }
                }
                cur = ifa.ifa_next
            }
        }
        if !result.contains("255.255.255.255") {
            result.append("255.255.255.255")
        }
        return result
    }
}

/// Low-latency TCP (TCP_NODELAY) client with strict pending-frame backpressure for ReplayKit's 50 MB RAM limit.
/// Supports dedicated Video (`interactiveVideo`) and Audio (`interactiveVoice`) Wi-Fi QoS channels.
final class ILNKTcpClient {
    private let queue: DispatchQueue
    private let serviceClass: NWParameters.ServiceClass
    private let maxPendingVideo: Int
    private let maxPendingAudio: Int

    private var connection: NWConnection?
    private let stateLock = NSLock()
    private var isReady = false
    private var pendingVideoPackets = 0
    private var pendingAudioPackets = 0

    var onReady: (() -> Void)?
    var onDisconnect: ((String) -> Void)?

    var isConnectedReady: Bool {
        stateLock.lock()
        let v = isReady
        stateLock.unlock()
        return v
    }

    init(
        label: String = "com.airstream.tcp",
        serviceClass: NWParameters.ServiceClass = .interactiveVideo,
        maxPendingVideo: Int = 4,
        maxPendingAudio: Int = 32
    ) {
        self.queue = DispatchQueue(label: label, qos: .userInteractive)
        self.serviceClass = serviceClass
        self.maxPendingVideo = maxPendingVideo
        self.maxPendingAudio = maxPendingAudio
    }

    func connect(host: String, port: UInt16) {
        disconnect()
        let tcpOpts = NWProtocolTCP.Options()
        tcpOpts.noDelay = true
        tcpOpts.enableKeepalive = true
        tcpOpts.keepaliveIdle = 5
        let params = NWParameters(tls: nil, tcp: tcpOpts)
        params.serviceClass = serviceClass

        guard let nwPort = NWEndpoint.Port(rawValue: port) else {
            onDisconnect?("Port tidak valid: \(port)")
            return
        }
        let conn = NWConnection(host: NWEndpoint.Host(host), port: nwPort, using: params)
        stateLock.lock()
        self.connection = conn
        self.isReady = false
        self.pendingVideoPackets = 0
        self.pendingAudioPackets = 0
        stateLock.unlock()

        conn.stateUpdateHandler = { [weak self] state in
            guard let self = self else { return }
            switch state {
            case .ready:
                self.stateLock.lock()
                self.isReady = true
                self.stateLock.unlock()
                self.onReady?()
            case .failed(let err):
                self.markDisconnected("Koneksi terputus: \(err.localizedDescription)")
            case .cancelled:
                self.markDisconnected("Koneksi dibatalkan.")
            default:
                break
            }
        }
        conn.start(queue: queue)
    }

    private func markDisconnected(_ reason: String) {
        stateLock.lock()
        let wasActive = (connection != nil)
        isReady = false
        connection = nil
        stateLock.unlock()
        if wasActive {
            onDisconnect?(reason)
        }
    }

    func sendHello(deviceName: String, fps: Int = 60, role: String = "combined") {
        let safeName = deviceName.replacingOccurrences(of: "\"", with: "")
        let safeRole = role.replacingOccurrences(of: "\"", with: "")
        let json = "{\"device\":\"\(safeName)\",\"app\":\"AirStream\",\"ver\":2,\"fps\":\(fps),\"role\":\"\(safeRole)\"}"
        let pkt = ILNKPacketBuilder.build(type: ILNKConstants.pktHello, flags: 0, payload: Data(json.utf8))
        sendRaw(pkt)
    }

    func sendVideoConfig(avcc: Data, width: Int, height: Int, isHevc: Bool = false) {
        let hevcBit: UInt32 = isHevc ? 0x80000000 : 0
        let w = UInt32(max(0, min(32767, width)))
        let h = UInt32(max(0, min(32767, height)))
        let flags = hevcBit | (w << 15) | h
        let pkt = ILNKPacketBuilder.build(type: ILNKConstants.pktVideoConfig, flags: flags, payload: avcc)
        sendRaw(pkt)
    }

    func sendVideoFrame(avccPayload: Data, isKeyframe: Bool, rotationQuarterTurns: UInt32 = 0) {
        stateLock.lock()
        let ready = isReady
        if !ready {
            stateLock.unlock()
            return
        }
        // Drop non-keyframe deltas if Wi-Fi momentarily backs up (protects 50 MB ReplayKit RAM limit & keeps 0 queue lag)
        if !isKeyframe && pendingVideoPackets >= maxPendingVideo {
            stateLock.unlock()
            return
        }
        pendingVideoPackets += 1
        let conn = connection
        stateLock.unlock()

        let flags: UInt32 = (isKeyframe ? 1 : 0) | ((rotationQuarterTurns & 0x03) << 1)
        let pkt = ILNKPacketBuilder.build(type: ILNKConstants.pktVideoFrame, flags: flags, payload: avccPayload)
        conn?.send(content: pkt, completion: .contentProcessed { [weak self] _ in
            guard let self = self else { return }
            self.stateLock.lock()
            self.pendingVideoPackets = max(0, self.pendingVideoPackets - 1)
            self.stateLock.unlock()
        })
    }

    func sendAudioPcm(pcmData: Data, flags: UInt32) {
        stateLock.lock()
        let ready = isReady
        if !ready || pendingAudioPackets >= maxPendingAudio {
            stateLock.unlock()
            return
        }
        pendingAudioPackets += 1
        let conn = connection
        stateLock.unlock()

        let pkt = ILNKPacketBuilder.build(type: ILNKConstants.pktAudioPcm, flags: flags, payload: pcmData)
        conn?.send(content: pkt, completion: .contentProcessed { [weak self] _ in
            guard let self = self else { return }
            self.stateLock.lock()
            self.pendingAudioPackets = max(0, self.pendingAudioPackets - 1)
            self.stateLock.unlock()
        })
    }

    private func sendRaw(_ data: Data) {
        stateLock.lock()
        let conn = isReady ? connection : nil
        stateLock.unlock()
        conn?.send(content: data, completion: .contentProcessed { _ in })
    }

    func disconnect() {
        stateLock.lock()
        let conn = connection
        connection = nil
        isReady = false
        pendingVideoPackets = 0
        pendingAudioPackets = 0
        stateLock.unlock()
        conn?.cancel()
    }
}
