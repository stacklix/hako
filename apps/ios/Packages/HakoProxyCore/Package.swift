// swift-tools-version: 5.7
import PackageDescription

let package = Package(name: "HakoProxyCore", platforms: [.iOS(.v15)],
    products: [.library(name: "HakoProxyCore", targets: ["HakoProxyCore"])],
    targets: [
        .target(name: "HakoProxyCore", dependencies: ["HevSocks5Tunnel"]),
        .binaryTarget(name: "HevSocks5Tunnel",
            url: "https://github.com/EbrahimTahernejad/Tun2SocksKit/releases/download/5.20.0/HevSocks5Tunnel.xcframework.zip",
            checksum: "cef448483aecf8f5bf600fe14ae34c986409978e0c07309d851bb3aa12a65030")
    ])
