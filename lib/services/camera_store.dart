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
const String _kNamePrefix = 'camname_';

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

  static Future<Map<String, String>> loadNames() async {
    final prefs = await SharedPreferences.getInstance();
    final out = <String, String>{};
    for (final key in prefs.getKeys()) {
      if (!key.startsWith(_kNamePrefix)) continue;
      final ip = key.substring(_kNamePrefix.length);
      final name = prefs.getString(key) ?? '';
      if (name.isNotEmpty) out[ip] = name;
    }
    return out;
  }

  static Future<String?> getName(String ip) async {
    final prefs = await SharedPreferences.getInstance();
    final v = prefs.getString('$_kNamePrefix$ip');
    return (v != null && v.isNotEmpty) ? v : null;
  }

  static Future<void> setName(String ip, String name) async {
    final prefs = await SharedPreferences.getInstance();
    if (name.isEmpty) {
      await prefs.remove('$_kNamePrefix$ip');
    } else {
      await prefs.setString('$_kNamePrefix$ip', name);
    }
  }
}
