import 'dart:async';
import 'dart:io';

import 'package:http/http.dart' as http;
import 'package:network_info_plus/network_info_plus.dart';

const Duration _kConnectTimeout = Duration(milliseconds: 300);
const Duration _kHttpTimeout = Duration(seconds: 1);
const int _kMaxConcurrent = 50;

/// Discover the local /24 subnet's Hikvision cameras.
Future<List<String>> scan() async {
  final localIp = await _localIp();
  if (localIp == null) return [];
  final prefix = localIp.split('.').sublist(0, 3).join('.');
  final hosts = [for (int i = 1; i <= 254; i++) '$prefix.$i'];
  final found = <String>[];
  await _runPool(hosts, _kMaxConcurrent, (String ip) async {
    if (await _isOpen(ip) && await _isHikvision(ip)) found.add(ip);
  });
  found.sort(_ipCompare);
  return found;
}

/// Local LAN IPv4, no permissions required. Falls back to network_info_plus.
Future<String?> _localIp() async {
  try {
    final ifaces = await NetworkInterface.list(
      type: InternetAddressType.IPv4,
      includeLoopback: false,
    );
    for (final iface in ifaces) {
      for (final addr in iface.addresses) {
        if (_isLan(addr.address)) return addr.address;
      }
    }
  } catch (_) {
    // fall through to the plugin
  }
  try {
    final ip = await NetworkInfo().getWifiIP();
    if (ip != null && ip.isNotEmpty && _isLan(ip)) return ip;
  } catch (_) {}
  return null;
}

bool _isLan(String ip) {
  if (ip.startsWith('127.')) return false;
  if (ip.startsWith('169.254.')) return false;
  if (ip.startsWith('192.168.')) return true;
  if (ip.startsWith('10.')) return true;
  if (ip.startsWith('172.')) {
    final second = int.tryParse(ip.split('.')[1]) ?? -1;
    if (second >= 16 && second <= 31) return true;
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
        (r.headers['www-authenticate'] ?? '').toLowerCase().contains('digest')) {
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
