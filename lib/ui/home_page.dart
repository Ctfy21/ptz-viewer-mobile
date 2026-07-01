import 'dart:async';

import 'package:flutter/material.dart';
import 'package:media_kit/media_kit.dart';
import 'package:media_kit_video/media_kit_video.dart';

import '../services/camera_store.dart';
import '../services/discovery.dart' as discovery;
import '../services/hikvision.dart';
import 'credentials_dialog.dart';
import 'ptz_panel.dart';

class HomePage extends StatefulWidget {
  const HomePage({super.key});

  @override
  State<HomePage> createState() => _HomePageState();
}

class _HomePageState extends State<HomePage> {
  List<String> _cameras = [];
  String? _selectedIp;
  HikvisionCamera? _camera;
  String _status = 'Готово';
  bool _scanning = false;

  Player? _player;
  VideoController? _controller;
  StreamSubscription<String>? _errorSub;
  StreamSubscription<bool>? _playingSub;
  bool _signalLost = false;

  @override
  void initState() {
    super.initState();
    _scan();
  }

  @override
  void dispose() {
    _errorSub?.cancel();
    _playingSub?.cancel();
    _player?.dispose();
    super.dispose();
  }

  Future<void> _scan() async {
    setState(() {
      _scanning = true;
      _status = 'Поиск камер...';
    });
    final cams = await discovery.scan();
    if (!mounted) return;
    setState(() {
      _cameras = cams;
      _scanning = false;
      if (cams.isEmpty) {
        _status = 'Камеры не найдены';
      } else {
        _status = 'Найдено камер: ${cams.length}';
        if (_selectedIp != null && !cams.contains(_selectedIp)) {
          _selectedIp = null;
        }
      }
    });
  }

  Future<void> _onCameraSelected(String? ip) async {
    if (ip == null) return;
    setState(() => _selectedIp = ip);
    final cached = await CameraStore.get(ip);
    if (!mounted) return;
    if (cached != null) {
      // Trust cached credentials (matches desktop behavior).
      _setCamera(HikvisionCamera(ip, cached.user, cached.password));
    } else {
      final cam = await showDialog<HikvisionCamera>(
        context: context,
        builder: (ctx) => CredentialsDialog(ip: ip),
      );
      if (!mounted) return;
      if (cam != null) {
        _setCamera(cam);
      } else {
        setState(() => _status = 'Отменено');
      }
    }
  }

  Future<void> _setCamera(HikvisionCamera cam) async {
    await _teardownPlayer();
    final player = Player();
    final controller = VideoController(player);
    // Best-effort low-latency tuning for RTSP over TCP.
    try {
      final p = player.platform;
      if (p is NativePlayer) {
        await p.setProperty('profile', 'low-latency');
        await p.setProperty('cache', 'no');
        await p.setProperty('rtsp-transport', 'tcp');
      }
    } catch (_) {
      // Unknown options are harmless; playback still works.
    }
    _errorSub = player.stream.error.listen((_) {
      if (mounted) setState(() => _signalLost = true);
    });
    _playingSub = player.stream.playing.listen((playing) {
      if (!mounted) return;
      setState(() => _signalLost = !playing);
    });
    await player.open(Media(cam.rtspUrl()));
    if (!mounted) {
      await player.dispose();
      return;
    }
    setState(() {
      _camera = cam;
      _player = player;
      _controller = controller;
      _signalLost = true;
      _status = 'Камера ${cam.host} подключена';
    });
  }

  Future<void> _teardownPlayer() async {
    await _errorSub?.cancel();
    _errorSub = null;
    await _playingSub?.cancel();
    _playingSub = null;
    final p = _player;
    _player = null;
    _controller = null;
    await p?.dispose();
  }

  @override
  Widget build(BuildContext context) {
    return Scaffold(
      appBar: AppBar(title: const Text('PTZ Viewer')),
      body: Column(
        children: [
          Padding(
            padding: const EdgeInsets.all(8),
            child: Row(
              children: [
                Expanded(
                  flex: 3,
                  child: DropdownButton<String>(
                    isExpanded: true,
                    hint: const Text('Выберите камеру'),
                    value: _selectedIp,
                    items: [
                      for (final ip in _cameras)
                        DropdownMenuItem(value: ip, child: Text(ip)),
                    ],
                    onChanged: _scanning ? null : _onCameraSelected,
                  ),
                ),
                IconButton(
                  onPressed: _scanning ? null : _scan,
                  icon: _scanning
                      ? const SizedBox(
                          width: 18,
                          height: 18,
                          child: CircularProgressIndicator(strokeWidth: 2),
                        )
                      : const Icon(Icons.refresh),
                ),
                const SizedBox(width: 8),
                Expanded(
                  flex: 4,
                  child: Text(_status, overflow: TextOverflow.ellipsis),
                ),
              ],
            ),
          ),
          Expanded(
            child: Container(
              color: Colors.black,
              alignment: Alignment.center,
              child: _controller == null
                  ? const Text(
                      'Нет видео',
                      style: TextStyle(color: Colors.white54),
                    )
                  : Stack(
                      fit: StackFit.expand,
                      children: [
                        Video(controller: _controller!),
                        if (_signalLost)
                          const Positioned(
                            left: 8,
                            top: 8,
                            child: Text(
                              'Нет сигнала',
                              style: TextStyle(
                                color: Colors.redAccent,
                                backgroundColor: Colors.black54,
                              ),
                            ),
                          ),
                      ],
                    ),
            ),
          ),
          PtzPanel(
            camera: _camera,
            onStatus: (s) => setState(() => _status = s),
          ),
        ],
      ),
    );
  }
}
