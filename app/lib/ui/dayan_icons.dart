import 'package:flutter/material.dart';
import 'package:flutter_svg/flutter_svg.dart';

/// The DayanVPN icon family — original vector icons drawn on a 24×24 grid
/// with a consistent 1.8 stroke, round caps/joins, and `currentColor`, so
/// they take on the brand state color at runtime. They share one geometry
/// language (shield, bolt, globe, line controls) so the product reads as a
/// single designed system instead of a mix of stock and custom marks.
///
/// Use [DayanIcon] in place of `Icon(Icons.*)` on the surfaces that carry
/// the brand: the connection control, navigation, status and key actions.
library;

class DayanIcon extends StatelessWidget {
  const DayanIcon(
    this.kind,
    {
      super.key,
      this.size = 24,
      this.color,
      this.strokeWidth = 1.8,
    });

  enum Kind {
    shield,
    shieldCheck,
    shieldOff,
    bolt,
    globe,
    server,
    settings,
    info,
    check,
    close,
    chevronRight,
    chevronLeft,
    chevronDown,
    arrowUp,
    arrowDown,
    lock,
    unlock,
    search,
    sync,
    warning,
    account,
    history,
    dashboard,
    logs,
    key,
    route,
    dns,
    cloud,
  }

  final Kind kind;
  final double size;
  final Color? color;
  final double strokeWidth;

  String get _data => _paths[kind]!;

  @override
  Widget build(BuildContext context) {
    final c = color ?? IconTheme.of(context).color ?? Colors.white;
    final svg = '<svg xmlns="http://www.w3.org/2000/svg" width="$size" '
        'height="$size" viewBox="0 0 24 24" fill="none" '
        'stroke="${_hex(c)}" stroke-width="$strokeWidth" '
        'stroke-linecap="round" stroke-linejoin="round">$_data</svg>';
    return SvgPicture.string(
      svg,
      key: ValueKey(svg),
      matchTextDirection: true,
    );
  }

  static String _hex(Color c) {
    return '#${c.value.toRadixString(16).padLeft(8, '0').toUpperCase()}';
  }
}

final _paths = <DayanIcon.Kind, String>{
  // A shield: the product's core metaphor.
  DayanIcon.Kind.shield:
      '<path d="M12 3l7 2.6v4.9c0 4.4-2.9 7.3-7 8.5-4.1-1.2-7-4.1-7-8.5V5.6L12 3z"/>',
  // Shield with a check — secured / connected.
  DayanIcon.Kind.shieldCheck:
      '<path d="M12 3l7 2.6v4.9c0 4.4-2.9 7.3-7 8.5-4.1-1.2-7-4.1-7-8.5V5.6L12 3z"/>'
      '<path d="M8.6 12.1l2.3 2.3 4.5-4.5"/>',
  // Shield struck through — disconnected / off.
  DayanIcon.Kind.shieldOff:
      '<path d="M12 3l7 2.6v4.9c0 4.4-2.9 7.3-7 8.5-4.1-1.2-7-4.1-7-8.5V5.6L12 3z"/>'
      '<path d="M4.5 4.5l15 15"/>',
  // Lightning bolt — speed.
  DayanIcon.Kind.bolt: '<path d="M13 2L4.5 13.5H11l-1 8.5L19.5 10H13l0-8z"/>',
  // Globe — server locations / global network.
  DayanIcon.Kind.globe:
      '<circle cx="12" cy="12" r="9"/>'
      '<path d="M3.5 9.5h17M3.5 14.5h17M12 3c2.5 2.4 2.5 15.6 0 18M12 3c-2.5 2.4-2.5 15.6 0 18"/>',
  // Server — a stacked node.
  DayanIcon.Kind.server:
      '<rect x="4" y="4" width="16" height="6" rx="2"/>'
      '<rect x="4" y="14" width="16" height="6" rx="2"/>'
      '<path d="M7 7h.01M7 17h.01"/>',
  // Settings — a rounded gear.
  DayanIcon.Kind.settings:
      '<circle cx="12" cy="12" r="3"/>'
      '<path d="M12 2.5v2.2M12 19.3v2.2M21.5 12h-2.2M4.7 12H2.5M18.7 5.3l-1.6 1.6M6.9 17.1l-1.6 1.6M18.7 18.7l-1.6-1.6M6.9 6.9 5.3 5.3"/>',
  // Info — circle with a stem.
  DayanIcon.Kind.info: '<circle cx="12" cy="12" r="9"/><path d="M12 11v5M12 7.6h.01"/>',
  DayanIcon.Kind.check: '<path d="M5 12.5l4.5 4.5L19 7"/>',
  DayanIcon.Kind.close: '<path d="M6 6l12 12M18 6L6 18"/>',
  DayanIcon.Kind.chevronRight: '<path d="M9.5 6l6 6-6 6"/>',
  DayanIcon.Kind.chevronLeft: '<path d="M14.5 6l-6 6 6 6"/>',
  DayanIcon.Kind.chevronDown: '<path d="M6 9.5l6 6 6-6"/>',
  // Data transfer arrows.
  DayanIcon.Kind.arrowUp: '<path d="M12 19V5M6 11l6-6 6 6"/>',
  DayanIcon.Kind.arrowDown: '<path d="M12 5v14M6 13l6 6 6-6"/>',
  DayanIcon.Kind.lock:
      '<rect x="5" y="10.5" width="14" height="10" rx="2.5"/>'
      '<path d="M8 10.5V8a4 4 0 0 1 8 0v2.5"/>',
  DayanIcon.Kind.unlock:
      '<rect x="5" y="10.5" width="14" height="10" rx="2.5"/>'
      '<path d="M8 10.5V8a4 4 0 0 1 7.5-2"/>',
  DayanIcon.Kind.search:
      '<circle cx="11" cy="11" r="6.5"/><path d="M16 16l4.5 4.5"/>',
  DayanIcon.Kind.sync:
      '<path d="M4 9a8 8 0 0 1 13.5-3.5L20 8"/>'
      '<path d="M20 4v4h-4"/>'
      '<path d="M20 15a8 8 0 0 1-13.5 3.5L4 16"/>'
      '<path d="M4 20v-4h4"/>',
  DayanIcon.Kind.warning:
      '<path d="M12 3.5l9 16H3l9-16z"/><path d="M12 9.5v4M12 16.5h.01"/>',
  DayanIcon.Kind.account:
      '<circle cx="12" cy="8" r="4"/><path d="M4.5 20a7.5 7.5 0 0 1 15 0"/>',
  DayanIcon.Kind.history:
      '<path d="M3.5 12a8.5 8.5 0 1 0 2.6-6.1L3.5 8.5"/>'
      '<path d="M3 3.5v5h5"/><path d="M12 8.5V12l3 2"/>',
  DayanIcon.Kind.dashboard:
      '<rect x="3.5" y="4" width="7" height="7" rx="2"/>'
      '<rect x="13.5" y="4" width="7" height="11" rx="2"/>'
      '<rect x="3.5" y="14" width="7" height="6" rx="2"/>'
      '<rect x="13.5" y="18.5" width="7" height="2.5" rx="1"/>',
  DayanIcon.Kind.logs:
      '<path d="M6 3.5h9l4 4V20a.5.5 0 0 1-.5.5H6A.5.5 0 0 1 5.5 20V4a.5.5 0 0 1 .5-.5z"/>'
      '<path d="M15 3.5V8h4M8.5 13h7M8.5 16.5h7"/>',
  DayanIcon.Kind.key:
      '<circle cx="8" cy="8" r="4"/>'
      '<path d="M11 11l8 8M16 16l2-2M14 14l2-2"/>',
  // A route: nodes joined by a path (routing / region).
  DayanIcon.Kind.route:
      '<circle cx="5" cy="6" r="2"/><circle cx="19" cy="18" r="2"/>'
      '<path d="M7 6h6a3 3 0 0 1 0 6H9a3 3 0 0 0 0 6h8"/>',
  // DNS: a globe with a center and a dot (name resolution).
  DayanIcon.Kind.dns:
      '<circle cx="12" cy="12" r="9"/><circle cx="12" cy="12" r="2.4"/>'
      '<path d="M3.5 9.5h17M3.5 14.5h17"/>',
  // Cloud (WARP / relay endpoints).
  DayanIcon.Kind.cloud:
      '<path d="M7 18a4 4 0 0 1 0-8 5 5 0 0 1 9.6-1.5A3.5 3.5 0 0 1 17 18H7z"/>',
};
