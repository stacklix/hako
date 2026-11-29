#!/usr/bin/env python3
"""Isolated official FRP 0.72.0 default-v1 lab. No user services are used.

The caller allocates --ports under its host's service-registry lock, excluding
reserved ports and checking IPv4/IPv6 bind availability. All services stop in finally.
"""
import argparse
import concurrent.futures
import hashlib
import http.server
import json
import os
import queue
from pathlib import Path
import secrets
import select
import socket
import socketserver
import ssl
import statistics
import subprocess
import threading
import time

PAYLOAD = bytes((i * 17) & 255 for i in range(800_000))


def run(argv, **kwargs):
    return subprocess.run([str(x) for x in argv], check=True, capture_output=True, **kwargs)


class Target(http.server.BaseHTTPRequestHandler):
    protocol_version = "HTTP/1.1"
    timeout = 1.0  # Idle target sockets close early; cached stale sockets must not break HTTP.

    def do_GET(self):
        if self.headers.get("Host") != f"localhost:{self.server.server_port}":
            self.send_error(400)
            return
        body = b"router-response" if self.path == "/latency" else PAYLOAD
        self.send_response(200)
        self.send_header("Content-Length", str(len(body)))
        self.send_header("Connection", "close")
        self.end_headers()
        self.wfile.write(body)

    def do_POST(self):
        body = self.rfile.read(int(self.headers.get("Content-Length", "0")))
        self.send_response(200)
        self.send_header("Content-Length", str(len(body)))
        self.send_header("Connection", "close")
        self.end_headers()
        self.wfile.write(body)

    def log_message(self, *args):
        pass


class DelayedHop(socketserver.ThreadingTCPServer):
    """Test-only raw TCP hop; applies the same delay to Swift and official visitors."""
    daemon_threads = True

    class Handler(socketserver.BaseRequestHandler):
        def handle(self):
            with socket.create_connection(("127.0.0.1", self.server.target_port)) as upstream:
                for sock in (self.request, upstream):
                    sock.setsockopt(socket.IPPROTO_TCP, socket.TCP_NODELAY, 1)
                with self.server.guard:
                    self.server.sockets.update((self.request, upstream))

                def copy(source, destination):
                    # Delay propagation, not each recv operation. Multiple packets
                    # may be in flight concurrently, as on a real network.
                    pending = queue.Queue(maxsize=32)
                    def send():
                        try:
                            while True:
                                item = pending.get()
                                if item is None: break
                                due, data = item
                                if self.server.stopped.wait(max(0, due - time.monotonic())): return
                                destination.sendall(data)
                        except OSError:
                            pass
                        finally:
                            try: destination.shutdown(socket.SHUT_WR)
                            except OSError: pass
                    sender = threading.Thread(target=send, daemon=True); sender.start()
                    try:
                        while data := source.recv(65536):
                            while not self.server.stopped.is_set() and sender.is_alive():
                                try: pending.put((time.monotonic() + self.server.delay, data), timeout=.1); break
                                except queue.Full: pass
                            else: break
                    except OSError:
                        pass
                    finally:
                        while sender.is_alive():
                            try: pending.put(None, timeout=.1); break
                            except queue.Full: pass
                        sender.join(timeout=2)

                reverse = threading.Thread(target=copy, args=(upstream, self.request), daemon=True)
                reverse.start()
                copy(self.request, upstream)
                reverse.join(timeout=2)
                with self.server.guard:
                    self.server.sockets.difference_update((self.request, upstream))

    def __init__(self, port, target_port, delay):
        self.target_port, self.delay = target_port, delay
        self.guard, self.stopped, self.sockets = threading.Lock(), threading.Event(), set()
        super().__init__(("127.0.0.1", port), self.Handler)

    def server_close(self):
        self.stopped.set()
        with self.guard:
            for sock in self.sockets:
                try: sock.shutdown(socket.SHUT_RDWR)
                except OSError: pass
        super().server_close()


def probe_idle_target(port, password, target_port):
    with socket.create_connection(("127.0.0.1", port), timeout=5) as sock, socket.create_connection(("127.0.0.1", target_port), timeout=5) as direct:
        def exact(count):
            data = b""
            while len(data) < count:
                part = sock.recv(count-len(data)); assert part; data += part
            return data
        sock.sendall(bytes([5,1,2])); assert exact(2) == bytes([5,2])
        user, secret = b"lab", password.encode()
        sock.sendall(bytes([1,len(user)])+user+bytes([len(secret)])+secret); assert exact(2)==bytes([1,0])
        host=b"localhost";sock.sendall(bytes([5,1,0,3,len(host)])+host+target_port.to_bytes(2,"big"))
        header=exact(4);assert header[:3]==bytes([5,0,0])
        if header[3]==1:exact(6)
        elif header[3]==4:exact(18)
        else:exact(exact(1)[0]+2)
        time.sleep(1.3) # The target closes idle HTTP sockets after 1s.
        direct.settimeout(.2); direct_eof = direct.recv(1)==b""
        sock.settimeout(.2)
        try: proxy_eof = sock.recv(1)==b""
        except TimeoutError: proxy_eof = False
        return dict(targetIdleTimeoutSeconds=1, waitedSeconds=1.3, directTargetEOFObserved=direct_eof,
                    throughOfficialSOCKS5EOFObserved=proxy_eof, applicationBytesSent=0)


def measured_socks_request(port, password, target_port):
    begin = time.perf_counter()
    with socket.create_connection(("127.0.0.1", port), timeout=15) as sock:
        sock.setsockopt(socket.IPPROTO_TCP, socket.TCP_NODELAY, 1)
        def exact(count):
            data = b""
            while len(data) < count:
                part = sock.recv(count - len(data))
                assert part, "unexpected EOF during SOCKS5"
                data += part
            return data
        start = time.perf_counter()
        sock.sendall(bytes([5,1,2])); assert exact(2) == bytes([5,2])
        method = time.perf_counter()
        user, secret = b"lab", password.encode()
        sock.sendall(bytes([1,len(user)]) + user + bytes([len(secret)]) + secret)
        assert exact(2) == bytes([1,0]); auth = time.perf_counter()
        host = b"localhost"
        sock.sendall(bytes([5,1,0,3,len(host)]) + host + target_port.to_bytes(2, "big"))
        head = exact(4); assert head[:3] == bytes([5,0,0])
        if head[3] == 1: exact(6)
        elif head[3] == 4: exact(18)
        elif head[3] == 3: exact(exact(1)[0] + 2)
        else: raise AssertionError("invalid SOCKS address")
        connected = time.perf_counter()
        sock.sendall(f"GET /latency HTTP/1.1\r\nHost: localhost:{target_port}\r\nConnection: close\r\n\r\n".encode())
        first = exact(1); received = time.perf_counter()
        response = first
        while b"\r\n\r\n" not in response: response += exact(1)
        header, body = response.split(b"\r\n\r\n", 1)
        size = int(next(line.split(b":",1)[1] for line in header.split(b"\r\n") if line.lower().startswith(b"content-length:")))
        response += exact(size - len(body))
        assert response.startswith(b"HTTP/1.1 200") and response.endswith(b"router-response")
        done = time.perf_counter()
    return dict(total=(done-begin)*1000, methodIncludingSTCP=(method-start)*1000,
                auth=(auth-method)*1000, connect=(connected-auth)*1000,
                firstByte=(received-connected)*1000, receive=(done-received)*1000)


def main():
    parser = argparse.ArgumentParser()
    parser.add_argument("--frp-dir", type=Path, required=True)
    parser.add_argument("--swift-binary", type=Path, required=True)
    parser.add_argument("--work-dir", type=Path, required=True)
    parser.add_argument("--ports", required=True, help="6 caller-allocated TCP ports")
    parser.add_argument("--tls", choices=["on", "off", "insecure"], default="on",
                        help="insecure explicitly uses TLS without frps certificate verification")
    parser.add_argument("--compare-swift-binary", type=Path,
                        help="Also compare small fresh-connection requests against this baseline; also measures official frpc visitor; needs thirteen ports")
    parser.add_argument("--hop-delay-ms", type=float, default=40,
                        help="One-way artificial visitor/frps hop delay in comparison mode")
    parser.add_argument("--probe-idle-target", action="store_true", help="Read-only check for SOCKS target EOF propagation")
    parser.add_argument("--compare-idle-seconds", type=float, default=0, help="Also compare one request after this idle gap")
    parser.add_argument("--compare-burst-width", type=int, default=0, help="Also compare a concurrent request burst")
    args = parser.parse_args()
    use_tls = args.tls != "off"
    verify_tls = args.tls != "insecure"
    ports = [int(x) for x in args.ports.split(",")]
    expected_ports = 13 if args.compare_swift_binary else 6
    assert len(ports) == expected_ports and len(set(ports)) == expected_ports
    assert 0 <= args.hop_delay_ms <= 200
    assert 0 <= args.compare_idle_seconds <= 60 and 0 <= args.compare_burst_width <= 8
    for port in ports:
        # Recheck real IPv4 and IPv6 availability on the runtime hosting the lab.
        with socket.socket(socket.AF_INET6) as v6, socket.socket() as v4:
            v6.setsockopt(socket.IPPROTO_IPV6, socket.IPV6_V6ONLY, 1)
            v6.bind(("::", port)); v4.bind(("0.0.0.0", port))
    work = args.work_dir.resolve()
    work.mkdir(parents=True, exist_ok=True)
    processes, servers, logs = [], [], []
    frps, frpc = args.frp_dir / "frps", args.frp_dir / "frpc"
    assert run([frps, "--version"]).stdout.strip() == b"0.72.0"
    assert run([frpc, "--version"]).stdout.strip() == b"0.72.0"
    cert, key = work / "ca.pem", work / "ca-key.pem"
    run(["openssl", "req", "-x509", "-newkey", "rsa:2048", "-nodes", "-days", "1", "-subj", "/CN=localhost",
         "-addext", "subjectAltName=DNS:localhost", "-addext", "basicConstraints=critical,CA:TRUE",
         "-keyout", key, "-out", cert])
    os.chmod(key, 0o600)

    def start(binary, config, name):
        log = (work / f"{name}.log").open("wb"); logs.append(log)
        p = subprocess.Popen([str(binary), "-c", str(config)], stdout=log, stderr=log)
        processes.append(p)
        return p

    def fixture(connection, local_port, mode):
        path = work / f"fixture-{secrets.token_hex(6)}.json"
        path.write_text(json.dumps(dict(connection=connection, caFile=str(cert), localPort=local_port, mode=mode)))
        os.chmod(path, 0o600)
        return path

    def wait_listen(port, process):
        for _ in range(100):
            assert process.poll() is None, "lab service exited; inspect private lab logs"
            try:
                with socket.create_connection(("127.0.0.1", port), timeout=.1):
                    return
            except OSError:
                time.sleep(.05)
        raise RuntimeError("lab listener timeout")

    try:
        for index, port in enumerate(ports[:2]):
            server = http.server.ThreadingHTTPServer(("127.0.0.1", port), Target)
            if index:
                ctx = ssl.SSLContext(ssl.PROTOCOL_TLS_SERVER); ctx.load_cert_chain(cert, key)
                server.socket = ctx.wrap_socket(server.socket, server_side=True)
            servers.append(server)
            threading.Thread(target=server.serve_forever, daemon=True).start()
        payload_file = work / "payload.bin"; payload_file.write_bytes(PAYLOAD)
        for index, mux in enumerate([True, False]):
            server_port, local_port = ports[2 + index], ports[4 + index]
            token, secret = secrets.token_hex(24), secrets.token_hex(24)
            password = secrets.token_hex(12)
            flag = str(mux).lower()
            server_tls = (f'transport.tls.force = true\ntransport.tls.certFile = "{cert}"\ntransport.tls.keyFile = "{key}"\n'
                          if use_tls else 'transport.tls.force = false\n')
            if use_tls and not verify_tls:
                server_tls = 'transport.tls.force = true\n'  # Official auto-generated certificate, no SAN/subject.
            client_trust = f'transport.tls.trustedCaFile = "{cert}"' if verify_tls else ''
            server_config = work / f"frps-{flag}.toml"
            server_config.write_text(f'''bindAddr = "127.0.0.1"
bindPort = {server_port}
auth.method = "token"
auth.token = "{token}"
auth.additionalScopes = ["HeartBeats", "NewWorkConns"]
transport.tcpMux = {flag}
{server_tls}
''')
            server_process = start(frps, server_config, f"frps-{flag}")
            wait_listen(server_port, server_process)
            client_config = work / f"frpc-{flag}.toml"
            client_config.write_text(f'''serverAddr = "127.0.0.1"
serverPort = {server_port}
user = "nas"
auth.method = "token"
auth.token = "{token}"
auth.additionalScopes = ["HeartBeats", "NewWorkConns"]
transport.tcpMux = {flag}
transport.tls.enable = {str(use_tls).lower()}
transport.tls.disableCustomTLSFirstByte = true
transport.tls.serverName = "localhost"
{client_trust}
[[proxies]]
name = "socks"
type = "stcp"
secretKey = "{secret}"
allowUsers = ["ios"]
transport.useEncryption = false
transport.useCompression = false
[proxies.plugin]
type = "socks5"
username = "lab"
password = "{password}"
''')
            for p in [server_config, client_config]: os.chmod(p, 0o600)
            client_process = start(frpc, client_config, f"frpc-{flag}")
            for _ in range(100):
                if b"start proxy success" in (work / f"frpc-{flag}.log").read_bytes(): break
                assert client_process.poll() is None, "official frpc exited"
                time.sleep(.05)
            else: raise RuntimeError("official frpc registration timeout")
            connection = dict(serverHost="127.0.0.1", serverPort=server_port, tlsServerName="localhost", trustedCAPEM=cert.read_text(),
                              user="ios", proxyName="nas.socks", token=token, secretKey=secret, socksUsername="lab", socksPassword=password,
                              tcpMux=mux, tlsEnabled=use_tls, tlsVerificationEnabled=verify_tls, useEncryption=False, useCompression=False)
            if use_tls and not verify_tls:
                connection.update(tlsServerName="wrong.invalid", trustedCAPEM="unused invalid CA")
            if not use_tls:
                # These inactive values must be ignored in explicit plain TCP mode.
                connection.update(tlsServerName="unused invalid name", trustedCAPEM="unused invalid PEM")
            swift_log = (work / f"swift-{flag}.log").open("wb"); logs.append(swift_log)
            p = subprocess.Popen([str(args.swift_binary), str(fixture(connection, local_port, "serve"))],
                                 stdin=subprocess.PIPE, stdout=subprocess.PIPE, stderr=swift_log)
            processes.append(p)
            # Readiness is bounded by the production handshake timeouts.
            ready = p.stdout.readline()
            if ready.strip() != b"READY":
                raise RuntimeError(f"Swift visitor startup failed (mux={flag}): " + (work / f"swift-{flag}.log").read_bytes()[-2048:].decode(errors="replace"))
            wait_listen(local_port, p)
            if args.probe_idle_target and mux:
                idle = probe_idle_target(local_port, password, ports[0])
                assert idle["directTargetEOFObserved"]
                (work / "idle-target-probe.json").write_text(json.dumps(idle, indent=2))
                print("IDLE TARGET: " + json.dumps(idle), flush=True)
            base = ["curl", "--silent", "--show-error", "--fail", "--max-time", "15", "--noproxy", "",
                    "--socks5-hostname", f"127.0.0.1:{local_port}", "--proxy-user", f"lab:{password}"]
            # Run HTTP and HTTPS concurrently through independent mux streams.
            requests = []
            for request_index in range(4):
                scheme = "http" if request_index % 2 == 0 else "https"
                port = ports[request_index % 2]
                output = work / f"response-{flag}-{request_index}.bin"
                command = base + ["--cacert", str(cert), "--output", str(output), f"{scheme}://localhost:{port}/binary"]
                request = subprocess.Popen(command, stdout=subprocess.PIPE, stderr=subprocess.PIPE)
                processes.append(request)
                requests.append((request, output))
            for request, output in requests:
                _, error = request.communicate(timeout=20)
                assert request.returncode == 0, error.decode(errors="replace")
                assert hashlib.sha256(output.read_bytes()).digest() == hashlib.sha256(PAYLOAD).digest(), "binary response corrupted"
            posted = run(base + ["--data-binary", f"@{payload_file}", f"http://localhost:{ports[0]}/echo"], timeout=20).stdout
            assert posted == PAYLOAD, "large upload corrupted"
            if mux:
                # Let both the Swift session and official frps issue real yamux pings.
                time.sleep(41)
                assert run(base + [f"http://localhost:{ports[0]}/binary"], timeout=20).stdout == PAYLOAD
            # A failed target TLS hostname must fail, while a valid original name succeeded.
            invalid = subprocess.run(base + ["--cacert", str(cert), f"https://127.0.0.1:{ports[1]}/binary"], capture_output=True)
            assert invalid.returncode != 0, "target TLS hostname validation was bypassed"
            p.stdin.write(b"\n"); p.stdin.flush()
            tail, error = p.communicate(timeout=10)
            assert p.returncode == 0 and b"all tunnels released" in tail, "Swift visitor failed; inspect private lab logs"
            print(f"PASS: official FRP 0.72.0 TLS={args.tls} tcpMux={flag}: Token + scoped heartbeats, STCP, authenticated SOCKS5, concurrent HTTP/HTTPS, 800 KB upload/download, target hostname rejection, cleanup", flush=True)
            if mux and args.compare_swift_binary:
                hop = DelayedHop(ports[6], server_port, args.hop_delay_ms / 1000)
                servers.append(hop)
                threading.Thread(target=hop.serve_forever, daemon=True).start()
                timings = {"before": [], "after": [], "official": []}
                phases = {label: [] for label in timings}
                scenarios = {name: {label: [] for label in timings} for name in ["burst", "afterIdle"]}
                try:
                    # Alternate runs; startup/probe time is excluded, every client request
                    # opens a fresh SOCKS/target TCP connection to a tiny HTTP/1.1 response.
                    for round_index in range(2):
                        for candidate_index, (label, binary) in enumerate([("before", args.compare_swift_binary), ("after", args.swift_binary), ("official", frpc)]):
                            comparison_port = ports[7 + round_index * 3 + candidate_index]
                            if label == "official":
                                official_config = work / f"official-{round_index}.toml"
                                official_config.write_text(f'''serverAddr = "127.0.0.1"
serverPort = {ports[6]}
user = "ios"
auth.method = "token"
auth.token = "{token}"
auth.additionalScopes = ["HeartBeats", "NewWorkConns"]
transport.tcpMux = true
transport.tls.enable = {str(use_tls).lower()}
transport.tls.disableCustomTLSFirstByte = true
transport.tls.serverName = "localhost"
{client_trust}
[[visitors]]
name = "socks-visitor"
type = "stcp"
serverUser = "nas"
serverName = "socks"
secretKey = "{secret}"
bindAddr = "127.0.0.1"
bindPort = {comparison_port}
''')
                                os.chmod(official_config, 0o600)
                                candidate = start(frpc, official_config, f"official-{round_index}")
                                wait_listen(comparison_port, candidate)
                            else:
                                trace_log = (work / f"phases-{label}-{round_index}.log").open("wb"); logs.append(trace_log)
                                candidate = subprocess.Popen([str(binary), str(fixture(connection | dict(serverPort=ports[6]), comparison_port, "serve"))],
                                                             stdin=subprocess.PIPE, stdout=subprocess.PIPE, stderr=trace_log)
                                processes.append(candidate)
                                assert candidate.stdout.readline().strip() == b"READY", "comparison visitor startup failed"
                            # Initial setup is excluded for every candidate. Leave
                            # enough time for bounded prewarming and equalize readiness.
                            time.sleep(.5)
                            for _ in range(12):
                                measured = measured_socks_request(comparison_port, password, ports[0])
                                timings[label].append(measured["total"]); phases[label].append(measured)
                            if args.compare_burst_width:
                                time.sleep(.5)
                                with concurrent.futures.ThreadPoolExecutor(max_workers=args.compare_burst_width) as executor:
                                    futures = [executor.submit(measured_socks_request, comparison_port, password, ports[0]) for _ in range(args.compare_burst_width)]
                                    scenarios["burst"][label].extend(f.result() for f in futures)
                            if args.compare_idle_seconds:
                                time.sleep(args.compare_idle_seconds)
                                scenarios["afterIdle"][label].append(measured_socks_request(comparison_port, password, ports[0]))
                            if label == "official":
                                candidate.terminate(); candidate.wait(timeout=5)
                            else:
                                candidate.stdin.write(b"\n"); candidate.stdin.flush()
                                tail, trace = candidate.communicate(timeout=10)
                                assert candidate.returncode == 0 and b"all tunnels released" in tail
                    report = {"artificialOneWayDelayMs": args.hop_delay_ms, "samplesMs": timings, "phasesMs": phases, "scenariosMs": scenarios,
                              "scenarioMedianMs": {name: {label: statistics.median(x["total"] for x in values) for label, values in data.items() if values} for name, data in scenarios.items()},
                              "medianMs": {label: statistics.median(values) for label, values in timings.items()},
                              "runtime": "production Swift mux/visitor vs official frpc 0.72.0; same Python SOCKS5/HTTP client, Linux I/O, not native iOS URLSession"}
                    (work / "latency-comparison.json").write_text(json.dumps(report, indent=2))
                    print("BENCH: " + json.dumps({key: value for key, value in report.items() if key not in ("samplesMs", "phasesMs", "scenariosMs")}), flush=True)
                finally:
                    hop.shutdown(); hop.server_close(); servers.remove(hop)
            lifecycle = run([args.swift_binary, fixture(connection, local_port, "pool-lifecycle")], timeout=25)
            assert b"PASS: expected pool-lifecycle" in lifecycle.stdout
            print(f"PASS: bounded preauthenticated pool, idle expiry and in-flight disconnect (TLS={args.tls}, mux={flag})", flush=True)
            cases = [("login-denied", dict(token="wrong")), ("probe-denied", dict(secretKey="wrong")),
                                  ("probe-denied", dict(socksPassword="wrong")), ("probe-denied", dict(user="not-allowed")),
                                  ("login-denied", dict(tcpMux=not mux)),
                                  ("login-denied", dict(tlsEnabled=not use_tls, tlsServerName="localhost", trustedCAPEM=cert.read_text()))]
            if use_tls and verify_tls:
                cases.append(("login-denied", dict(tlsServerName="wrong.invalid")))
            if use_tls and not verify_tls:
                cases.append(("login-denied", dict(tlsVerificationEnabled=True, trustedCAPEM=cert.read_text())))
            for mode, changes in cases:
                result = run([args.swift_binary, fixture(connection | changes, local_port, mode)], timeout=15)
                assert b"PASS: expected" in result.stdout
            print(f"PASS: official peer rejections (TLS={args.tls}, mux={flag}): wrong Token, STCP key, SOCKS password, visitor user, transport mismatch; no automatic TLS downgrade", flush=True)
            client_process.terminate(); client_process.wait(timeout=5)
            server_process.terminate(); server_process.wait(timeout=5)
    finally:
        for process in processes:
            if process.poll() is None:
                process.terminate()
                try: process.wait(timeout=5)
                except subprocess.TimeoutExpired: process.kill(); process.wait()
        for server in servers: server.shutdown(); server.server_close()
        for log in logs: log.close()
        print("Lab services stopped.", flush=True)


if __name__ == "__main__":
    main()
