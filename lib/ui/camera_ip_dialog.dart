import 'dart:io';

import 'package:flutter/material.dart';

class CameraIpDialog extends StatefulWidget {
  const CameraIpDialog({super.key});

  @override
  State<CameraIpDialog> createState() => _CameraIpDialogState();
}

class _CameraIpDialogState extends State<CameraIpDialog> {
  final _controller = TextEditingController();
  String? _error;

  @override
  void dispose() {
    _controller.dispose();
    super.dispose();
  }

  void _submit() {
    final ip = _controller.text.trim();
    final address = InternetAddress.tryParse(ip);
    if (address == null ||
        address.type != InternetAddressType.IPv4 ||
        address.rawAddress.join('.') != ip) {
      setState(
        () => _error = 'Введите IPv4-адрес из четырёх чисел от 0 до 255',
      );
      return;
    }
    Navigator.of(context).pop(ip);
  }

  @override
  Widget build(BuildContext context) {
    return AlertDialog(
      title: const Text('Подключение по IP'),
      scrollable: true,
      content: TextField(
        controller: _controller,
        autofocus: true,
        autocorrect: false,
        enableSuggestions: false,
        keyboardType: TextInputType.url,
        textInputAction: TextInputAction.done,
        decoration: InputDecoration(
          labelText: 'IPv4-адрес камеры',
          hintText: '192.168.1.64',
          errorText: _error,
          errorMaxLines: 3,
        ),
        onChanged: (_) {
          if (_error != null) setState(() => _error = null);
        },
        onSubmitted: (_) => _submit(),
      ),
      actions: [
        TextButton(
          onPressed: () => Navigator.of(context).pop(),
          child: const Text('Отмена'),
        ),
        FilledButton(onPressed: _submit, child: const Text('Подключиться')),
      ],
    );
  }
}
