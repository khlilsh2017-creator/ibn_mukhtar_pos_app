import 'package:flutter/material.dart';
import '../core/api_client.dart';
import '../core/app_theme.dart';
import 'main_shell.dart';
import 'server_settings_screen.dart';

class LoginScreen extends StatefulWidget {
  const LoginScreen({super.key});

  @override
  State<LoginScreen> createState() => _LoginScreenState();
}

class _LoginScreenState extends State<LoginScreen> {
  final _urlCtrl = TextEditingController();
  final _userCtrl = TextEditingController();
  final _passCtrl = TextEditingController();
  bool _obscure = true;
  bool _loading = false;
  String? _error;

  @override
  void initState() {
    super.initState();
    _urlCtrl.text = ApiClient.instance.activeBaseUrl;
  }

  @override
  void dispose() {
    _urlCtrl.dispose();
    _userCtrl.dispose();
    _passCtrl.dispose();
    super.dispose();
  }

  Future<void> _submit() async {
    final url = _urlCtrl.text.trim();
    final user = _userCtrl.text.trim();
    final pass = _passCtrl.text;

    if (url.isEmpty) {
      setState(() => _error = 'يرجى إدخال رابط قناة Cloudflare الخاص بالنظام');
      return;
    }
    if (user.isEmpty || pass.isEmpty) {
      setState(() => _error = 'يرجى إدخال اسم المستخدم وكلمة المرور');
      return;
    }

    setState(() {
      _loading = true;
      _error = null;
    });

    try {
      final api = ApiClient.instance;
      if (!api.useLan) {
        await api.saveServerConfig(
          tunnelUrl: url,
          lanUrl: api.lanUrl,
          useLan: false,
        );
      } else {
        await api.saveServerConfig(
          tunnelUrl: api.tunnelUrl,
          lanUrl: url,
          useLan: true,
        );
      }

      await api.login(user, pass);
      if (!mounted) return;
      Navigator.of(context).pushReplacement(
        MaterialPageRoute(builder: (_) => const MainShell()),
      );
    } catch (e) {
      setState(() => _error = e.toString());
    } finally {
      if (mounted) setState(() => _loading = false);
    }
  }

  @override
  Widget build(BuildContext context) {
    return Scaffold(
      backgroundColor: AppTheme.surfaceBg,
      body: SafeArea(
        child: Center(
          child: SingleChildScrollView(
            padding: const EdgeInsets.all(22),
            child: ConstrainedBox(
              constraints: const BoxConstraints(maxWidth: 420),
              child: Card(
                elevation: 3,
                shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(20)),
                child: Padding(
                  padding: const EdgeInsets.all(24),
                  child: Column(
                    mainAxisSize: MainAxisSize.min,
                    children: [
                      ClipRRect(
                        borderRadius: BorderRadius.circular(18),
                        child: Image.asset(
                          'assets/icon.png',
                          width: 76,
                          height: 76,
                          errorBuilder: (_, __, ___) => Container(
                            width: 76,
                            height: 76,
                            color: AppTheme.primary,
                            child: const Icon(Icons.storefront, color: Colors.white, size: 40),
                          ),
                        ),
                      ),
                      const SizedBox(height: 14),
                      const Text(
                        'ابن المختار POS',
                        style: TextStyle(fontSize: 22, fontWeight: FontWeight.w800, color: AppTheme.primary),
                      ),
                      const SizedBox(height: 4),
                      Text(
                        'الاتصال المباشر بالنظام المحاسبي المحلي',
                        style: TextStyle(fontSize: 13, color: Colors.grey.shade600),
                      ),
                      const SizedBox(height: 22),
                      TextField(
                        controller: _urlCtrl,
                        textDirection: TextDirection.ltr,
                        keyboardType: TextInputType.url,
                        decoration: InputDecoration(
                          labelText: 'رابط قناة Cloudflare (أو الخادم المحلي)',
                          hintText: 'https://your-tunnel.ibnalmukhtar.com',
                          prefixIcon: const Icon(Icons.cloud_done_outlined),
                          suffixIcon: IconButton(
                            tooltip: 'إعدادات وفحص الرابط',
                            icon: const Icon(Icons.tune),
                            onPressed: () async {
                              final updated = await Navigator.of(context).push<bool>(
                                MaterialPageRoute(builder: (_) => const ServerSettingsScreen()),
                              );
                              if (updated == true) {
                                setState(() => _urlCtrl.text = ApiClient.instance.activeBaseUrl);
                              }
                            },
                          ),
                        ),
                      ),
                      const SizedBox(height: 14),
                      TextField(
                        controller: _userCtrl,
                        textInputAction: TextInputAction.next,
                        decoration: const InputDecoration(
                          labelText: 'اسم المستخدم',
                          prefixIcon: Icon(Icons.person_outline),
                        ),
                      ),
                      const SizedBox(height: 14),
                      TextField(
                        controller: _passCtrl,
                        obscureText: _obscure,
                        onSubmitted: (_) => _submit(),
                        decoration: InputDecoration(
                          labelText: 'كلمة المرور',
                          prefixIcon: const Icon(Icons.lock_outline),
                          suffixIcon: IconButton(
                            icon: Icon(_obscure ? Icons.visibility_off : Icons.visibility),
                            onPressed: () => setState(() => _obscure = !_obscure),
                          ),
                        ),
                      ),
                      if (_error != null) ...[
                        const SizedBox(height: 12),
                        Container(
                          width: double.infinity,
                          padding: const EdgeInsets.all(10),
                          decoration: BoxDecoration(
                            color: Colors.red.shade50,
                            borderRadius: BorderRadius.circular(10),
                          ),
                          child: Text(
                            _error!,
                            style: const TextStyle(color: AppTheme.danger, fontSize: 13),
                          ),
                        ),
                      ],
                      const SizedBox(height: 20),
                      SizedBox(
                        width: double.infinity,
                        child: ElevatedButton.icon(
                          onPressed: _loading ? null : _submit,
                          icon: _loading
                              ? const SizedBox(
                                  width: 18,
                                  height: 18,
                                  child: CircularProgressIndicator(strokeWidth: 2, color: Colors.white),
                                )
                              : const Icon(Icons.login),
                          label: Text(_loading ? 'جاري تسجيل الدخول...' : 'تسجيل الدخول'),
                        ),
                      ),
                    ],
                  ),
                ),
              ),
            ),
          ),
        ),
      ),
    );
  }
}
