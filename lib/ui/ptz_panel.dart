import 'package:flutter/material.dart';
import '../services/hikvision.dart';

// Mirrors desktop main.py constants.
const int _kPanTiltSpeed = 40;
const int _kZoomSpeed = 20;
const int _kFocusSpeed = 40;

class _Vec {
  final int pan;
  final int tilt;
  const _Vec(this.pan, this.tilt);
}

// direction id -> (pan, tilt). pan+ = right, tilt+ = up.
const Map<String, _Vec> _kDirections = {
  'nw': _Vec(-_kPanTiltSpeed, _kPanTiltSpeed),
  'n': _Vec(0, _kPanTiltSpeed),
  'ne': _Vec(_kPanTiltSpeed, _kPanTiltSpeed),
  'w': _Vec(-_kPanTiltSpeed, 0),
  'e': _Vec(_kPanTiltSpeed, 0),
  'sw': _Vec(-_kPanTiltSpeed, -_kPanTiltSpeed),
  's': _Vec(0, -_kPanTiltSpeed),
  'se': _Vec(_kPanTiltSpeed, -_kPanTiltSpeed),
};

const Map<String, String> _kArrow = {
  'nw': '↖', 'n': '↑', 'ne': '↗',
  'w': '←', 'e': '→',
  'sw': '↙', 's': '↓', 'se': '↘',
};

// 3x3 grid, row-major; null = center stop button.
const List<String?> _kGrid = [
  'nw', 'n', 'ne',
  'w', null, 'e',
  'sw', 's', 'se',
];

class PtzPanel extends StatefulWidget {
  final HikvisionCamera? camera;
  final ValueChanged<String>? onStatus;

  const PtzPanel({super.key, this.camera, this.onStatus});

  @override
  State<PtzPanel> createState() => _PtzPanelState();
}

class _PtzPanelState extends State<PtzPanel> {
  bool get _enabled => widget.camera != null;

  Future<void> _safe(Future<void> Function() fn) async {
    if (!_enabled) return;
    try {
      await fn();
    } catch (e) {
      widget.onStatus?.call('Ошибка PTZ: $e');
    }
  }

  void _startDirection(String id) {
    final v = _kDirections[id]!;
    _safe(() => widget.camera!.ptzContinuous(v.pan, v.tilt, 0));
  }

  void _stopPtz() => _safe(() => widget.camera!.ptzStop());

  void _startZoom(int z) => _safe(() => widget.camera!.ptzContinuous(0, 0, z));

  void _startFocus(int f) => _safe(() => widget.camera!.focus(f));

  void _stopFocus() => _safe(() => widget.camera!.focusStop());

  Widget _holdButton({
    required String label,
    required VoidCallback onStart,
    required VoidCallback onStop,
    double fontSize = 20,
  }) {
    final scheme = Theme.of(context).colorScheme;
    return GestureDetector(
      onTapDown: (_) => onStart(),
      onTapUp: (_) => onStop(),
      onTapCancel: onStop,
      child: Container(
        width: 58,
        height: 58,
        alignment: Alignment.center,
        decoration: BoxDecoration(
          color: _enabled
              ? scheme.primaryContainer
              : scheme.surfaceContainerHighest,
          borderRadius: BorderRadius.circular(10),
        ),
        child: Text(
          label,
          style: TextStyle(
            fontSize: fontSize,
            color: _enabled
                ? scheme.onPrimaryContainer
                : scheme.onSurfaceVariant,
          ),
        ),
      ),
    );
  }

  Widget _gridCell(String? id) {
    if (id == null) {
      return _holdButton(
        label: '■',
        fontSize: 22,
        onStart: _stopPtz,
        onStop: _stopPtz,
      );
    }
    return _holdButton(
      label: _kArrow[id]!,
      onStart: () => _startDirection(id),
      onStop: _stopPtz,
    );
  }

  @override
  Widget build(BuildContext context) {
    final grid = Column(
      mainAxisSize: MainAxisSize.min,
      children: [
        for (int row = 0; row < 3; row++)
          Padding(
            padding: EdgeInsets.only(top: row == 0 ? 0 : 4),
            child: Row(
              mainAxisSize: MainAxisSize.min,
              children: [
                for (int col = 0; col < 3; col++)
                  Padding(
                    padding: EdgeInsets.only(left: col == 0 ? 0 : 4),
                    child: _gridCell(_kGrid[row * 3 + col]),
                  ),
              ],
            ),
          ),
      ],
    );

    final side = Column(
      mainAxisSize: MainAxisSize.min,
      children: [
        const Text('Zoom'),
        const SizedBox(height: 4),
        Row(
          mainAxisSize: MainAxisSize.min,
          children: [
            _holdButton(
              label: '+',
              onStart: () => _startZoom(_kZoomSpeed),
              onStop: _stopPtz,
            ),
            const SizedBox(width: 4),
            _holdButton(
              label: '−',
              onStart: () => _startZoom(-_kZoomSpeed),
              onStop: _stopPtz,
            ),
          ],
        ),
        const SizedBox(height: 16),
        const Text('Фокус'),
        const SizedBox(height: 4),
        Row(
          mainAxisSize: MainAxisSize.min,
          children: [
            _holdButton(
              label: 'Ближе',
              fontSize: 12,
              onStart: () => _startFocus(-_kFocusSpeed),
              onStop: _stopFocus,
            ),
            const SizedBox(width: 4),
            _holdButton(
              label: 'Дальше',
              fontSize: 12,
              onStart: () => _startFocus(_kFocusSpeed),
              onStop: _stopFocus,
            ),
          ],
        ),
      ],
    );

    return Padding(
      padding: const EdgeInsets.all(8),
      child: Row(
        mainAxisSize: MainAxisSize.min,
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          grid,
          const SizedBox(width: 16),
          side,
        ],
      ),
    );
  }
}
