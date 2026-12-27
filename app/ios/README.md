# iOS native implementation

This directory contains the native iOS Runner and Packet Tunnel project
implementation. `Runner/AppDelegate.swift` installs the Flutter method and
status channels; `PacketTunnel/PacketTunnelProvider.swift` owns the
`NEPacketTunnelProvider` packet flow. The Go userspace packet bridge is in
`core/mobile/packet_ios.go`.

This is a real native packet-adapter implementation based on the existing Go
core, but it is not claimed complete until it has been compiled with Apple
toolchains and tested with real traffic on a physical iPhone.
