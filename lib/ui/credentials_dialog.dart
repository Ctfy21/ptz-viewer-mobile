import 'package:flutter/material.dart';
import '../services/camera_store.dart';
import '../services/hikvision.dart';

class CredentialsDialog extends StatefulWidget {
  final String ip;
  final String? initialUser;
  final String? initialPassword;

  const CredentialsDialog({
    super.key,
    required this.ip,
    this.initialUser,
    this.initialPassword,
  });

  @override
  State<CredentialsDialog> createState() => _CredentialsDialogState();
}

class _CredentialsDialogState extends State<CredentialsDialog> {
  late final TextEditingController _userCtrl;
  late final TextEditingController _passCtrl;
  String? _error;
  bool _checking = false;

  @override
  void initState() {
    super.initState();
    _userCtrl = TextEditingController(text: widget.initialUser ?? 'admin');
    _passCtrl = TextEditingController(text: widget.initialPassword ?? '');
  }

  @override
  void dispose() {
    _userCtrl.dispose();
    _passCtrl.dispose();
    super.dispose();
  }

  Future<void> _submit() async {
    final user = _userCtrl.text.trim();
    final pass = _passCtrl.text;
    if (user.isEmpty) {
      setState(() => _error = 'Введите логин');
      return;
    }
    setState(() {
      _checking = true;
      _error = null;
    });
    final cam = HikvisionCamera(widget.ip, user, pass);
    final ok = await cam.checkAuth();
    if (!mounted) return;
    if (ok) {
      await CameraStore.save(widget.ip, user, pass);
      if (!mounted) return;
      Navigator.of(context).pop(cam);
    } else {
      setState(() {
        _checking = false;
        _error = cam.authError ?? 'Ошибка авторизации';
      });
    }
  }

  @override
  Widget build(BuildContext context) {
    return AlertDialog(
      title: Text('Логин для ${widget.ip}'),
      content: Column(
        mainAxisSize: MainAxisSize.min,
        children: [
          TextField(
            controller: _userCtrl,
            decoration: const InputDecoration(labelText: 'Логин'),
            autocorrect: false,
            enableSuggestions: false,
          ),
          TextField(
            controller: _passCtrl,
            decoration: const InputDecoration(labelText: 'Пароль'),
            obscureText: true,
            autocorrect: false,
            enableSuggestions: false,
            onSubmitted: (_) => _submit(),
          ),
          if (_error != null)
            Padding(
              padding: const EdgeInsets.only(top: 12),
              child: Text(
                _error!,
                style: TextStyle(
                  color: Theme.of(context).colorScheme.error,
                  fontSize: 13,
                ),
              ),
            ),
          if (_checking)
            const Padding(
              padding: EdgeInsets.only(top: 12),
              child: LinearProgressIndicator(),
            ),
        ],
      ),
      actions: [
        TextButton(
          onPressed: _checking ? null : () => Navigator.of(context).pop(null),
          child: const Text('Отмена'),
        ),
        FilledButton(
          onPressed: _checking ? null : _submit,
          child: const Text('OK'),
        ),
      ],
    );
  }
}
