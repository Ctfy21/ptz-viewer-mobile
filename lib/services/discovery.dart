import 'dart:async';
import 'dart:io';

import 'package:http/http.dart' as http;
import 'package:network_info_plus/network_info_plus.dart';

const Duration _kConnectTimeout = Duration(milliseconds: 300);
const Duration _kHttpTimeout = Duration(seconds: 1);
const int _kMaxConcurrent = 50;

/// Discover Hikvision cameras across every local LAN interface — including
/// VPN tunnels (SSTP/OpenVPN/WireGuard/Tailscale), not just Wi-Fi. Each
/// interface's /24 subnet is scanned.
Future<List<String>> scan() async {
  final ips = await _localIps();
  final prefixes = <String>{};
  for (final ip in ips) {
    final p = prefixOf(ip);
    if (p != null) prefixes.add(p);
  }
  return _scanPrefixes(prefixes.toList());
}

/// Scan a specific /24 subnet, entered as any IP in it (e.g. "10.8.0.1")
/// or as a prefix/"CIDR" ("10.8.0" / "10.8.0.0/24"). Use this for VPN
/// subnets that auto-detection missed.
Future<List<String>> scanSubnet(String ipOrPrefix) {
  final p = prefixOf(ipOrPrefix);
  if (p == null) return Future.value(<String>[]);
  return _scanPrefixes([p]);
}

Future<List<String>> _scanPrefixes(List<String> prefixes) async {
  final hosts = <String>[];
  for (final prefix in prefixes) {
    for (int i = 1; i <= 254; i++) {
      hosts.add('$prefix.$i');
    }
  }
  final found = <String>[];
  await _runPool(hosts, _kMaxConcurrent, (String ip) async {
    if (await _isOpen(ip) && await _isHikvision(ip)) found.add(ip);
  });
  found.sort(_ipCompare);
  return found;
}

/// "10.8.0.1" / "10.8.0.0/24" / "10.8.0" -> "10.8.0". null if not parseable.
String? prefixOf(String input) {
  final s = input.split('/').first.trim();
  final parts = s.split('.').where((p) => p.isNotEmpty).toList();
  if (parts.length < 3) return null;
  final first3 = parts.sublist(0, 3);
  if (first3.any((p) => int.tryParse(p) == null)) return null;
  return first3.join('.');
}

/// All LAN IPv4 addresses across all interfaces (Wi-Fi + VPN), no permissions.
Future<List<String>> _localIps() async {
  final out = <String>[];
  try {
    final ifaces = await NetworkInterface.list(
      type: InternetAddressType.IPv4,
      includeLoopback: false,
    );
    for (final iface in ifaces) {
      for (final addr in iface.addresses) {
        if (_isLan(addr.address) && !out.contains(addr.address)) {
          out.add(addr.address);
        }
      }
    }
  } catch (_) {
    // fall through to the plugin
  }
  if (out.isEmpty) {
    try {
      final ip = await NetworkInfo().getWifiIP();
      if (ip != null && ip.isNotEmpty && _isLan(ip)) out.add(ip);
    } catch (_) {}
  }
  return out;
}

bool _isLan(String ip) {
  if (ip.startsWith('127.')) return false;
  if (ip.startsWith('169.254.')) return false; // link-local
  if (ip.startsWith('192.168.')) return true;
  if (ip.startsWith('10.')) return true;
  if (ip.startsWith('172.')) {
    final second = int.tryParse(ip.split('.')[1]) ?? -1;
    if (second >= 16 && second <= 31) return true; // private
  }
  if (ip.startsWith('100.')) {
    final second = int.tryParse(ip.split('.')[1]) ?? -1;
    if (second >= 64 && second <= 127) return true; // CGNAT / Tailscale / VPN
  }
  return false;
}

Future<void> _runPool<T>(
  List<T> items,
  int size,
  Future<void> Function(T) fn,
) async {
  int i = 0;
  Future<void> worker() async {
    while (i < items.length) {
      final idx = i;
      i++;
      await fn(items[idx]);
    }
  }

  await Future.wait([for (int w = 0; w < size; w++) worker()]);
}

Future<bool> _isOpen(String ip) async {
  try {
    final socket = await Socket.connect(InternetAddress(ip), 80,
        timeout: _kConnectTimeout);
    socket.destroy();
    return true;
  } catch (_) {
    return false;
  }
}

Future<bool> _isHikvision(String ip) async {
  try {
    final r = await http
        .get(Uri.parse('http://$ip/ISAPI/System/deviceInfo'))
        .timeout(_kHttpTimeout);
    if (r.statusCode == 401 &&
        (r.headers['www-authenticate'] ?? '')
            .toLowerCase()
            .contains('digest')) {
      return true;
    }
    if (r.statusCode == 200 && _looksLikeIsapi(r)) return true;
    return false;
  } catch (_) {
    return false;
  }
}

bool _looksLikeIsapi(http.Response r) {
  final body = r.body.toLowerCase();
  if (body.length > 64 && body.substring(0, 64).contains('<!doctype html')) {
    return false;
  }
  if (body.length > 300 && body.substring(0, 300).contains('<html')) {
    return false;
  }
  final ctype = (r.headers['content-type'] ?? '').toLowerCase();
  return ctype.contains('xml') || body.contains('<device');
}

int _ipCompare(String a, String b) {
  final pa = a.split('.').map(int.parse).toList();
  final pb = b.split('.').map(int.parse).toList();
  for (int i = 0; i < 4; i++) {
    final c = pa[i].compareTo(pb[i]);
    if (c != 0) return c;
  }
  return 0;
}
