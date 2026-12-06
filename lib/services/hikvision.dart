import 'dart:async';
import 'dart:convert';
import 'dart:math';

import 'package:crypto/crypto.dart';
import 'package:http/http.dart' as http;

import 'onvif.dart';

const Duration _kAuthTimeout = Duration(seconds: 5);
const Duration _kControlTimeout = Duration(seconds: 2);

const String _kNoChallenge =
    'Устройство не поддерживает Hikvision ISAPI или ONVIF';
const String _kUnreachable = 'Камера недоступна — проверьте сеть';
const String _kBadCreds = 'Неверный логин или пароль';

class HikvisionCamera {
  final String host;
  final String user;
  final String password;
  final int channel;

  /// Last auth failure reason (set by [checkAuth]); null on success / not tried.
  String? authError;
  OnvifCamera? _onvif;

  HikvisionCamera(this.host, this.user, this.password, {this.channel = 1});

  String get protocol => _onvif == null ? 'Hikvision' : 'ONVIF';

  String get _base => 'http://$host';
  String get _deviceInfoPath => '/ISAPI/System/deviceInfo';

  /// Hikvision substream or the URI supplied by an ONVIF camera.
  String rtspUrl({int stream = 2}) {
    final onvif = _onvif;
    if (onvif != null) return onvif.rtspUrl();
    final u = Uri.encodeComponent(user);
    final p = Uri.encodeComponent(password);
    final st = stream.toString().padLeft(2, '0');
    return 'rtsp://$u:$p@$host:554/Streaming/Channels/$channel$st';
  }

  /// Uses Hikvision ISAPI first and falls back to ONVIF for other cameras.
  Future<bool> checkAuth() async {
    authError = null;
    _onvif = null;
    http.Response probe;
    try {
      probe = await http
          .get(Uri.parse('$_base$_deviceInfoPath'))
          .timeout(_kAuthTimeout);
    } catch (_) {
      authError = _kUnreachable;
      return false;
    }
    if (probe.statusCode != 401) {
      final onvif = OnvifCamera(host, user, password);
      if (await onvif.connect()) {
        _onvif = onvif;
        return true;
      }
      authError = onvif.authError ?? _kNoChallenge;
      return false;
    }
    http.Response r;
    try {
      r = await _digestRequest(
        'GET',
        _deviceInfoPath,
        body: null,
      ).timeout(_kAuthTimeout);
    } catch (_) {
      authError = _kUnreachable;
      return false;
    }
    if (r.statusCode == 200) return true;
    authError = _kBadCreds;
    return false;
  }

  Future<void> ptzContinuous(int pan, int tilt, int zoom) {
    final onvif = _onvif;
    if (onvif != null) return onvif.ptzContinuous(pan, tilt, zoom);
    return _put(
      '/ISAPI/PTZCtrl/channels/$channel/continuous',
      '<PTZData><pan>$pan</pan><tilt>$tilt</tilt><zoom>$zoom</zoom></PTZData>',
    );
  }

  Future<void> ptzStop() {
    final onvif = _onvif;
    return onvif == null ? ptzContinuous(0, 0, 0) : onvif.ptzStop();
  }

  Future<void> focus(int value) {
    final onvif = _onvif;
    if (onvif != null) return onvif.focus(value);
    return _put(
      '/ISAPI/System/Video/inputs/channels/$channel/focus',
      '<FocusData><focus>$value</focus></FocusData>',
    );
  }

  Future<void> focusStop() {
    final onvif = _onvif;
    return onvif == null ? focus(0) : onvif.focusStop();
  }

  Future<void> _put(String path, String body) {
    return _digestRequest('PUT', path, body: body).timeout(_kControlTimeout);
  }

  /// Two-step HTTP Digest: send once without auth, on 401 parse the challenge,
  /// build the Authorization header and resend.
  Future<http.Response> _digestRequest(
    String method,
    String path, {
    String? body,
  }) async {
    final first = await _raw(method, path, body, null);
    if (first.statusCode != 401) return first;
    final www = first.headers['www-authenticate'] ?? '';
    if (www.isEmpty) return first;
    final auth = _buildDigestHeader(method, path, www);
    return _raw(method, path, body, auth);
  }

  Future<http.Response> _raw(
    String method,
    String path,
    String? body,
    String? auth,
  ) async {
    final req = http.Request(method, Uri.parse('$_base$path'));
    if (body != null) req.headers['Content-Type'] = 'application/xml';
    if (auth != null) req.headers['Authorization'] = auth;
    if (body != null) req.body = body;
    return http.Response.fromStream(await req.send());
  }

  String _buildDigestHeader(String method, String path, String www) {
    final params = _parseDigestParams(www);
    final realm = params['realm'] ?? '';
    final nonce = params['nonce'] ?? '';
    final qop = params['qop'];
    final opaque = params['opaque'];

    final ha1 = md5.convert(utf8.encode('$user:$realm:$password')).toString();
    final ha2 = md5.convert(utf8.encode('$method:$path')).toString();

    final String response;
    final String nc;
    final String cnonce;
    final String chosenQop;
    if (qop != null && qop.isNotEmpty) {
      nc = '00000001';
      cnonce = _randomCnonce();
      chosenQop = qop.split(',').first.trim();
      response = md5
          .convert(utf8.encode('$ha1:$nonce:$nc:$cnonce:$chosenQop:$ha2'))
          .toString();
    } else {
      nc = '';
      cnonce = '';
      chosenQop = '';
      response = md5.convert(utf8.encode('$ha1:$nonce:$ha2')).toString();
    }

    final buf = StringBuffer(
      'Digest username="$user", realm="$realm", nonce="$nonce", '
      'uri="$path", response="$response"',
    );
    if (chosenQop.isNotEmpty) {
      buf.write(', qop=$chosenQop, nc=$nc, cnonce="$cnonce"');
    }
    if (opaque != null && opaque.isNotEmpty) {
      buf.write(', opaque="$opaque"');
    }
    return buf.toString();
  }

  Map<String, String> _parseDigestParams(String www) {
    final s = www.toLowerCase().startsWith('digest') ? www.substring(6) : www;
    final out = <String, String>{};
    final re = RegExp(r'(\w+)=(?:"([^"]*)"|([^,]+))');
    for (final m in re.allMatches(s)) {
      final key = m.group(1)!;
      final val = m.group(2) ?? (m.group(3) ?? '').trim();
      out[key] = val;
    }
    return out;
  }

  String _randomCnonce() {
    final r = Random.secure();
    final bytes = List<int>.generate(8, (_) => r.nextInt(256));
    return bytes.map((b) => b.toRadixString(16).padLeft(2, '0')).join();
  }
}
