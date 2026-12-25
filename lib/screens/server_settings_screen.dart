import 'package:flutter/material.dart';
import '../core/api_client.dart';
import '../core/app_theme.dart';

class ServerSettingsScreen extends StatefulWidget {
  const ServerSettingsScreen({super.key});

  @override
  State<ServerSettingsScreen> createState() => _ServerSettingsScreenState();
}

class _ServerSettingsScreenState extends State<ServerSettingsScreen> {
  final _tunnelCtrl = TextEditingController();
  final _lanCtrl = TextEditingController();
  bool _useLan = false;
  bool _testing = false;
  String? _statusMsg;
  bool _statusOk = false;

  @override
  void initState() {
    super.initState();
    final api = ApiClient.instance;
    _tunnelCtrl.text = api.tunnelUrl;
    _lanCtrl.text = api.lanUrl;
    _useLan = api.useLan;
  }

  @override
  void dispose() {
    _tunnelCtrl.dispose();
    _lanCtrl.dispose();
    super.dispose();
  }

  Future<void> _testConnection() async {
    final target = _useLan ? _lanCtrl.text.trim() : _tunnelCtrl.text.trim();
    if (target.isEmpty) {
      setState(() {
        _statusOk = false;
        _statusMsg = 'أدخل الرابط أولاً قبل الفحص';
      });
      return;
    }
    setState(() {
      _testing = true;
      _statusMsg = null;
    });
    try {
      final res = await ApiClient.instance.checkHealth(customBaseUrl: target);
      setState(() {
        _statusOk = true;
        _statusMsg = 'الاتصال ناجح ✓ — قاعدة البيانات جاهزة (${res['latencyMs']}ms)';
      });
    } catch (e) {
      setState(() {
        _statusOk = false;
        _statusMsg = e.toString();
      });
    } finally {
      if (mounted) setState(() => _testing = false);
    }
  }

  Future<void> _save() async {
    await ApiClient.instance.saveServerConfig(
      tunnelUrl: _tunnelCtrl.text.trim(),
      lanUrl: _lanCtrl.text.trim(),
      useLan: _useLan,
    );
    if (!mounted) return;
    ScaffoldMessenger.of(context).showSnackBar(
      const SnackBar(content: Text('تم حفظ إعدادات الاتصال بنجاح')),
    );
    Navigator.of(context).pop(true);
  }

  @override
  Widget build(BuildContext context) {
    return Scaffold(
      appBar: AppBar(title: const Text('إعدادات رابط الخادم')),
      body: ListView(
        padding: const EdgeInsets.all(16),
        children: [
          Card(
            child: Padding(
              padding: const EdgeInsets.all(16),
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  const Text(
                    'وضع الاتصال النشط',
                    style: TextStyle(fontSize: 15, fontWeight: FontWeight.w700),
                  ),
                  const SizedBox(height: 10),
                  SegmentedButton<bool>(
                    segments: const [
                      ButtonSegment(
                        value: false,
                        label: Text('قناة Cloudflare'),
                        icon: Icon(Icons.cloud_outlined),
                      ),
                      ButtonSegment(
                        value: true,
                        label: Text('الشبكة المحلية LAN'),
                        icon: Icon(Icons.wifi),
                      ),
                    ],
                    selected: {_useLan},
                    onSelectionChanged: (s) => setState(() => _useLan = s.first),
                  ),
                ],
              ),
            ),
          ),
          const SizedBox(height: 8),
          Card(
            child: Padding(
              padding: const EdgeInsets.all(16),
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  const Text(
                    'رابط قناة Cloudflare Tunnel الثابت',
                    style: TextStyle(fontWeight: FontWeight.w700),
                  ),
                  const SizedBox(height: 8),
                  TextField(
                    controller: _tunnelCtrl,
                    textDirection: TextDirection.ltr,
                    keyboardType: TextInputType.url,
                    decoration: const InputDecoration(
                      hintText: 'https://pos.ibnalmukhtar.com',
                      prefixIcon: Icon(Icons.link),
                    ),
                  ),
                  const SizedBox(height: 16),
                  const Text(
                    'رابط الشبكة المحلية الاحتياطي (داخل المحل)',
                    style: TextStyle(fontWeight: FontWeight.w700),
                  ),
                  const SizedBox(height: 8),
                  TextField(
                    controller: _lanCtrl,
                    textDirection: TextDirection.ltr,
                    keyboardType: TextInputType.url,
                    decoration: const InputDecoration(
                      hintText: 'http://192.168.1.100:3000',
                      prefixIcon: Icon(Icons.router_outlined),
                    ),
                  ),
                ],
              ),
            ),
          ),
          if (_statusMsg != null) ...[
            const SizedBox(height: 10),
            Container(
              padding: const EdgeInsets.all(12),
              decoration: BoxDecoration(
                color: _statusOk ? Colors.green.shade50 : Colors.red.shade50,
                borderRadius: BorderRadius.circular(12),
                border: Border.all(
                  color: _statusOk ? AppTheme.success : AppTheme.danger,
                ),
              ),
              child: Text(
                _statusMsg!,
                style: TextStyle(
                  color: _statusOk ? AppTheme.success : AppTheme.danger,
                  fontWeight: FontWeight.w600,
                ),
              ),
            ),
          ],
          const SizedBox(height: 16),
          Row(
            children: [
              Expanded(
                child: OutlinedButton.icon(
                  onPressed: _testing ? null : _testConnection,
                  icon: _testing
                      ? const SizedBox(
                          width: 18,
                          height: 18,
                          child: CircularProgressIndicator(strokeWidth: 2),
                        )
                      : const Icon(Icons.network_check),
                  label: const Text('فحص الاتصال'),
                ),
              ),
              const SizedBox(width: 12),
              Expanded(
                child: ElevatedButton.icon(
                  onPressed: _save,
                  icon: const Icon(Icons.save),
                  label: const Text('حفظ الإعدادات'),
                ),
              ),
            ],
          ),
        ],
      ),
    );
  }
}
