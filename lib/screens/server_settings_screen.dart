import 'package:flutter/material.dart';
import '../core/api_client.dart';
import '../core/app_theme.dart';
import '../core/utils/smart_promo_pricing.dart';

class ServerSettingsScreen extends StatefulWidget {
  const ServerSettingsScreen({super.key});

  @override
  State<ServerSettingsScreen> createState() => _ServerSettingsScreenState();
}

class _ServerSettingsScreenState extends State<ServerSettingsScreen> {
  final _tunnelCtrl = TextEditingController();
  final _lanCtrl = TextEditingController();
  final _cloudPosCtrl = TextEditingController();
  bool _cloudPosEnabled = true;
  ConnectionMode _mode = ConnectionMode.auto;
  bool _testing = false;
  bool _scanning = false;
  String? _statusMsg;
  bool _statusOk = false;
  String? _scanProgress;
  List<DiscoveredLanServer> _discovered = [];
  List<String> _localIps = [];
  bool _promoPosEnabled = false;
  bool _promoOrderEnabled = false;
  String _promoLevel = SmartPromoPricing.levelBalanced;

  @override
  void initState() {
    super.initState();
    final api = ApiClient.instance;
    _tunnelCtrl.text = api.tunnelUrl;
    _lanCtrl.text = api.lanUrl;
    _cloudPosCtrl.text = api.cloudPosUrl;
    _cloudPosEnabled = api.cloudPosEnabled;
    _mode = api.connectionMode;
    _loadLocalIps();
    _loadPromoSettings();
  }

  Future<void> _loadLocalIps() async {
    final ips = await ApiClient.instance.getLocalIpv4Addresses();
    if (mounted) setState(() => _localIps = ips);
  }

  Future<void> _loadPromoSettings() async {
    final s = await SmartPromoPricing.loadSettings();
    if (mounted) {
      setState(() {
        _promoPosEnabled = s.posEnabled;
        _promoOrderEnabled = s.orderEnabled;
        _promoLevel = s.level;
      });
    }
  }

  @override
  void dispose() {
    _tunnelCtrl.dispose();
    _lanCtrl.dispose();
    _cloudPosCtrl.dispose();
    super.dispose();
  }

  Future<void> _discoverLan() async {
    if (_scanning) return;
    setState(() {
      _scanning = true;
      _discovered = [];
      _scanProgress = 'جاري البحث عن الخادم في الشبكة المحلية...';
      _statusMsg = null;
    });
    try {
      final found = await ApiClient.instance.discoverLanServers(
        onProgress: (msg) {
          if (mounted) setState(() => _scanProgress = msg);
        },
      );
      if (!mounted) return;
      setState(() {
        _discovered = found;
        _scanProgress = null;
        if (found.isNotEmpty) {
          _lanCtrl.text = found.first.url;
          _statusOk = true;
          _statusMsg = 'تم اكتشاف الخادم المحلي: ${found.first.url} (${found.first.latencyMs}ms)';
        } else {
          _statusOk = false;
          _statusMsg = 'لم يتم العثور على خادم محلي في هذه الشبكة. سيعمل التطبيق تلقائياً عبر السحابي.';
        }
      });
    } catch (e) {
      if (!mounted) return;
      setState(() {
        _scanProgress = null;
        _statusOk = false;
        _statusMsg = 'تعذر فحص الشبكة: $e';
      });
    } finally {
      if (mounted) setState(() => _scanning = false);
    }
  }

  Future<void> _testConnection() async {
    setState(() {
      _testing = true;
      _statusMsg = null;
    });
    try {
      if (_mode == ConnectionMode.auto) {
        await ApiClient.instance.saveServerConfig(
          tunnelUrl: _tunnelCtrl.text.trim(),
          lanUrl: _lanCtrl.text.trim(),
          cloudPosUrl: _cloudPosCtrl.text.trim(),
          cloudPosEnabled: _cloudPosEnabled,
          mode: ConnectionMode.auto,
        );
        final route = await ApiClient.instance.resolveBestConnection(allowSubnetScan: true, silent: false);
        if (!mounted) return;
        _lanCtrl.text = ApiClient.instance.lanUrl;
        setState(() {
          _statusOk = route != ActiveRouteState.offline;
          _statusMsg = route == ActiveRouteState.lan
              ? 'متصل تلقائياً عبر الشبكة المحلية السريعة: ${ApiClient.instance.activeBaseUrl}'
              : (route == ActiveRouteState.tunnel
                  ? 'متصل تلقائياً عبر نفق Cloudflare: ${ApiClient.instance.activeBaseUrl}'
                  : (route == ActiveRouteState.cloudPos
                      ? 'متصل تلقائياً عبر السحابي (pos-api): ${ApiClient.instance.activeBaseUrl}'
                      : 'لا يوجد اتصال بالمحلي أو النفق أو السحابي حالياً (سيعمل التطبيق بوضع الأوفلاين)'));
        });
      } else {
        final target = _mode == ConnectionMode.lan
            ? _lanCtrl.text.trim()
            : (_mode == ConnectionMode.cloudPos
                ? _cloudPosCtrl.text.trim()
                : _tunnelCtrl.text.trim());
        if (target.isEmpty) {
          setState(() {
            _statusOk = false;
            _statusMsg = 'أدخل الرابط أولاً قبل الفحص';
          });
          return;
        }
        final res = await ApiClient.instance.checkHealth(
          customBaseUrl: target,
          isCloudPos: _mode == ConnectionMode.cloudPos,
        );
        if (!mounted) return;
        setState(() {
          _statusOk = true;
          _statusMsg = 'الاتصال ناجح - قاعدة البيانات متصلة (${res['latencyMs']}ms)';
        });
      }
    } catch (e) {
      if (!mounted) return;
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
      cloudPosUrl: _cloudPosCtrl.text.trim(),
      cloudPosEnabled: _cloudPosEnabled,
      mode: _mode,
    );
    if (_mode == ConnectionMode.auto) {
      await ApiClient.instance.resolveBestConnection(allowSubnetScan: false, silent: true);
    }
    if (!mounted) return;
    ScaffoldMessenger.of(context).showSnackBar(
      SnackBar(
        content: Text('تم حفظ الإعدادات — الوضع النشط: ${ApiClient.instance.activeRouteLabel}'),
        backgroundColor: AppTheme.success,
      ),
    );
    Navigator.of(context).pop(true);
  }

  @override
  Widget build(BuildContext context) {
    final api = ApiClient.instance;
    final savedSubnets = api.subnetLanMap;
    return Scaffold(
      appBar: AppBar(title: const Text('إعدادات الاتصال بالخادم')),
      body: ListenableBuilder(
        listenable: api,
        builder: (context, _) {
          final routeColor = api.activeRoute == ActiveRouteState.lan
              ? AppTheme.success
              : (api.activeRoute == ActiveRouteState.cloudPos
                  ? AppTheme.purple
                  : (api.activeRoute == ActiveRouteState.tunnel ? AppTheme.primary : AppTheme.warning));
          return ListView(
            padding: const EdgeInsets.all(16),
            children: [
              // Live Connection Status Card
              Container(
                padding: const EdgeInsets.all(14),
                decoration: BoxDecoration(
                  color: routeColor.withOpacity(0.1),
                  borderRadius: BorderRadius.circular(14),
                  border: Border.all(color: routeColor.withOpacity(0.45)),
                ),
                child: Row(
                  children: [
                    CircleAvatar(
                      radius: 20,
                      backgroundColor: routeColor.withOpacity(0.18),
                      child: Icon(
                        api.activeRoute == ActiveRouteState.lan
                            ? Icons.wifi
                            : (api.activeRoute == ActiveRouteState.cloudPos
                                ? Icons.cloud_done_rounded
                                : (api.activeRoute == ActiveRouteState.tunnel ? Icons.lan_outlined : Icons.cloud_off)),
                        color: routeColor,
                      ),
                    ),
                    const SizedBox(width: 12),
                    Expanded(
                      child: Column(
                        crossAxisAlignment: CrossAxisAlignment.start,
                        children: [
                          Text(
                            'المسار النشط الآن: ${api.activeRouteLabel}',
                            style: TextStyle(fontWeight: FontWeight.w900, color: routeColor, fontSize: 13.5),
                          ),
                          const SizedBox(height: 2),
                          Text(
                            api.activeBaseUrl,
                            textDirection: TextDirection.ltr,
                            style: const TextStyle(fontSize: 11.5, color: Colors.grey),
                          ),
                          if (_localIps.isNotEmpty)
                            Text(
                              'عنوان الجوال المحلي: ${_localIps.first}',
                              style: const TextStyle(fontSize: 11, color: Colors.grey),
                            ),
                        ],
                      ),
                    ),
                  ],
                ),
              ),
              const SizedBox(height: 12),
              Card(
                child: Padding(
                  padding: const EdgeInsets.all(16),
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      const Text('وضع الاتصال', style: TextStyle(fontSize: 15, fontWeight: FontWeight.w800)),
                      const SizedBox(height: 4),
                      const Text(
                        'الوضع التلقائي يختار الأسرع: الشبكة المحلية ← نفق السيرفر ← pos-api السحابي بدون تدخل.',
                        style: TextStyle(fontSize: 11.5, color: Colors.grey),
                      ),
                      const SizedBox(height: 10),
                      Wrap(
                        spacing: 8,
                        runSpacing: 8,
                        children: [
                          (ConnectionMode.auto, 'تلقائي', Icons.auto_awesome),
                          (ConnectionMode.lan, 'محلي (LAN)', Icons.wifi),
                          (ConnectionMode.tunnel, 'نفق (Tunnel)', Icons.lan_outlined),
                          (ConnectionMode.cloudPos, 'POS سحابي', Icons.cloud_done_rounded),
                        ].map((opt) {
                          final selected = _mode == opt.$1;
                          return ChoiceChip(
                            avatar: Icon(opt.$3, size: 16, color: selected ? Colors.white : null),
                            label: Text(opt.$2, style: TextStyle(fontWeight: FontWeight.w700, color: selected ? Colors.white : null)),
                            selected: selected,
                            selectedColor: opt.$1 == ConnectionMode.cloudPos ? AppTheme.purple : AppTheme.primary,
                            onSelected: (_) => setState(() => _mode = opt.$1),
                          );
                        }).toList(),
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
                      const Text('رابط السيرفر السحابي (pos-api)', style: TextStyle(fontWeight: FontWeight.w700)),
                      const SizedBox(height: 6),
                      TextField(
                        controller: _cloudPosCtrl,
                        textDirection: TextDirection.ltr,
                        keyboardType: TextInputType.url,
                        decoration: const InputDecoration(
                          hintText: 'https://api2.ibnalmukhtar.com',
                          prefixIcon: Icon(Icons.cloud_outlined, color: AppTheme.purple),
                        ),
                      ),
                      SwitchListTile(
                        dense: true,
                        contentPadding: EdgeInsets.zero,
                        title: const Text(
                          'تفعيل التحويل التلقائي إلى pos-api عند تعذّر المحلي والنفق',
                          style: TextStyle(fontWeight: FontWeight.w700, fontSize: 12.5),
                        ),
                        value: _cloudPosEnabled,
                        onChanged: (v) => setState(() => _cloudPosEnabled = v),
                      ),
                      const SizedBox(height: 10),
                      const Text('رابط قناة Cloudflare الثابت (Tunnel)', style: TextStyle(fontWeight: FontWeight.w700)),
                      const SizedBox(height: 8),
                      TextField(
                        controller: _tunnelCtrl,
                        textDirection: TextDirection.ltr,
                        keyboardType: TextInputType.url,
                        decoration: const InputDecoration(
                          hintText: 'https://cashier.ibnalmukhtar.com',
                          prefixIcon: Icon(Icons.link),
                        ),
                      ),
                      const SizedBox(height: 16),
                      Row(
                        children: [
                          const Expanded(
                            child: Text('رابط الشبكة المحلية (داخل المحل)', style: TextStyle(fontWeight: FontWeight.w700)),
                          ),
                          TextButton.icon(
                            onPressed: _scanning ? null : _discoverLan,
                            icon: _scanning
                                ? const SizedBox(width: 14, height: 14, child: CircularProgressIndicator(strokeWidth: 2))
                                : const Icon(Icons.radar, size: 18),
                            label: Text(_scanning ? 'جاري البحث...' : 'اكتشاف تلقائي'),
                          ),
                        ],
                      ),
                      const SizedBox(height: 6),
                      TextField(
                        controller: _lanCtrl,
                        textDirection: TextDirection.ltr,
                        keyboardType: TextInputType.url,
                        decoration: const InputDecoration(
                          hintText: 'http://192.168.1.102:3000',
                          prefixIcon: Icon(Icons.router_outlined),
                        ),
                      ),
                      if (_scanProgress != null) ...[
                        const SizedBox(height: 8),
                        Text(_scanProgress!, style: const TextStyle(fontSize: 12, color: AppTheme.primary, fontWeight: FontWeight.w600)),
                      ],
                      if (_discovered.isNotEmpty) ...[
                        const SizedBox(height: 10),
                        const Text('الخوادم المكتشفة على الشبكة:', style: TextStyle(fontSize: 12, fontWeight: FontWeight.w800)),
                        const SizedBox(height: 6),
                        ..._discovered.map((srv) => Card(
                              color: AppTheme.success.withOpacity(0.08),
                              margin: const EdgeInsets.only(bottom: 6),
                              child: ListTile(
                                dense: true,
                                leading: const Icon(Icons.dns, color: AppTheme.success),
                                title: Text(srv.url, textDirection: TextDirection.ltr, style: const TextStyle(fontWeight: FontWeight.w700, fontSize: 13)),
                                subtitle: Text('الشبكة ${srv.subnet}.x — زمن الاستجابة ${srv.latencyMs}ms'),
                                trailing: ElevatedButton(
                                  onPressed: () => setState(() => _lanCtrl.text = srv.url),
                                  child: const Text('اختيار'),
                                ),
                              ),
                            )),
                      ],
                      if (savedSubnets.isNotEmpty) ...[
                        const SizedBox(height: 10),
                        const Text('الروابط المحلية المحفوظة لكل شبكة:', style: TextStyle(fontSize: 11.5, fontWeight: FontWeight.w700, color: Colors.grey)),
                        const SizedBox(height: 4),
                        Wrap(
                          spacing: 6,
                          runSpacing: 4,
                          children: savedSubnets.entries
                              .map((e) => ActionChip(
                                    avatar: const Icon(Icons.wifi, size: 14),
                                    label: Text("${e.key}.x -> ${e.value.replaceFirst('http://', '')}", style: const TextStyle(fontSize: 11)),
                                    onPressed: () => setState(() => _lanCtrl.text = e.value),
                                  ))
                              .toList(),
                        ),
                      ],
                    ],
                  ),
                ),
              ),
              if (_statusMsg != null) ...[
                const SizedBox(height: 10),
                Container(
                  padding: const EdgeInsets.all(12),
                  decoration: BoxDecoration(
                    color: (_statusOk ? AppTheme.success : AppTheme.danger).withOpacity(0.1),
                    borderRadius: BorderRadius.circular(12),
                    border: Border.all(color: _statusOk ? AppTheme.success : AppTheme.danger),
                  ),
                  child: Text(
                    _statusMsg!,
                    style: TextStyle(color: _statusOk ? AppTheme.success : AppTheme.danger, fontWeight: FontWeight.w700),
                  ),
                ),
              ],
              const SizedBox(height: 14),
              Card(
                child: Padding(
                  padding: const EdgeInsets.all(14),
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      const Row(
                        children: [
                          Icon(Icons.local_offer_outlined, color: Color(0xFF15803D), size: 20),
                          SizedBox(width: 8),
                          Expanded(
                            child: Text(
                              'إظهار السعر قبل الخصم (الخصم الترويجي الذكي)',
                              style: TextStyle(fontWeight: FontWeight.w800, fontSize: 14),
                            ),
                          ),
                        ],
                      ),
                      const SizedBox(height: 4),
                      Text(
                        'طبقة عرض وطباعة للزبون فقط — لا تغيّر الأسعار الحقيقية أو الأرباح أو الحسابات.',
                        style: TextStyle(fontSize: 11.5, color: Colors.grey.shade600),
                      ),
                      const SizedBox(height: 6),
                      SwitchListTile(
                        dense: true,
                        contentPadding: EdgeInsets.zero,
                        title: const Text('تفعيل «عرض التوفير» افتراضياً في شاشة البيع (POS)',
                            style: TextStyle(fontWeight: FontWeight.w700, fontSize: 13)),
                        value: _promoPosEnabled,
                        onChanged: (v) {
                          setState(() => _promoPosEnabled = v);
                          SmartPromoPricing.savePosEnabled(v);
                        },
                      ),
                      SwitchListTile(
                        dense: true,
                        contentPadding: EdgeInsets.zero,
                        title: const Text('تفعيل «عرض التوفير» افتراضياً في شاشة إنشاء الطلب',
                            style: TextStyle(fontWeight: FontWeight.w700, fontSize: 13)),
                        value: _promoOrderEnabled,
                        onChanged: (v) {
                          setState(() => _promoOrderEnabled = v);
                          SmartPromoPricing.saveOrderEnabled(v);
                        },
                      ),
                      const SizedBox(height: 6),
                      const Text('مستوى التوفير:', style: TextStyle(fontWeight: FontWeight.w700, fontSize: 12.5)),
                      const SizedBox(height: 6),
                      Wrap(
                        spacing: 8,
                        children: [
                          (SmartPromoPricing.levelLight, 'خفيف (6%–8%)'),
                          (SmartPromoPricing.levelBalanced, 'متوازن (10%–12%)'),
                          (SmartPromoPricing.levelStrong, 'قوي (14%–18%)'),
                        ].map((opt) {
                          return ChoiceChip(
                            label: Text(opt.$2, style: const TextStyle(fontSize: 12, fontWeight: FontWeight.w700)),
                            selected: _promoLevel == opt.$1,
                            onSelected: (_) {
                              setState(() => _promoLevel = opt.$1);
                              SmartPromoPricing.saveLevel(opt.$1);
                            },
                          );
                        }).toList(),
                      ),
                    ],
                  ),
                ),
              ),
              const SizedBox(height: 16),
              Row(
                children: [
                  Expanded(
                    child: OutlinedButton.icon(
                      onPressed: _testing ? null : _testConnection,
                      icon: _testing
                          ? const SizedBox(width: 18, height: 18, child: CircularProgressIndicator(strokeWidth: 2))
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
          );
        },
      ),
    );
  }
}
