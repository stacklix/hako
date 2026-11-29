import Foundation

actor PoolPeer {
    let stream: FRPDuplexStream
    let config: FRPConfiguration
    var stages: [UInt32: Int] = [:]
    var pending: [UInt32] = []
    var allow = false
    init(_ stream: FRPDuplexStream, _ config: FRPConfiguration) { self.stream = stream; self.config = config }
    func send(_ id: UInt32, _ data: Data) async throws {
        try await stream.write(FRPYamuxWire.Header(type: 0, stream: id, length: UInt32(data.count)).data + data)
    }
    func releaseWarm() async throws {
        allow = true
        for id in pending { stages[id] = 2; try await send(id, Data([5,0])) }
        pending.removeAll()
    }
    func run() async {
        do {
            while !Task.isCancelled {
                let header = try FRPYamuxWire.Header(await stream.readExactly(12))
                if header.type == 1 {
                    if header.flags & 1 != 0 { try await stream.write(FRPYamuxWire.Header(type: 1, flags: 2, stream: header.stream).data) }
                    if header.flags & 4 != 0 { try await stream.write(FRPYamuxWire.Header(type: 1, flags: 4, stream: header.stream).data) }
                    if header.flags & 8 != 0 { stages.removeValue(forKey: header.stream); pending.removeAll { $0 == header.stream } }
                    continue
                }
                guard header.type == 0 else { continue }
                let data = try await stream.readExactly(Int(header.length)), id = header.stream
                if id == 1 {
                    if stages[id] == nil {
                        stages[id] = 0
                        let iv = Data(repeating: 17, count: 16)
                        let cipher = try FRPCFB(key: FRPCrypto.key(config.token), iv: iv, encrypt: true)
                        try await send(id, FRPWire.encode(0x31, ["version": FRPWire.version,"run_id":"pool-test"]) + iv + cipher.update(FRPWire.encode(0x34, [:])))
                    }
                } else if stages[id] == nil {
                    stages[id] = 1
                    try await send(id, FRPWire.encode(0x33, ["proxy_name":config.proxyName]))
                } else if stages[id] == 1 {
                    precondition(data == Data([5,1,0]))
                    if id == 3 || allow { stages[id] = 2; try await send(id, Data([5,0])) }
                    else { pending.append(id) }
                } else { try await send(id, data) }
            }
        } catch {}
    }
}
@main struct FRPPoolTests {
    static func engine(timeout: Double = 0.4) async throws -> (FRPVisitor, PoolPeer, Task<Void, Never>) {
        var config = FRPConfiguration(); config.serverHost="lab";config.token="test";config.secretKey="key";config.proxyName="lab.socks"
        let (raw, peer) = FRPDuplexStream.pair(), server = PoolPeer(peer, config)
        let run = Task { await server.run() }
        let engine = FRPVisitor(factory: { _ in raw }, handshakeTimeout: timeout, heartbeatInterval: 60, warmIdleTimeout: 0.25)
        try await engine.connect(config); try await engine.probeSOCKS()
        return (engine, server, run)
    }
    static func wait(_ engine: FRPVisitor, _ condition: (Int,Int,Int) -> Bool) async throws {
        for _ in 0..<500 {
            let p = await engine.warmPoolCounts()
            precondition(p.idle + p.preparing <= 4)
            if condition(p.idle,p.preparing,p.waiting) { return }
            try await Task.sleep(for: .milliseconds(1))
        }
        preconditionFailure("pool condition not reached")
    }
    static func client(_ engine: FRPVisitor) -> (FRPDuplexStream, Task<Void,Never>, Task<Data,Error>) {
        let (app, local) = FRPDuplexStream.pair()
        let forward = Task { await engine.forward(local) }
        let request = Task {
            try await app.write(Data([5,1,0]))
            let selected = try await app.readExactly(2); precondition(selected == Data([5,0]))
            let body=Data("single-dispatch".utf8)
            try await app.write(body);try await app.finishWriting()
            let echo=try await app.readExactly(body.count);precondition(echo==body)
            let eof=try await app.read(maximum:1);precondition(eof.isEmpty)
            return echo
        }
        return (app,forward,request)
    }
    static func stop(_ engine: FRPVisitor, _ run: Task<Void,Never>) async {
        await engine.disconnect(); run.cancel(); await run.value
        let p=await engine.warmPoolCounts(), active=await engine.activeTunnelCount()
        precondition(p.idle==0 && p.preparing==0 && p.waiting==0 && active==0)
    }
    static func main() async throws {
        let (e,s,r)=try await engine()
        await e.startPrewarming();try await wait(e,{ $0==0 && $1==4 && $2==0 })
        let (a,fa,ra)=client(e), (b,fb,rb)=client(e)
        try await wait(e,{ $2==2 })
        fa.cancel();await fa.value
        do { _=try await ra.value;preconditionFailure("cancelled waiter succeeded") } catch {}
        try await wait(e,{ $2==1 })
        try await s.releaseWarm()
        _=try await rb.value;await fb.value
        try await wait(e,{ $2==0 })
        a.cancel();b.cancel();await stop(e,r)

        let (e2,_,r2)=try await engine()
        await e2.startPrewarming()
        let (c,fc,rc)=client(e2);try await wait(e2,{ $2==1 })
        await e2.disconnect();await fc.value
        do { _=try await rc.value;preconditionFailure("disconnect lost queued waiter") } catch {}
        c.cancel();await stop(e2,r2)

        let (e3,_,r3)=try await engine(timeout: 0.08)
        await e3.startPrewarming()
        let (d,fd,rd)=client(e3)
        await fd.value
        do { _=try await rd.value;preconditionFailure("failed warm preparation did not unblock caller") } catch {}
        try await wait(e3,{ $2==0 });d.cancel();await stop(e3,r3)

        let (e5,s5,r5)=try await engine()
        await e5.startPrewarming()
        let clients=(0..<6).map { _ in client(e5) }
        try await wait(e5,{ $2==6 })
        try await s5.releaseWarm()
        for (app,forward,request) in clients { _=try await request.value;await forward.value;app.cancel() }
        try await wait(e5,{ $2==0 });await stop(e5,r5)

        let (e4,s4,r4)=try await engine()
        try await s4.releaseWarm();await e4.startPrewarming()
        try await wait(e4,{ $0==4 && $1==0 && $2==0 })
        try await Task.sleep(for:.milliseconds(350))
        try await wait(e4,{ $0==0 && $1==0 && $2==0 })
        await stop(e4,r4)
        print("PASS: bounded four-channel pool, shared in-flight preparation, individual waiter cancellation, failure/timeout, disconnect, expiry without refill and no leaked tunnels")
    }
}
