import 'dart:async';
import 'dart:convert';
import 'dart:math';

import 'package:crypto/crypto.dart';
import 'package:http/http.dart' as http;

const Duration _kOnvifTimeout = Duration(seconds: 5);
const String _kBadCreds = 'Неверный логин или пароль';
const String _kUnsupported = 'Камера не поддерживает Hikvision ISAPI или ONVIF';
const String _kStreamError = 'ONVIF: не удалось получить адрес видеопотока';

class OnvifCamera {
  final String host;
  final String user;
  final String password;

  String? authError;
  String? _profileToken;
  String? _videoSourceToken;
  String? _streamUrl;
  Uri? _mediaUri;
  Uri? _ptzUri;
  Uri? _imagingUri;

  OnvifCamera(this.host, this.user, this.password);

  Uri get _base => Uri.parse('http://$host');
  Uri get _deviceUri => _base.replace(path: '/onvif/device_service');

  static Future<bool> probe(
    String host, {
    Duration timeout = const Duration(seconds: 1),
  }) async {
    try {
      final response = await http
          .post(
            Uri.parse('http://$host/onvif/device_service'),
            headers: const {
              'Content-Type': 'application/soap+xml; charset=utf-8',
            },
            body: _envelope(
              '<tds:GetCapabilities xmlns:tds="http://www.onvif.org/ver10/device/wsdl">'
              '<tds:Category>All</tds:Category></tds:GetCapabilities>',
            ),
          )
          .timeout(timeout);
      if (response.statusCode == 401) {
        final challenge = response.headers['www-authenticate'] ?? '';
        return challenge.toLowerCase().contains('digest') ||
            challenge.toLowerCase().contains('basic');
      }
      return response.statusCode == 200 &&
          response.body.contains('GetCapabilitiesResponse') &&
          response.body.toLowerCase().contains('onvif');
    } catch (_) {
      return false;
    }
  }

  Future<bool> connect() async {
    authError = null;
    _profileToken = null;
    _videoSourceToken = null;
    _streamUrl = null;
    try {
      final capabilities = await _post(
        _deviceUri,
        '<tds:GetCapabilities xmlns:tds="http://www.onvif.org/ver10/device/wsdl">'
            '<tds:Category>All</tds:Category></tds:GetCapabilities>',
        'http://www.onvif.org/ver10/device/wsdl/GetCapabilities',
      );
      if (capabilities.statusCode == 401 || capabilities.statusCode == 403) {
        authError = _kBadCreds;
        return false;
      }
      if (capabilities.statusCode != 200 ||
          !capabilities.body.contains('GetCapabilitiesResponse')) {
        authError = _kUnsupported;
        return false;
      }

      _mediaUri =
          _serviceUri(capabilities.body, 'Media') ??
          _base.replace(path: '/onvif/media');
      _ptzUri = _serviceUri(capabilities.body, 'PTZ');
      _imagingUri = _serviceUri(capabilities.body, 'Imaging');

      final profilesResponse = await _post(
        _mediaUri!,
        '<trt:GetProfiles xmlns:trt="http://www.onvif.org/ver10/media/wsdl"/>',
        'http://www.onvif.org/ver10/media/wsdl/GetProfiles',
      );
      if (profilesResponse.statusCode == 401 ||
          profilesResponse.statusCode == 403) {
        authError = _kBadCreds;
        return false;
      }
      if (profilesResponse.statusCode != 200) {
        authError = _kStreamError;
        return false;
      }

      final profiles = _parseProfiles(profilesResponse.body);
      if (profiles.isEmpty) {
        authError = _kStreamError;
        return false;
      }
      profiles.sort((a, b) => a.pixels.compareTo(b.pixels));
      final profile = profiles.firstWhere(
        (p) => p.pixels > 0,
        orElse: () => profiles.first,
      );
      _profileToken = profile.token;
      _videoSourceToken = profile.videoSourceToken;

      final streamResponse = await _post(
        _mediaUri!,
        '<trt:GetStreamUri xmlns:trt="http://www.onvif.org/ver10/media/wsdl" '
            'xmlns:tt="http://www.onvif.org/ver10/schema">'
            '<trt:StreamSetup><tt:Stream>RTP-Unicast</tt:Stream>'
            '<tt:Transport><tt:Protocol>RTSP</tt:Protocol></tt:Transport>'
            '</trt:StreamSetup><trt:ProfileToken>${_xmlEscape(profile.token)}'
            '</trt:ProfileToken></trt:GetStreamUri>',
        'http://www.onvif.org/ver10/media/wsdl/GetStreamUri',
      );
      if (streamResponse.statusCode == 401 ||
          streamResponse.statusCode == 403) {
        authError = _kBadCreds;
        return false;
      }
      final streamUri = streamResponse.statusCode == 200
          ? _firstValue(streamResponse.body, 'Uri')
          : null;
      if (streamUri == null || !streamUri.toLowerCase().startsWith('rtsp://')) {
        authError = _kStreamError;
        return false;
      }
      _streamUrl = _withCredentials(streamUri);
      return true;
    } on TimeoutException {
      authError = 'ONVIF: камера не отвечает';
      return false;
    } catch (e) {
      authError = 'ONVIF: ошибка подключения: $e';
      return false;
    }
  }

  String rtspUrl() {
    final url = _streamUrl;
    if (url == null) throw StateError('ONVIF camera is not connected');
    return url;
  }

  Future<void> ptzContinuous(int pan, int tilt, int zoom) async {
    final uri = _ptzUri;
    final token = _profileToken;
    if (uri == null || token == null) {
      throw StateError('ONVIF: PTZ не поддерживается');
    }
    await _checkedPost(
      uri,
      '<tptz:ContinuousMove xmlns:tptz="http://www.onvif.org/ver20/ptz/wsdl" '
          'xmlns:tt="http://www.onvif.org/ver10/schema">'
          '<tptz:ProfileToken>${_xmlEscape(token)}</tptz:ProfileToken>'
          '<tptz:Velocity><tt:PanTilt x="${pan / 100}" y="${tilt / 100}"/>'
          '<tt:Zoom x="${zoom / 100}"/></tptz:Velocity>'
          '</tptz:ContinuousMove>',
      'http://www.onvif.org/ver20/ptz/wsdl/ContinuousMove',
    );
  }

  Future<void> ptzStop() async {
    final uri = _ptzUri;
    final token = _profileToken;
    if (uri == null || token == null) return;
    await _checkedPost(
      uri,
      '<tptz:Stop xmlns:tptz="http://www.onvif.org/ver20/ptz/wsdl">'
          '<tptz:ProfileToken>${_xmlEscape(token)}</tptz:ProfileToken>'
          '<tptz:PanTilt>true</tptz:PanTilt><tptz:Zoom>true</tptz:Zoom>'
          '</tptz:Stop>',
      'http://www.onvif.org/ver20/ptz/wsdl/Stop',
    );
  }

  Future<void> focus(int value) async {
    final uri = _imagingUri;
    final source = _videoSourceToken;
    if (uri == null || source == null) {
      throw StateError('ONVIF: фокус не поддерживается');
    }
    await _checkedPost(
      uri,
      '<timg:Move xmlns:timg="http://www.onvif.org/ver20/imaging/wsdl" '
          'xmlns:tt="http://www.onvif.org/ver10/schema">'
          '<timg:VideoSourceToken>${_xmlEscape(source)}</timg:VideoSourceToken>'
          '<timg:Focus><tt:Continuous><tt:Speed>${value / 100}</tt:Speed>'
          '</tt:Continuous></timg:Focus></timg:Move>',
      'http://www.onvif.org/ver20/imaging/wsdl/Move',
    );
  }

  Future<void> focusStop() => focus(0);

  Future<void> _checkedPost(Uri uri, String body, String action) async {
    final response = await _post(uri, body, action);
    if (response.statusCode != 200 ||
        RegExp(r'<(?:[\w.-]+:)?Fault\b').hasMatch(response.body)) {
      throw StateError('ONVIF HTTP ${response.statusCode}');
    }
  }

  Future<http.Response> _post(Uri uri, String body, String action) async {
    final envelope = _envelope(body, security: _securityHeader());
    var response = await _send(uri, envelope, action);
    if (response.statusCode != 401) return response;
    final challenge = response.headers['www-authenticate'] ?? '';
    final authorization = _authorization(challenge, uri);
    if (authorization == null) return response;
    return _send(uri, envelope, action, authorization: authorization);
  }

  Future<http.Response> _send(
    Uri uri,
    String body,
    String action, {
    String? authorization,
  }) async {
    final request = http.Request('POST', uri)
      ..headers['Content-Type'] = 'application/soap+xml; charset=utf-8'
      ..headers['SOAPAction'] = '"$action"'
      ..body = body;
    if (authorization != null) {
      request.headers['Authorization'] = authorization;
    }
    final streamed = await request.send().timeout(_kOnvifTimeout);
    return http.Response.fromStream(streamed).timeout(_kOnvifTimeout);
  }

  String? _authorization(String challenge, Uri uri) {
    if (challenge.toLowerCase().contains('digest')) {
      return _digestAuthorization(challenge, uri);
    }
    if (challenge.toLowerCase().contains('basic')) {
      return 'Basic ${base64Encode(utf8.encode('$user:$password'))}';
    }
    return null;
  }

  String _digestAuthorization(String challenge, Uri uri) {
    final lower = challenge.toLowerCase();
    final start = lower.indexOf('digest') + 6;
    var digest = challenge.substring(start);
    final nextScheme = RegExp(
      r',\s*(?:Basic|Bearer|Negotiate|NTLM)\s+',
      caseSensitive: false,
    ).firstMatch(digest);
    if (nextScheme != null) digest = digest.substring(0, nextScheme.start);
    final params = <String, String>{};
    final pattern = RegExp(r'(\w+)=(?:"([^"]*)"|([^,]+))');
    for (final match in pattern.allMatches(digest)) {
      params[match.group(1)!.toLowerCase()] =
          match.group(2) ?? (match.group(3) ?? '').trim();
    }
    final realm = params['realm'] ?? '';
    final nonce = params['nonce'] ?? '';
    final opaque = params['opaque'];
    final qop = params['qop']
        ?.split(',')
        .map((v) => v.trim())
        .firstWhere((v) => v == 'auth', orElse: () => '');
    final target = uri.path + (uri.hasQuery ? '?${uri.query}' : '');
    final ha1 = md5.convert(utf8.encode('$user:$realm:$password')).toString();
    final ha2 = md5.convert(utf8.encode('POST:$target')).toString();
    final nc = '00000001';
    final cnonce = _randomHex();
    final response = qop == null || qop.isEmpty
        ? md5.convert(utf8.encode('$ha1:$nonce:$ha2')).toString()
        : md5
              .convert(utf8.encode('$ha1:$nonce:$nc:$cnonce:$qop:$ha2'))
              .toString();
    final result = StringBuffer(
      'Digest username="$user", realm="$realm", nonce="$nonce", '
      'uri="$target", response="$response"',
    );
    if (qop != null && qop.isNotEmpty) {
      result.write(', qop=$qop, nc=$nc, cnonce="$cnonce"');
    }
    if (opaque != null && opaque.isNotEmpty) {
      result.write(', opaque="$opaque"');
    }
    return result.toString();
  }

  String _securityHeader() {
    final nonce = List<int>.generate(20, (_) => Random.secure().nextInt(256));
    final created = DateTime.now().toUtc().toIso8601String();
    final digest = sha1.convert([
      ...nonce,
      ...utf8.encode(created),
      ...utf8.encode(password),
    ]);
    return '<wsse:Security xmlns:wsse="http://docs.oasis-open.org/wss/2004/01/'
        'oasis-200401-wss-wssecurity-secext-1.0.xsd" '
        'xmlns:wsu="http://docs.oasis-open.org/wss/2004/01/'
        'oasis-200401-wss-wssecurity-utility-1.0.xsd">'
        '<wsse:UsernameToken><wsse:Username>${_xmlEscape(user)}</wsse:Username>'
        '<wsse:Password Type="http://docs.oasis-open.org/wss/2004/01/'
        'oasis-200401-wss-username-token-profile-1.0#PasswordDigest">'
        '${base64Encode(digest.bytes)}</wsse:Password>'
        '<wsse:Nonce EncodingType="http://docs.oasis-open.org/wss/2004/01/'
        'oasis-200401-wss-soap-message-security-1.0#Base64Binary">'
        '${base64Encode(nonce)}</wsse:Nonce><wsu:Created>$created</wsu:Created>'
        '</wsse:UsernameToken></wsse:Security>';
  }

  String _withCredentials(String value) {
    final uri = Uri.parse(value);
    final encodedUser = Uri.encodeComponent(user);
    final encodedPassword = Uri.encodeComponent(password);
    return uri.replace(userInfo: '$encodedUser:$encodedPassword').toString();
  }

  static String _envelope(String body, {String security = ''}) {
    return '<?xml version="1.0" encoding="utf-8"?>'
        '<s:Envelope xmlns:s="http://www.w3.org/2003/05/soap-envelope">'
        '<s:Header>$security</s:Header><s:Body>$body</s:Body></s:Envelope>';
  }

  static Uri? _serviceUri(String xml, String service) {
    final block = _firstBlock(xml, service);
    final value = block == null ? null : _firstValue(block, 'XAddr');
    if (value == null) return null;
    final uri = Uri.tryParse(value);
    return uri != null && uri.hasScheme && uri.host.isNotEmpty ? uri : null;
  }

  static List<_OnvifProfile> _parseProfiles(String xml) {
    final profiles = <_OnvifProfile>[];
    for (final block in _blocks(xml, 'Profiles')) {
      final token = _attribute(_openingTag(block), 'token');
      if (token == null || token.isEmpty) continue;
      final width = int.tryParse(_firstValue(block, 'Width') ?? '') ?? 0;
      final height = int.tryParse(_firstValue(block, 'Height') ?? '') ?? 0;
      final sourceBlock = _firstBlock(block, 'VideoSourceConfiguration');
      final sourceToken = sourceBlock == null
          ? null
          : _attribute(_openingTag(sourceBlock), 'token');
      profiles.add(_OnvifProfile(token, width * height, sourceToken));
    }
    return profiles;
  }

  static List<String> _blocks(String xml, String tag) {
    return RegExp(
      '<(?:[\\w.-]+:)?$tag\\b[^>]*>.*?</(?:[\\w.-]+:)?$tag\\s*>',
      dotAll: true,
    ).allMatches(xml).map((m) => m.group(0)!).toList();
  }

  static String? _firstBlock(String xml, String tag) {
    final blocks = _blocks(xml, tag);
    return blocks.isEmpty ? null : blocks.first;
  }

  static String _openingTag(String xml) {
    final end = xml.indexOf('>');
    return end < 0 ? xml : xml.substring(0, end + 1);
  }

  static String? _attribute(String xml, String name) {
    final match = RegExp(
      '\\b$name\\s*=\\s*(?:"([^"]*)"|\'([^\']*)\')',
    ).firstMatch(xml);
    final value = match?.group(1) ?? match?.group(2);
    return value == null ? null : _xmlDecode(value);
  }

  static String? _firstValue(String xml, String tag) {
    final block = _firstBlock(xml, tag);
    if (block == null) return null;
    final start = block.indexOf('>') + 1;
    final end = block.lastIndexOf('<');
    if (start <= 0 || end < start) return null;
    return _xmlDecode(block.substring(start, end).trim());
  }

  static String _xmlEscape(String value) {
    return value
        .replaceAll('&', '&amp;')
        .replaceAll('<', '&lt;')
        .replaceAll('>', '&gt;')
        .replaceAll('"', '&quot;')
        .replaceAll("'", '&apos;');
  }

  static String _xmlDecode(String value) {
    return value
        .replaceAll('&lt;', '<')
        .replaceAll('&gt;', '>')
        .replaceAll('&quot;', '"')
        .replaceAll('&apos;', "'")
        .replaceAll('&amp;', '&');
  }

  static String _randomHex() {
    final random = Random.secure();
    return List<int>.generate(
      8,
      (_) => random.nextInt(256),
    ).map((b) => b.toRadixString(16).padLeft(2, '0')).join();
  }
}

class _OnvifProfile {
  final String token;
  final int pixels;
  final String? videoSourceToken;

  const _OnvifProfile(this.token, this.pixels, this.videoSourceToken);
}
