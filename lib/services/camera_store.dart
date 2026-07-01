import 'dart:async';
import 'dart:convert';
import 'package:shared_preferences/shared_preferences.dart';

class Credentials {
  final String user;
  final String password;
  const Credentials(this.user, this.password);

  Map<String, String> toJson() => {'user': user, 'password': password};

  factory Credentials.fromJson(Map<String, dynamic> json) =>
      Credentials(json['user'] as String, json['password'] as String);
}

const String _kPrefix = 'cam_';

class CameraStore {
  static Future<Map<String, Credentials>> loadAll() async {
    final prefs = await SharedPreferences.getInstance();
    final out = <String, Credentials>{};
    for (final key in prefs.getKeys()) {
      if (!key.startsWith(_kPrefix)) continue;
      final ip = key.substring(_kPrefix.length);
      out[ip] = Credentials.fromJson(
          jsonDecode(prefs.getString(key)!) as Map<String, dynamic>);
    }
    return out;
  }

  static Future<Credentials?> get(String ip) async => (await loadAll())[ip];

  static Future<void> save(String ip, String user, String password) async {
    final prefs = await SharedPreferences.getInstance();
    await prefs.setString(
        '$_kPrefix$ip', jsonEncode(Credentials(user, password).toJson()));
  }
}
