import NetworkExtension

final class PacketTunnelProvider: NEPacketTunnelProvider {
  private let mtu = 1500
  private var processing = false
  private var cancelled = false

  override func startTunnel(
    options: [String: NSObject]?,
    completionHandler: @escaping (Error?) -> Void
  ) {
    cancelled = false
    let dataDir = providerConfigurationDataDir
      ?? FileManager.default.containerURL(
        forSecurityApplicationGroupIdentifier: "group.com.dayanvpn.client"
      )?.path
      ?? NSTemporaryDirectory()

    do {
      var startError: NSError?
      MobileStart(dataDir as NSString, true, &startError)
      if let startError = startError {
        completionHandler(startError)
        return
      }
    }
    MobileConnect()
    var packetError: NSError?
    MobilePacketStart(Int32(mtu), &packetError)
    if let packetError = packetError {
      completionHandler(packetError)
      return
    }

    let settings = NEPacketTunnelNetworkSettings(tunnelRemoteAddress: "172.19.0.1")
    settings.mtu = NSNumber(value: mtu)

    let ipv4 = NEIPv4Settings(addresses: ["172.19.0.1"], subnetMasks: ["255.255.255.252"])
    ipv4.includedRoutes = [NEIPv4Route.default()]
    ipv4.excludedRoutes = [
      NEIPv4Route(destinationAddress: "127.0.0.0", subnetMask: "255.0.0.0")
    ]
    settings.ipv4Settings = ipv4

    let ipv6 = NEIPv6Settings(addresses: ["fdfe:dcba:9876::1"], networkPrefixLengths: [126])
    ipv6.includedRoutes = [NEIPv6Route.default()]
    settings.ipv6Settings = ipv6

    settings.dnsSettings = NEDNSSettings(servers: ["172.19.0.2"])
    settings.dnsSettings?.matchDomains = [""]

    setTunnelNetworkSettings(settings) { [weak self] error in
      guard let self = self else { return }
      if let error = error {
        MobilePacketStop()
        MobileStop()
        completionHandler(error)
        return
      }
      self.processing = true
      self.readPackets()
      self.writePackets()
      completionHandler(nil)
    }
  }

  override func stopTunnel(
    with reason: NEProviderStopReason,
    completionHandler: @escaping () -> Void
  ) {
    cancelled = true
    processing = false
    MobilePacketStop()
    MobileStop()
    completionHandler()
  }

  override func handleAppMessage(_ messageData: Data, completionHandler: ((Data?) -> Void)?) {
    completionHandler?(MobilePacketRunning() ? Data("running".utf8) : Data("stopped".utf8))
  }

  override func sleep(completionHandler: @escaping () -> Void) {
    completionHandler()
  }

  override func wake() {
    if MobilePacketRunning() {
      readPackets()
      writePackets()
    }
  }

  private var providerConfigurationDataDir: String? {
    (protocolConfiguration as? NETunnelProviderProtocol)?
      .providerConfiguration?["dataDir"] as? String
  }

  private func readPackets() {
    guard processing, !cancelled else { return }
    packetFlow.readPackets { [weak self] packets, protocols in
      guard let self = self, self.processing, !self.cancelled else { return }
      for packet in packets {
        let encoded = packet.map { String(format: "%02x", $0) }.joined()
        var packetError: NSError?
        MobilePacketWriteHex(encoded, &packetError)
        if let packetError = packetError {
          self.cancelTunnel(packetError.localizedDescription)
          return
        }
      }
      self.readPackets()
    }
  }

  private func writePackets() {
    guard processing, !cancelled else { return }
    let workItem = DispatchWorkItem { [weak self] in
      guard let self = self, self.processing, !self.cancelled else { return }
      if let encoded = MobilePacketReadHex(), !encoded.isEmpty,
         let packet = decodeHex(encoded) {
        let protocolNumber: Int32
        if packet.first.map({ $0 >> 4 == 6 }) == true {
          protocolNumber = AF_INET6
        } else {
          protocolNumber = AF_INET
        }
        self.packetFlow.writePackets([packet], withProtocols: [NSNumber(value: protocolNumber)])
      }
      DispatchQueue.global(qos: .userInitiated).asyncAfter(deadline: .now() + 0.001) {
        self.writePackets()
      }
    }
    DispatchQueue.global(qos: .userInitiated).async(execute: workItem)
  }

  private func cancelTunnel(_ message: String) {
    cancelled = true
    processing = false
    MobilePacketStop()
    cancelTunnelWithError(NSError(
      domain: "com.dayanvpn.client.PacketTunnel",
      code: 1,
      userInfo: [NSLocalizedDescriptionKey: message]
    ))
  }
}

private func decodeHex(_ encoded: String) -> Data? {
  guard encoded.count % 2 == 0 else { return nil }
  var data = Data()
  var index = encoded.startIndex
  while index < encoded.endIndex {
    let next = encoded.index(index, offsetBy: 2)
    guard let byte = UInt8(encoded[index..<next], radix: 16) else { return nil }
    data.append(byte)
    index = next
  }
  return data
}
