import 'dart:async';

import 'package:flutter/material.dart';
import 'package:media_kit/media_kit.dart';
import 'package:media_kit_video/media_kit_video.dart';

import '../services/camera_store.dart';
import '../services/discovery.dart' as discovery;
import '../services/hikvision.dart';
import 'credentials_dialog.dart';
import 'ptz_panel.dart';

const Duration _kBufferingTimeout = Duration(seconds: 10);
const Duration _kNoFrameTimeout = Duration(seconds: 15);
const int _kMaxRestarts = 5;

class HomePage extends StatefulWidget {
  const HomePage({super.key});

  @override
  State<HomePage> createState() => _HomePageState();
}

class _HomePageState extends State<HomePage> {
  List<String> _cameras = [];
  Map<String, String> _names = {}; // ip -> custom name
  String? _selectedIp;
  HikvisionCamera? _camera;
  String _status = 'Готово';
  bool _scanning = false;

  Player? _player;
  VideoController? _controller;

  StreamSubscription<bool>? _playingSub;
  StreamSubscription<bool>? _bufferingSub;
  StreamSubscription<bool>? _completedSub;
  StreamSubscription<VideoParams>? _videoParamsSub;
  StreamSubscription<String>? _errorSub;

  Timer? _watchdog;
  bool _isPlaying = false;
  bool _isBuffering = false;
  DateTime? _bufferingSince;
  DateTime _openedAt = DateTime.now();
  bool _gotFrame = false;
  int _restartCount = 0;
  bool _reopening = false;
  bool _signalLost = false;

  @override
  void initState() {
    super.initState();
    _loadNames();
    _scan();
  }

  @override
  void dispose() {
    _watchdog?.cancel();
    _playingSub?.cancel();
    _bufferingSub?.cancel();
    _completedSub?.cancel();
    _videoParamsSub?.cancel();
    _errorSub?.cancel();
    _player?.dispose();
    super.dispose();
  }

  Future<void> _loadNames() async {
    final names = await CameraStore.loadNames();
    if (mounted) setState(() => _names = names);
  }

  String _displayName(String ip) {
    final n = _names[ip];
    return (n != null && n.isNotEmpty) ? '$n ($ip)' : ip;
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

  Future<void> _addManualIp() async {
    final ctrl = TextEditingController();
    final ip = await showDialog<String>(
      context: context,
      builder: (ctx) => AlertDialog(
        title: const Text('Подключиться по IP'),
        content: TextField(
          controller: ctrl,
          autofocus: true,
          keyboardType: TextInputType.number,
          decoration: const InputDecoration(hintText: '192.168.1.64'),
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.of(ctx).pop(null),
            child: const Text('Отмена'),
          ),
          FilledButton(
            onPressed: () => Navigator.of(ctx).pop(ctrl.text.trim()),
            child: const Text('OK'),
          ),
        ],
      ),
    );
    if (ip == null || ip.isEmpty) return;
    if (!_cameras.contains(ip)) {
      setState(() => _cameras = [..._cameras, ip]);
    }
    await _onCameraSelected(ip);
  }

  Future<void> _editCameraName() async {
    if (_camera == null) return;
    final ip = _camera!.host;
    final ctrl = TextEditingController(text: _names[ip] ?? '');
    final name = await showDialog<String>(
      context: context,
      builder: (ctx) => AlertDialog(
        title: Text('Имя для камеры $ip'),
        content: TextField(
          controller: ctrl,
          autofocus: true,
          decoration: const InputDecoration(hintText: 'Например: Вход, Парковка…'),
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.of(ctx).pop(null),
            child: const Text('Отмена'),
          ),
          FilledButton(
            onPressed: () => Navigator.of(ctx).pop(ctrl.text.trim()),
            child: const Text('Сохранить'),
          ),
        ],
      ),
    );
    if (name == null) return;
    await CameraStore.setName(ip, name);
    await _loadNames();
    if (mounted) {
      setState(() => _status = name.isEmpty ? 'Имя сброшено' : 'Имя сохранено: $name');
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

    _isPlaying = false;
    _isBuffering = false;
    _bufferingSince = null;
    _gotFrame = false;
    _restartCount = 0;
    _reopening = false;

    _playingSub = player.stream.playing.listen((b) {
      _isPlaying = b;
      if (b && mounted && _signalLost) setState(() => _signalLost = false);
    });
    _bufferingSub = player.stream.buffering.listen((b) {
      _isBuffering = b;
      _bufferingSince = b ? DateTime.now() : null;
    });
    _completedSub = player.stream.completed.listen((c) {
      if (c) _reopen();
    });
    // First decoded frame / video params -> signal is present.
    _videoParamsSub = player.stream.videoParams.listen((_) {
      _gotFrame = true;
      _restartCount = 0;
      if (mounted && _signalLost) setState(() => _signalLost = false);
    });
    _errorSub = player.stream.error.listen((_) {
      if (mounted) setState(() => _signalLost = true);
      _reopen();
    });

    _openedAt = DateTime.now();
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

    _startWatchdog();
  }

  void _startWatchdog() {
    _watchdog?.cancel();
    _watchdog = Timer.periodic(const Duration(seconds: 1), (_) {
      if (!mounted || _player == null) return;
      final now = DateTime.now();

      // Healthy: playing and not buffering -> frames are flowing.
      if (_isPlaying && !_isBuffering) {
        _restartCount = 0;
        if (_signalLost) setState(() => _signalLost = false);
        return;
      }

      // No frame at all since open -> the stream never started; retry.
      if (!_gotFrame && now.difference(_openedAt) >= _kNoFrameTimeout) {
        if (mounted) setState(() => _signalLost = true);
        _reopen();
        return;
      }

      // Stuck buffering -> network stall; retry.
      if (_isBuffering &&
          _bufferingSince != null &&
          now.difference(_bufferingSince!) >= _kBufferingTimeout) {
        if (mounted) setState(() => _signalLost = true);
        _reopen();
      }
    });
  }

  Future<void> _reopen() async {
    if (_reopening || _player == null || _camera == null) return;
    if (_restartCount >= _kMaxRestarts) {
      if (mounted) {
        setState(() {
          _signalLost = true;
          _status = 'Поток не восстановлен';
        });
      }
      return;
    }
    _reopening = true;
    _restartCount += 1;
    if (mounted) setState(() => _status = 'Перезапуск потока…');
    try {
      _openedAt = DateTime.now();
      _gotFrame = false;
      _isBuffering = false;
      _bufferingSince = null;
      await _player!.open(Media(_camera!.rtspUrl()));
    } catch (_) {
      // ignore; watchdog will retry
    } finally {
      _reopening = false;
    }
  }

  Future<void> _teardownPlayer() async {
    _watchdog?.cancel();
    _watchdog = null;
    await _playingSub?.cancel();
    _playingSub = null;
    await _bufferingSub?.cancel();
    _bufferingSub = null;
    await _completedSub?.cancel();
    _completedSub = null;
    await _videoParamsSub?.cancel();
    _videoParamsSub = null;
    await _errorSub?.cancel();
    _errorSub = null;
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
                  flex: 2,
                  child: DropdownButton<String>(
                    isExpanded: true,
                    hint: const Text('Выберите камеру'),
                    value: _selectedIp,
                    items: [
                      for (final ip in _cameras)
                        DropdownMenuItem(
                          value: ip,
                          child: Text(_displayName(ip),
                              overflow: TextOverflow.ellipsis),
                        ),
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
                  tooltip: 'Обновить',
                ),
                IconButton(
                  onPressed: _scanning ? null : _addManualIp,
                  icon: const Icon(Icons.add),
                  tooltip: 'Подключиться по IP вручную',
                ),
                const SizedBox(width: 8),
                Expanded(
                  flex: 3,
                  child: Text(_status, overflow: TextOverflow.ellipsis),
                ),
              ],
            ),
          ),
          if (_camera != null)
            Padding(
              padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 4),
              child: Row(
                children: [
                  const Icon(Icons.videocam, size: 18),
                  const SizedBox(width: 6),
                  Expanded(
                    child: Text(
                      _displayName(_camera!.host),
                      overflow: TextOverflow.ellipsis,
                    ),
                  ),
                  IconButton(
                    icon: const Icon(Icons.edit, size: 20),
                    tooltip: 'Задать имя камеры',
                    onPressed: _editCameraName,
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
