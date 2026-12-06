import 'dart:async';

import 'package:flutter/material.dart';
import 'package:media_kit/media_kit.dart';
import 'package:media_kit_video/media_kit_video.dart';

import '../services/camera_store.dart';
import '../services/discovery.dart' as discovery;
import '../services/hikvision.dart';
import 'camera_ip_dialog.dart';
import 'credentials_dialog.dart';
import 'ptz_panel.dart';

// Watchdog guards ONLY the initial connection: if no first frame arrives within
// _kNoFrameTimeout of opening, the stream is reopened (up to _kMaxRestarts).
// Once the first frame is decoded the watchdog stands down — we never restart a
// stream that is already producing video (that was the restart-loop bug).
const Duration _kSignalLostAfter = Duration(seconds: 3);
const Duration _kNoFrameTimeout = Duration(seconds: 15);
const int _kMaxRestarts = 5;

class HomePage extends StatefulWidget {
  final Future<List<String>> Function() scan;

  const HomePage({super.key, this.scan = discovery.scan});

  @override
  State<HomePage> createState() => _HomePageState();
}

class _HomePageState extends State<HomePage> {
  List<String> _cameras = [];
  Map<String, String> _names = {}; // ip -> custom name
  HikvisionCamera? _camera;
  String _status = 'Готово';
  bool _scanning = false;
  bool _connecting = false;

  Player? _player;
  VideoController? _controller;

  StreamSubscription<bool>? _completedSub;
  StreamSubscription<VideoParams>? _videoParamsSub;
  StreamSubscription<String>? _errorSub;

  Timer? _watchdog;
  DateTime _openedAt = DateTime.now();
  bool _gotFirstFrame = false;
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

  int _ipSort(String a, String b) {
    final pa = a.split('.').map(int.tryParse).toList();
    final pb = b.split('.').map(int.tryParse).toList();
    for (int i = 0; i < 4; i++) {
      final x = (pa.length > i ? pa[i] : 0) ?? 0;
      final y = (pb.length > i ? pb[i] : 0) ?? 0;
      final c = x.compareTo(y);
      if (c != 0) return c;
    }
    return 0;
  }

  Future<void> _scan() async {
    final previousCamera = _camera;
    setState(() {
      _scanning = true;
      _status = 'Поиск камер...';
    });
    final cams = await widget.scan();
    if (!mounted) return;
    setState(() {
      _cameras = cams;
      _scanning = false;
      if (_camera == previousCamera) {
        _status = cams.isEmpty
            ? 'Поиск не нашёл камер'
            : 'Найдено камер: ${cams.length}';
      }
    });
  }

  Future<void> _scanSubnetDialog() async {
    final ctrl = TextEditingController();
    final input = await showDialog<String>(
      context: context,
      builder: (ctx) => AlertDialog(
        title: const Text('Сканировать подсеть'),
        content: TextField(
          controller: ctrl,
          autofocus: true,
          keyboardType: TextInputType.number,
          decoration: const InputDecoration(
            hintText: '10.8.0.1  или  10.8.0.0/24',
          ),
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.of(ctx).pop(null),
            child: const Text('Отмена'),
          ),
          FilledButton(
            onPressed: () => Navigator.of(ctx).pop(ctrl.text.trim()),
            child: const Text('Сканировать'),
          ),
        ],
      ),
    );
    if (!mounted || input == null || input.isEmpty) return;
    if (discovery.prefixOf(input) == null) {
      setState(() => _status = 'Неверный формат IP/подсети');
      return;
    }
    final previousCamera = _camera;
    setState(() {
      _scanning = true;
      _status = 'Сканирование подсети...';
    });
    final found = await discovery.scanSubnet(input);
    if (!mounted) return;
    final pfx = discovery.prefixOf(input);
    if (pfx != null) await CameraStore.addSubnet(pfx);
    if (!mounted) return;
    final merged = <String>{..._cameras, ...found}.toList()..sort(_ipSort);
    setState(() {
      _cameras = merged;
      _scanning = false;
      if (_camera == previousCamera) {
        _status = found.isEmpty
            ? 'В подсети камеры не найдены (подсеть сохранена)'
            : 'В подсети найдено: ${found.length} (сохранено)';
      }
    });
  }

  /// Deep scan of the whole 192.168.0.0/16 range — finds cameras on remote
  /// LANs behind a full-tunnel VPN (where the remote subnet isn't auto-
  /// detected). The /24 of every found camera is persisted so later refreshes
  /// re-scan only those subnets (fast) instead of the whole /16.
  Future<void> _deepScan() async {
    final previousCamera = _camera;
    setState(() {
      _scanning = true;
      _status = 'Глубокий поиск 192.168.0.0/16…';
    });
    final found = await discovery.scanDeepVpn();
    if (!mounted) return;
    for (final ip in found) {
      final pfx = discovery.prefixOf(ip);
      if (pfx != null) await CameraStore.addSubnet(pfx);
    }
    if (!mounted) return;
    final merged = <String>{..._cameras, ...found}.toList()..sort(_ipSort);
    setState(() {
      _cameras = merged;
      _scanning = false;
      if (_camera == previousCamera) {
        _status = found.isEmpty
            ? 'Камеры не найдены'
            : 'Найдено камер: ${merged.length}';
      }
    });
  }

  Future<void> _pickCamera() async {
    final manualIps = await CameraStore.loadManualIps();
    if (!mounted) return;
    final cameras = {..._cameras, ...manualIps}.toList()..sort(_ipSort);
    final ip = await showDialog<String>(
      context: context,
      builder: (ctx) => _CameraPickerDialog(
        cameras: cameras,
        names: _names,
        selectedIp: _camera?.host,
      ),
    );
    if (mounted && ip != null) await _onCameraSelected(ip);
  }

  Future<void> _enterCameraIp() async {
    final ip = await showDialog<String>(
      context: context,
      builder: (_) => const CameraIpDialog(),
    );
    if (mounted && ip != null) await _onCameraSelected(ip, rememberIp: true);
  }

  Future<void> _onCameraSelected(String ip, {bool rememberIp = false}) async {
    if (_connecting) return;
    setState(() => _connecting = true);
    try {
      final cached = await CameraStore.get(ip);
      if (!mounted) return;
      final cam = cached != null
          ? HikvisionCamera(ip, cached.user, cached.password)
          : await showDialog<HikvisionCamera>(
              context: context,
              builder: (_) => CredentialsDialog(ip: ip),
            );
      if (!mounted) return;
      if (cam == null) {
        setState(() => _status = 'Отменено');
        return;
      }
      if (cached != null && !await cam.checkAuth()) {
        if (mounted) {
          setState(() => _status = cam.authError ?? 'Ошибка авторизации');
        }
        return;
      }
      if (rememberIp) await CameraStore.rememberManualIp(ip);
      if (mounted) await _setCamera(cam);
    } finally {
      if (mounted) setState(() => _connecting = false);
    }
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
          decoration: const InputDecoration(
            hintText: 'Например: Вход, Парковка…',
          ),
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
      setState(
        () => _status = name.isEmpty ? 'Имя сброшено' : 'Имя сохранено: $name',
      );
    }
  }

  Future<void> _setCamera(HikvisionCamera cam) async {
    await _teardownPlayer();
    final player = Player();
    final controller = VideoController(player);
    // Low-latency RTSP tuning + stability fixes for Hikvision substreams:
    //  - hwdec=no : the on-device HW H.264 decoder thrashes (release/reopen
    //    every frame -> "Could not open codec.") on some Hikvision substreams;
    //    software decode is stable and cheap at substream resolution.
    //  - audio=no : PTZ viewer doesn't need audio; avoids audio-codec errors.
    try {
      final p = player.platform;
      if (p is NativePlayer) {
        await p.setProperty('profile', 'low-latency');
        await p.setProperty('cache', 'no');
        await p.setProperty('rtsp-transport', 'tcp');
        await p.setProperty('hwdec', 'no');
        await p.setProperty('audio', 'no');
      }
    } catch (e) {
      debugPrint('[cam] tuning setProperty error: $e');
    }

    _openedAt = DateTime.now();
    _gotFirstFrame = false;
    _restartCount = 0;
    _reopening = false;

    _completedSub = player.stream.completed.listen((c) {
      // Stream ended (e.g. RTSP connection dropped) -> reconnect.
      if (c) {
        debugPrint('[cam] completed -> reopen');
        _reopen();
      }
    });
    // videoParams fires when the first frame is decoded (and on resize). We use
    // it as the "signal present" marker and stand the watchdog down.
    _videoParamsSub = player.stream.videoParams.listen((_) {
      if (!_gotFirstFrame) {
        _gotFirstFrame = true;
        _restartCount = 0; // successful connect forgives restart budget
        debugPrint('[cam] first frame received');
      }
      if (mounted && _signalLost) setState(() => _signalLost = false);
    });
    // Do NOT restart on stream errors. libmpv emits transient/non-fatal errors
    // (e.g. "Cannot seek in this stream.") during normal live-RTSP playback;
    // restarting on them caused an infinite restart loop. Recovery is handled
    // by the watchdog (no first frame) and the completed listener (drop).
    _errorSub = player.stream.error.listen((e) {
      debugPrint('[cam] stream error (non-fatal): $e');
    });

    debugPrint('[cam] opening rtsp: ${cam.rtspUrl()}');
    await player.open(Media(cam.rtspUrl()));
    if (!mounted) {
      await player.dispose();
      return;
    }

    setState(() {
      _camera = cam;
      _player = player;
      _controller = controller;
      _signalLost = false;
      _status = 'Камера ${cam.host} подключена (${cam.protocol})';
    });

    _startWatchdog();
  }

  void _startWatchdog() {
    _watchdog?.cancel();
    _watchdog = Timer.periodic(const Duration(seconds: 1), (_) {
      if (!mounted || _player == null) return;
      // Once we've had a first frame, the stream is healthy — do nothing.
      if (_gotFirstFrame) return;
      final since = DateTime.now().difference(_openedAt);
      if (since >= _kNoFrameTimeout) {
        debugPrint('[cam] no first frame after ${since.inSeconds}s -> reopen');
        if (mounted) setState(() => _signalLost = true);
        _reopen();
      } else if (since >= _kSignalLostAfter && !_signalLost) {
        if (mounted) setState(() => _signalLost = true);
      }
    });
  }

  Future<void> _reopen() async {
    if (_reopening || _player == null || _camera == null) return;
    if (_restartCount >= _kMaxRestarts) {
      debugPrint('[cam] max restarts reached, giving up');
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
    _openedAt = DateTime.now();
    _gotFirstFrame = false;
    debugPrint('[cam] reopen #$_restartCount');
    if (mounted) setState(() => _status = 'Перезапуск потока…');
    try {
      if (mounted) setState(() => _signalLost = true);
      await _player!.open(Media(_camera!.rtspUrl()));
    } catch (e) {
      debugPrint('[cam] reopen error: $e');
    } finally {
      _reopening = false;
    }
  }

  Future<void> _teardownPlayer() async {
    _watchdog?.cancel();
    _watchdog = null;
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
      appBar: AppBar(
        title: const Text('PTZ Viewer'),
        actions: [
          TextButton.icon(
            onPressed: _connecting ? null : _enterCameraIp,
            icon: const Icon(Icons.videocam_outlined),
            label: const Text('Ввести IP'),
          ),
        ],
      ),
      body: SafeArea(
        top: false,
        bottom: true,
        child: Column(
          children: [
            Padding(
              padding: const EdgeInsets.all(8),
              child: Row(
                children: [
                  Expanded(
                    flex: 2,
                    child: InkWell(
                      onTap: _scanning || _connecting ? null : _pickCamera,
                      child: InputDecorator(
                        decoration: const InputDecoration(
                          isDense: true,
                          contentPadding: EdgeInsets.symmetric(
                            horizontal: 12,
                            vertical: 10,
                          ),
                          border: OutlineInputBorder(),
                        ),
                        child: Row(
                          children: [
                            Expanded(
                              child: Text(
                                (() {
                                  final sel = _camera?.host;
                                  return sel == null
                                      ? 'Выберите камеру'
                                      : _displayName(sel);
                                })(),
                                overflow: TextOverflow.ellipsis,
                              ),
                            ),
                            const Icon(Icons.arrow_drop_down),
                          ],
                        ),
                      ),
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
                    tooltip: 'Обновить (авто-поиск)',
                  ),
                  IconButton(
                    onPressed: _scanning ? null : _scanSubnetDialog,
                    icon: const Icon(Icons.add),
                    tooltip: 'Сканировать подсеть (VPN)',
                  ),
                  IconButton(
                    onPressed: _scanning ? null : _deepScan,
                    icon: const Icon(Icons.radar),
                    tooltip: 'Глубокий поиск 192.168.0.0/16 (VPN)',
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
                          Video(
                            controller: _controller!,
                            controls: NoVideoControls,
                          ),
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
      ),
    );
  }
}

/// Full-screen camera picker with a search field. Used instead of a dropdown so
/// the full IP address (and custom name) of every camera is visible even when
/// there are dozens of results from a deep VPN scan.
class _CameraPickerDialog extends StatefulWidget {
  final List<String> cameras;
  final Map<String, String> names;
  final String? selectedIp;

  const _CameraPickerDialog({
    required this.cameras,
    required this.names,
    this.selectedIp,
  });

  @override
  State<_CameraPickerDialog> createState() => _CameraPickerDialogState();
}

class _CameraPickerDialogState extends State<_CameraPickerDialog> {
  final TextEditingController _ctrl = TextEditingController();
  String _query = '';

  @override
  void dispose() {
    _ctrl.dispose();
    super.dispose();
  }

  String _label(String ip) {
    final n = widget.names[ip];
    return (n != null && n.isNotEmpty) ? '$n ($ip)' : ip;
  }

  @override
  Widget build(BuildContext context) {
    final q = _query.toLowerCase();
    final list = widget.cameras.where((ip) {
      if (q.isEmpty) return true;
      return ip.contains(q) || _label(ip).toLowerCase().contains(q);
    }).toList();
    return Dialog(
      insetPadding: const EdgeInsets.symmetric(horizontal: 8, vertical: 24),
      child: SizedBox(
        height: MediaQuery.of(context).size.height - 48,
        child: Column(
          children: [
            Padding(
              padding: const EdgeInsets.fromLTRB(16, 12, 8, 4),
              child: Row(
                children: [
                  const Text(
                    'Выберите камеру',
                    style: TextStyle(fontSize: 18, fontWeight: FontWeight.w600),
                  ),
                  const Spacer(),
                  IconButton(
                    icon: const Icon(Icons.close),
                    onPressed: () => Navigator.of(context).pop(null),
                  ),
                ],
              ),
            ),
            Padding(
              padding: const EdgeInsets.symmetric(horizontal: 12),
              child: TextField(
                controller: _ctrl,
                onChanged: (v) => setState(() => _query = v),
                decoration: const InputDecoration(
                  prefixIcon: Icon(Icons.search),
                  hintText: 'Поиск по IP или имени',
                  isDense: true,
                  border: OutlineInputBorder(),
                ),
              ),
            ),
            const SizedBox(height: 8),
            Expanded(
              child: list.isEmpty
                  ? const Center(child: Text('Ничего не найдено'))
                  : ListView.builder(
                      itemCount: list.length,
                      itemBuilder: (ctx, i) {
                        final ip = list[i];
                        final selected = ip == widget.selectedIp;
                        return ListTile(
                          leading: Icon(
                            selected
                                ? Icons.radio_button_checked
                                : Icons.radio_button_unchecked,
                            color: selected
                                ? Theme.of(context).colorScheme.primary
                                : null,
                          ),
                          title: Text(_label(ip)),
                          subtitle: Text(
                            ip,
                            style: const TextStyle(fontSize: 12),
                          ),
                          onTap: () => Navigator.of(context).pop(ip),
                        );
                      },
                    ),
            ),
            Padding(
              padding: const EdgeInsets.all(8),
              child: Text(
                'Всего: ${widget.cameras.length}',
                style: const TextStyle(color: Colors.grey, fontSize: 12),
              ),
            ),
          ],
        ),
      ),
    );
  }
}
