import 'dart:convert';
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:ptz_viewer_mobile/services/hikvision.dart';
import 'package:ptz_viewer_mobile/services/onvif.dart';

void main() {
  late HttpServer server;
  late String host;
  late List<String> requestBodies;

  setUp(() async {
    requestBodies = [];
    server = await HttpServer.bind(InternetAddress.loopbackIPv4, 0);
    host = '127.0.0.1:${server.port}';
    server.listen((request) async {
      final body = await utf8.decoder.bind(request).join();
      requestBodies.add('${request.method} ${request.uri.path}\n$body');
      final response = request.response;
      response.headers.contentType = ContentType(
        'application',
        'soap+xml',
        charset: 'utf-8',
      );

      if (request.uri.path == '/ISAPI/System/deviceInfo') {
        response.statusCode = HttpStatus.ok;
        response.headers.contentType = ContentType.html;
        response.write('<html><title>Welcome</title></html>');
      } else if (request.uri.path == '/onvif/device_service') {
        response.write(
          '<s:Envelope xmlns:s="http://www.w3.org/2003/05/soap-envelope" '
          'xmlns:tt="http://www.onvif.org/ver10/schema"><s:Body>'
          '<tds:GetCapabilitiesResponse '
          'xmlns:tds="http://www.onvif.org/ver10/device/wsdl">'
          '<tds:Capabilities>'
          '${_service('Media', host, 'media')}'
          '${_service('PTZ', host, 'ptz')}'
          '${_service('Imaging', host, 'imaging')}'
          '</tds:Capabilities></tds:GetCapabilitiesResponse>'
          '</s:Body></s:Envelope>',
        );
      } else if (request.uri.path == '/onvif/media') {
        final authorization = request.headers.value('Authorization');
        if (authorization == null) {
          response.statusCode = HttpStatus.unauthorized;
          response.headers.add(
            'WWW-Authenticate',
            'Digest qop="auth", realm="gSOAP Web Service", nonce="abc123"',
          );
          response.headers.add(
            'WWW-Authenticate',
            'Basic realm="gSOAP Web Service"',
          );
        } else if (!authorization.startsWith('Digest ') ||
            !authorization.contains('realm="gSOAP Web Service"') ||
            !authorization.contains('uri="/onvif/media"')) {
          response.statusCode = HttpStatus.forbidden;
        } else if (body.contains('GetProfiles')) {
          response.write(
            '<s:Envelope xmlns:s="http://www.w3.org/2003/05/soap-envelope" '
            'xmlns:trt="http://www.onvif.org/ver10/media/wsdl" '
            'xmlns:tt="http://www.onvif.org/ver10/schema"><s:Body>'
            '<trt:GetProfilesResponse>'
            '${_profile('main', 1920, 1080)}'
            '${_profile('sub', 640, 360)}'
            '</trt:GetProfilesResponse></s:Body></s:Envelope>',
          );
        } else if (body.contains('GetStreamUri') &&
            body.contains('<trt:ProfileToken>sub</trt:ProfileToken>')) {
          response.write(
            '<s:Envelope xmlns:s="http://www.w3.org/2003/05/soap-envelope" '
            'xmlns:trt="http://www.onvif.org/ver10/media/wsdl" '
            'xmlns:tt="http://www.onvif.org/ver10/schema"><s:Body>'
            '<trt:GetStreamUriResponse><trt:MediaUri><tt:Uri>'
            'rtsp://127.0.0.1:8554/sub?token=a&amp;b'
            '</tt:Uri></trt:MediaUri></trt:GetStreamUriResponse>'
            '</s:Body></s:Envelope>',
          );
        } else {
          response.statusCode = HttpStatus.badRequest;
        }
      } else if (request.uri.path == '/onvif/ptz' ||
          request.uri.path == '/onvif/imaging') {
        response.write(
          '<s:Envelope xmlns:s="http://www.w3.org/2003/05/soap-envelope"/>',
        );
      } else {
        response.statusCode = HttpStatus.notFound;
      }
      await response.close();
    });
  });

  tearDown(() => server.close(force: true));

  test('falls back to ONVIF, selects substream and controls PTZ', () async {
    expect(await OnvifCamera.probe(host), isTrue);

    final camera = HikvisionCamera(host, 'admin', 'p@ss');
    expect(await camera.checkAuth(), isTrue, reason: camera.authError);
    expect(camera.protocol, 'ONVIF');
    expect(
      camera.rtspUrl(),
      'rtsp://admin:p%40ss@127.0.0.1:8554/sub?token=a&b',
    );

    await camera.ptzContinuous(40, -40, 20);
    await camera.ptzStop();
    await camera.focus(40);
    await camera.focusStop();

    final ptz = requestBodies.lastWhere(
      (entry) =>
          entry.startsWith('POST /onvif/ptz') &&
          entry.contains('ContinuousMove'),
    );
    expect(ptz, contains('<tt:PanTilt x="0.4" y="-0.4"/>'));
    expect(ptz, contains('<tt:Zoom x="0.2"/>'));
    expect(
      requestBodies.any(
        (entry) =>
            entry.startsWith('POST /onvif/ptz') &&
            entry.contains('<tptz:PanTilt>true</tptz:PanTilt>'),
      ),
      isTrue,
    );
    expect(
      requestBodies.where((entry) => entry.startsWith('POST /onvif/imaging')),
      hasLength(2),
    );
  });
}

String _service(String name, String host, String path) {
  return '<tt:$name><tt:XAddr>http://$host/onvif/$path</tt:XAddr></tt:$name>';
}

String _profile(String token, int width, int height) {
  return '<trt:Profiles token="$token">'
      '<trt:VideoSourceConfiguration token="video1">'
      '<tt:Name>video1</tt:Name></trt:VideoSourceConfiguration>'
      '<trt:VideoEncoderConfiguration><tt:Resolution>'
      '<tt:Width>$width</tt:Width><tt:Height>$height</tt:Height>'
      '</tt:Resolution></trt:VideoEncoderConfiguration></trt:Profiles>';
}
