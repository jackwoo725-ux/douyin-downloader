import 'package:flutter/material.dart';

import 'config_store.dart';
import 'douyin.dart';

class SettingsDialog extends StatefulWidget {
  const SettingsDialog({super.key, required this.config});

  final AppConfig config;

  @override
  State<SettingsDialog> createState() => _SettingsDialogState();
}

class _SettingsDialogState extends State<SettingsDialog> {
  late final _backend = TextEditingController(
    text: widget.config.customBackendUrl,
  );
  late final _tikHub = TextEditingController(text: widget.config.tikhubApiBase);
  late final _key = TextEditingController(text: widget.config.tikhubApiKey);
  late final _hybrid = TextEditingController(text: widget.config.hybridApiBase);
  String? _error;
  bool _saving = false;

  @override
  void dispose() {
    _backend.dispose();
    _tikHub.dispose();
    _key.dispose();
    _hybrid.dispose();
    super.dispose();
  }

  Future<void> _save() async {
    final config = AppConfig(
      customBackendUrl: _backend.text.trim(),
      tikhubApiBase: _tikHub.text.trim().isEmpty
          ? AppConfig.defaultTikHubBase
          : _tikHub.text.trim(),
      tikhubApiKey: _key.text.trim(),
      hybridApiBase: _hybrid.text.trim(),
    );
    setState(() {
      _saving = true;
      _error = null;
    });
    try {
      await config.save();
      if (mounted) Navigator.pop(context, config);
    } on ParseException catch (e) {
      if (mounted) setState(() => _error = e.message);
    } catch (_) {
      if (mounted) setState(() => _error = '无法写入设置，请检查存储空间后重试');
    } finally {
      if (mounted) setState(() => _saving = false);
    }
  }

  Widget _field(
    TextEditingController controller,
    String label,
    String hint, {
    bool secret = false,
  }) {
    return Padding(
      padding: const EdgeInsets.only(top: 16),
      child: TextField(
        controller: controller,
        readOnly: _saving,
        obscureText: secret,
        enableSuggestions: false,
        autocorrect: false,
        keyboardType:
            secret ? TextInputType.visiblePassword : TextInputType.url,
        decoration: InputDecoration(
          labelText: label,
          hintText: hint,
          border: const OutlineInputBorder(),
        ),
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    return AlertDialog(
      title: const Text('解析 API 设置'),
      scrollable: true,
      content: SizedBox(
        width: 420,
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            const Text('各项均可选。密钥保存在本机，仅发送至指定的 TikHub 地址。请使用可信服务。'),
            _field(_backend, '自建后端地址', 'http://192.168.1.8:8000'),
            const Text('DouyinHelper Web 后端，配置后优先使用。'),
            _field(_tikHub, 'TikHub API Base', AppConfig.defaultTikHubBase),
            _field(_key, 'TikHub API Key', '留空停用 TikHub', secret: true),
            _field(_hybrid, 'Hybrid API Base', 'http://192.168.1.8:8080'),
            const Text('Douyin_TikTok_Download_API 实例地址。'),
            if (_error != null)
              Padding(
                padding: const EdgeInsets.only(top: 12),
                child: Text(
                  _error!,
                  style: TextStyle(color: Theme.of(context).colorScheme.error),
                ),
              ),
          ],
        ),
      ),
      actions: [
        TextButton(
          onPressed: _saving ? null : () => Navigator.pop(context),
          child: const Text('取消'),
        ),
        FilledButton(
          onPressed: _saving ? null : _save,
          child: Text(_saving ? '保存中…' : '保存'),
        ),
      ],
    );
  }
}
