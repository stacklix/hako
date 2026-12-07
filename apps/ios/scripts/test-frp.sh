#!/usr/bin/env bash
set -euo pipefail
cd "$(dirname "$0")/.."
out="$(mktemp -d)"
trap 'rm -rf "$out"' EXIT
compiler="${SWIFTC:-swiftc}"
flags=(-swift-version 5)
if [[ "$(uname -s)" == Linux ]]; then
  flags+=(-I Tests/FRPSupport)
  if [[ -n "${FRP_OPENSSL_ROOT:-}" ]]; then
    flags+=(-Xcc "-I$FRP_OPENSSL_ROOT/usr/include" -Xcc "-I$FRP_OPENSSL_ROOT/usr/include/x86_64-linux-gnu" -L "$FRP_OPENSSL_ROOT/usr/lib/x86_64-linux-gnu")
  fi
fi
sources=(ShareShared/HakoHTTPUserAgent.swift Hako/Shared/FRP/FRPProtocol.swift Hako/Shared/FRP/FRPCrypto.swift Hako/Shared/FRP/FRPYamux.swift Hako/Shared/FRP/FRPConnectionTimings.swift Hako/Shared/FRP/FRPVisitor.swift Hako/Shared/FRP/FRPHTTPAccess.swift)
"$compiler" "${flags[@]}" "${sources[@]}" Tests/FRPSupport/DuplexStream.swift Tests/FRPProtocolTests.swift -o "$out/protocol"
"$out/protocol"
"$compiler" "${flags[@]}" "${sources[@]}" Tests/FRPSupport/DuplexStream.swift Tests/FRPYamuxTests.swift -o "$out/yamux"
"$out/yamux"
"$compiler" "${flags[@]}" Hako/Shared/FRP/FRPConnectionTimings.swift Tests/FRPConnectionTimingTests.swift -o "$out/timings"
"$out/timings"
"$compiler" "${flags[@]}" "${sources[@]}" Tests/FRPSupport/DuplexStream.swift Tests/FRPLocalSOCKSTests.swift -o "$out/local-socks"
"$out/local-socks"
"$compiler" "${flags[@]}" "${sources[@]}" Tests/FRPSupport/DuplexStream.swift Tests/FRPPoolTests.swift -o "$out/pool"
"$out/pool"
if [[ "$(uname -s)" == Darwin ]]; then
  "$compiler" -swift-version 5 Hako/Shared/FRP/FRPProtocol.swift Hako/Shared/FRP/FRPNetworkStream.swift Tests/FRPTransportTests.swift -o "$out/transport"
  "$out/transport"
fi
if [[ -n "${FRP_INTEROP_OUTPUT:-}" ]]; then
  "$compiler" "${flags[@]}" "${sources[@]}" Hako/Shared/FRP/FRPNetworkStream.swift Tests/FRPSupport/LinuxStreams.swift Tests/FRPInteropMain.swift -o "$FRP_INTEROP_OUTPUT"
fi
