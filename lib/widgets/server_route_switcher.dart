import 'package:flutter/material.dart';
import '../core/api_client.dart';
import '../core/app_theme.dart';
import '../screens/server_settings_screen.dart';
import 'quick_toast.dart';

/// Compact AppBar pill showing the live server route (LAN / Tunnel / Cloud pos-api / Offline).
/// Tapping opens the quick server settings & switching bottom sheet.
class ServerRouteChipButton extends StatelessWidget {
  final VoidCallback? onServerChanged;
  final VoidCallback? onOpenOfflineQueue;
  final int pendingOfflineCount;
  final Listenable? extraListenable;

  const ServerRouteChipButton({
    super.key,
    this.onServerChanged,
    this.onOpenOfflineQueue,
    this.pendingOfflineCount = 0,
    this.extraListenable,
  });

  static Color routeDotColor(ActiveRouteState route) {
    switch (route) {
      case ActiveRouteState.lan:
        return const Color(0xFF4ADE80);
      case ActiveRouteState.tunnel:
        return const Color(0xFF93C5FD);
      case ActiveRouteState.cloudPos:
        return const Color(0xFFE9D5FF);
      case ActiveRouteState.offline:
        return const Color(0xFFFCD34D);
    }
  }

  static Color routeSolidColor(ActiveRouteState route) {
    switch (route) {
      case ActiveRouteState.lan:
        return AppTheme.success;
      case ActiveRouteState.tunnel:
        return AppTheme.primary;
      case ActiveRouteState.cloudPos:
        return AppTheme.purple;
      case ActiveRouteState.offline:
        return AppTheme.warning;
    }
  }

  static IconData routeIcon(ActiveRouteState route) {
    switch (route) {
      case ActiveRouteState.lan:
        return Icons.wifi_rounded;
      case ActiveRouteState.tunnel:
        return Icons.lan_outlined;
      case ActiveRouteState.cloudPos:
        return Icons.cloud_done_rounded;
      case ActiveRouteState.offline:
        return Icons.cloud_off_rounded;
    }
  }

  @override
  Widget build(BuildContext context) {
    final api = ApiClient.instance;
    final listenable = extraListenable != null
        ? Listenable.merge([api, extraListenable!])
        : api;

    return ListenableBuilder(
      listenable: listenable,
      builder: (context, _) {
        final route = api.activeRoute;
        final dotColor = routeDotColor(route);
        final isCloud = route == ActiveRouteState.cloudPos;
        final isAuto = api.connectionMode == ConnectionMode.auto;
        final bgColor = isCloud
            ? AppTheme.purple.withOpacity(0.85)
            : Colors.white.withOpacity(0.16);
        final borderColor = isCloud
            ? const Color(0xFFD8B4FE)
            : Colors.white.withOpacity(0.38);

        return Padding(
          padding: const EdgeInsets.symmetric(vertical: 10, horizontal: 2),
          child: Tooltip(
            message: 'تبديل وإعداد الخادم (${api.activeRouteLabel})',
            child: InkWell(
              borderRadius: BorderRadius.circular(18),
              onTap: () => showServerSwitcherSheet(
                context,
                onServerChanged: onServerChanged,
                onOpenOfflineQueue: onOpenOfflineQueue,
                pendingOfflineCount: pendingOfflineCount,
              ),
              onLongPress: onOpenOfflineQueue,
              child: Container(
                padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 4),
                decoration: BoxDecoration(
                  color: bgColor,
                  borderRadius: BorderRadius.circular(18),
                  border: Border.all(color: borderColor, width: 1),
                ),
                child: Row(
                  mainAxisSize: MainAxisSize.min,
                  children: [
                    Container(
                      width: 7,
                      height: 7,
                      decoration: BoxDecoration(
                        color: dotColor,
                        shape: BoxShape.circle,
                        boxShadow: [
                          BoxShadow(
                            color: dotColor.withOpacity(0.7),
                            blurRadius: 4,
                          ),
                        ],
                      ),
                    ),
                    const SizedBox(width: 4),
                    Icon(routeIcon(route), size: 13, color: Colors.white),
                    const SizedBox(width: 3),
                    Text(
                      api.activeRouteShortLabel,
                      style: const TextStyle(
                        fontSize: 11,
                        fontWeight: FontWeight.w800,
                        color: Colors.white,
                      ),
                    ),
                    if (isAuto) ...[
                      const SizedBox(width: 2),
                      const Icon(Icons.auto_awesome, size: 10, color: Color(0xFFFDE68A)),
                    ],
                    if (pendingOfflineCount > 0) ...[
                      const SizedBox(width: 4),
                      Container(
                        padding: const EdgeInsets.symmetric(horizontal: 5, vertical: 1),
                        decoration: BoxDecoration(
                          color: AppTheme.danger,
                          borderRadius: BorderRadius.circular(10),
                        ),
                        child: Text(
                          '$pendingOfflineCount',
                          style: const TextStyle(
                            color: Colors.white,
                            fontSize: 10,
                            fontWeight: FontWeight.w900,
                          ),
                        ),
                      ),
                    ],
                    const Icon(
                      Icons.keyboard_arrow_down_rounded,
                      size: 14,
                      color: Colors.white70,
                    ),
                  ],
                ),
              ),
            ),
          ),
        );
      },
    );
  }
}

/// Quick Server Settings & Route Switcher Bottom Sheet.
Future<void> showServerSwitcherSheet(
  BuildContext context, {
  VoidCallback? onServerChanged,
  VoidCallback? onOpenOfflineQueue,
  int pendingOfflineCount = 0,
}) async {
  final api = ApiClient.instance;
  final cloudCtrl = TextEditingController(text: api.cloudPosUrl);
  final tunnelCtrl = TextEditingController(text: api.tunnelUrl);
  final lanCtrl = TextEditingController(text: api.lanUrl);

  ConnectionMode selectedMode = api.connectionMode;
  bool cloudFallbackEnabled = api.cloudPosEnabled;
  bool testing = false;
  bool saving = false;
  String? statusMsg;
  bool statusOk = false;

  await showModalBottomSheet(
    context: context,
    isScrollControlled: true,
    shape: const RoundedRectangleBorder(
      borderRadius: BorderRadius.vertical(top: Radius.circular(22)),
    ),
    builder: (ctx) => StatefulBuilder(
      builder: (ctx, setSheetState) {
        final routeColor = ServerRouteChipButton.routeSolidColor(api.activeRoute);

        Widget buildModeCard({
          required ConnectionMode mode,
          required String title,
          required String subtitle,
          required IconData icon,
          required Color accent,
        }) {
          final active = selectedMode == mode;
          return Expanded(
            child: InkWell(
              borderRadius: BorderRadius.circular(12),
              onTap: () => setSheetState(() {
                selectedMode = mode;
                statusMsg = null;
              }),
              child: AnimatedContainer(
                duration: const Duration(milliseconds: 160),
                padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 10),
                decoration: BoxDecoration(
                  color: active ? accent.withOpacity(0.13) : Colors.transparent,
                  borderRadius: BorderRadius.circular(12),
                  border: Border.all(
                    color: active ? accent : Colors.grey.withOpacity(0.32),
                    width: active ? 1.8 : 1,
                  ),
                ),
                child: Row(
                  children: [
                    Icon(icon, size: 19, color: active ? accent : Colors.grey),
                    const SizedBox(width: 7),
                    Expanded(
                      child: Column(
                        crossAxisAlignment: CrossAxisAlignment.start,
                        children: [
                          Text(
                            title,
                            maxLines: 1,
                            overflow: TextOverflow.ellipsis,
                            style: TextStyle(
                              fontSize: 12.5,
                              fontWeight: FontWeight.w800,
                              color: active ? accent : null,
                            ),
                          ),
                          Text(
                            subtitle,
                            maxLines: 1,
                            overflow: TextOverflow.ellipsis,
                            style: const TextStyle(fontSize: 10, color: Colors.grey),
                          ),
                        ],
                      ),
                    ),
                  ],
                ),
              ),
            ),
          );
        }

        Future<void> runTest() async {
          setSheetState(() {
            testing = true;
            statusMsg = null;
          });
          try {
            if (selectedMode == ConnectionMode.auto) {
              await api.saveServerConfig(
                tunnelUrl: tunnelCtrl.text.trim(),
                lanUrl: lanCtrl.text.trim(),
                cloudPosUrl: cloudCtrl.text.trim(),
                cloudPosEnabled: cloudFallbackEnabled,
                mode: ConnectionMode.auto,
              );
              final route = await api.resolveBestConnection(
                allowSubnetScan: false,
                silent: false,
              );
              if (!ctx.mounted) return;
              setSheetState(() {
                statusOk = route != ActiveRouteState.offline;
                statusMsg = route == ActiveRouteState.offline
                    ? 'تعذر الوصول إلى المحلي والنفق والسحابي حالياً'
                    : 'متصل تلقائياً عبر: ${api.activeRouteLabel}\n${api.activeBaseUrl}';
              });
            } else {
              final target = selectedMode == ConnectionMode.lan
                  ? lanCtrl.text.trim()
                  : (selectedMode == ConnectionMode.cloudPos
                      ? cloudCtrl.text.trim()
                      : tunnelCtrl.text.trim());
              if (target.isEmpty) {
                setSheetState(() {
                  statusOk = false;
                  statusMsg = 'أدخل رابط الخادم أولاً قبل الفحص';
                });
                return;
              }
              final res = await api.checkHealth(
                customBaseUrl: target,
                isCloudPos: selectedMode == ConnectionMode.cloudPos,
              );
              if (!ctx.mounted) return;
              setSheetState(() {
                statusOk = true;
                statusMsg = 'الاتصال ناجح (${res['latencyMs']}ms) — $target';
              });
            }
          } catch (e) {
            if (!ctx.mounted) return;
            setSheetState(() {
              statusOk = false;
              statusMsg = e.toString();
            });
          } finally {
            if (ctx.mounted) setSheetState(() => testing = false);
          }
        }

        Future<void> saveAndApply() async {
          if (selectedMode == ConnectionMode.cloudPos && cloudCtrl.text.trim().isEmpty) {
            setSheetState(() {
              statusOk = false;
              statusMsg = 'أدخل رابط السحابي (pos-api) أولاً';
            });
            return;
          }
          setSheetState(() => saving = true);
          try {
            await api.saveServerConfig(
              tunnelUrl: tunnelCtrl.text.trim(),
              lanUrl: lanCtrl.text.trim(),
              cloudPosUrl: cloudCtrl.text.trim(),
              cloudPosEnabled: cloudFallbackEnabled,
              mode: selectedMode,
            );
            if (!ctx.mounted) return;
            Navigator.pop(ctx);
            if (context.mounted) {
              QuickToast.show(context, 'الخادم النشط: ${api.activeRouteLabel}');
            }
            onServerChanged?.call();
          } finally {
            if (ctx.mounted) setSheetState(() => saving = false);
          }
        }

        return Padding(
          padding: EdgeInsets.fromLTRB(
            16,
            14,
            16,
            MediaQuery.of(ctx).viewInsets.bottom + 16,
          ),
          child: SingleChildScrollView(
            child: Column(
              mainAxisSize: MainAxisSize.min,
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Row(
                  children: [
                    Icon(Icons.dns_rounded, color: routeColor, size: 22),
                    const SizedBox(width: 8),
                    const Expanded(
                      child: Text(
                        'إعداد الخادم والتحويل السريع',
                        style: TextStyle(fontSize: 16, fontWeight: FontWeight.w900),
                      ),
                    ),
                    IconButton(
                      icon: const Icon(Icons.close),
                      onPressed: () => Navigator.pop(ctx),
                    ),
                  ],
                ),
                // Live route status banner
                Container(
                  padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 10),
                  decoration: BoxDecoration(
                    color: routeColor.withOpacity(0.1),
                    borderRadius: BorderRadius.circular(12),
                    border: Border.all(color: routeColor.withOpacity(0.4)),
                  ),
                  child: Row(
                    children: [
                      Icon(
                        ServerRouteChipButton.routeIcon(api.activeRoute),
                        color: routeColor,
                        size: 20,
                      ),
                      const SizedBox(width: 10),
                      Expanded(
                        child: Column(
                          crossAxisAlignment: CrossAxisAlignment.start,
                          children: [
                            Text(
                              'المسار النشط: ${api.activeRouteLabel}',
                              style: TextStyle(
                                fontWeight: FontWeight.w800,
                                fontSize: 12.5,
                                color: routeColor,
                              ),
                            ),
                            Text(
                              api.activeBaseUrl.isEmpty ? 'غير مضبوط' : api.activeBaseUrl,
                              textDirection: TextDirection.ltr,
                              maxLines: 1,
                              overflow: TextOverflow.ellipsis,
                              style: const TextStyle(fontSize: 11, color: Colors.grey),
                            ),
                          ],
                        ),
                      ),
                    ],
                  ),
                ),
                const SizedBox(height: 12),
                const Text(
                  'اختر وضع الاتصال:',
                  style: TextStyle(fontSize: 13, fontWeight: FontWeight.w800),
                ),
                const SizedBox(height: 8),
                Row(
                  children: [
                    buildModeCard(
                      mode: ConnectionMode.auto,
                      title: 'تلقائي ذكي',
                      subtitle: 'محلي ← نفق ← سحابي',
                      icon: Icons.auto_awesome,
                      accent: AppTheme.primary,
                    ),
                    const SizedBox(width: 8),
                    buildModeCard(
                      mode: ConnectionMode.cloudPos,
                      title: 'POS سحابي',
                      subtitle: 'pos-api مباشر',
                      icon: Icons.cloud_done_rounded,
                      accent: AppTheme.purple,
                    ),
                  ],
                ),
                const SizedBox(height: 8),
                Row(
                  children: [
                    buildModeCard(
                      mode: ConnectionMode.lan,
                      title: 'محلي (LAN)',
                      subtitle: 'داخل المحل',
                      icon: Icons.wifi_rounded,
                      accent: AppTheme.success,
                    ),
                    const SizedBox(width: 8),
                    buildModeCard(
                      mode: ConnectionMode.tunnel,
                      title: 'نفق (Tunnel)',
                      subtitle: 'cashier سحابي',
                      icon: Icons.lan_outlined,
                      accent: AppTheme.accent,
                    ),
                  ],
                ),
                const SizedBox(height: 10),
                SwitchListTile(
                  dense: true,
                  contentPadding: EdgeInsets.zero,
                  title: const Text(
                    'التحويل التلقائي إلى pos-api السحابي',
                    style: TextStyle(fontSize: 12.5, fontWeight: FontWeight.w700),
                  ),
                  subtitle: const Text(
                    'في الوضع التلقائي، عند توقف المحلي والنفق يتحول فوراً للسحابي',
                    style: TextStyle(fontSize: 11),
                  ),
                  value: cloudFallbackEnabled,
                  onChanged: (v) => setSheetState(() => cloudFallbackEnabled = v),
                ),
                const SizedBox(height: 6),
                TextField(
                  controller: cloudCtrl,
                  textDirection: TextDirection.ltr,
                  keyboardType: TextInputType.url,
                  decoration: const InputDecoration(
                    labelText: 'رابط السيرفر السحابي (pos-api)',
                    hintText: 'https://api2.ibnalmukhtar.com',
                    prefixIcon: Icon(Icons.cloud_outlined, color: AppTheme.purple),
                    isDense: true,
                  ),
                ),
                const SizedBox(height: 6),
                Theme(
                  data: Theme.of(ctx).copyWith(dividerColor: Colors.transparent),
                  child: ExpansionTile(
                    tilePadding: EdgeInsets.zero,
                    childrenPadding: const EdgeInsets.only(bottom: 8),
                    title: const Text(
                      'تعديل روابط النفق والشبكة المحلية',
                      style: TextStyle(fontSize: 12.5, fontWeight: FontWeight.w700),
                    ),
                    children: [
                      TextField(
                        controller: tunnelCtrl,
                        textDirection: TextDirection.ltr,
                        keyboardType: TextInputType.url,
                        decoration: const InputDecoration(
                          labelText: 'رابط نفق Cloudflare (Tunnel)',
                          hintText: 'https://cashier.ibnalmukhtar.com',
                          prefixIcon: Icon(Icons.link),
                          isDense: true,
                        ),
                      ),
                      const SizedBox(height: 8),
                      TextField(
                        controller: lanCtrl,
                        textDirection: TextDirection.ltr,
                        keyboardType: TextInputType.url,
                        decoration: const InputDecoration(
                          labelText: 'رابط الشبكة المحلية (LAN)',
                          hintText: 'http://192.168.1.102:3000',
                          prefixIcon: Icon(Icons.router_outlined),
                          isDense: true,
                        ),
                      ),
                    ],
                  ),
                ),
                if (statusMsg != null) ...[
                  const SizedBox(height: 6),
                  Container(
                    width: double.infinity,
                    padding: const EdgeInsets.all(10),
                    decoration: BoxDecoration(
                      color: (statusOk ? AppTheme.success : AppTheme.danger).withOpacity(0.1),
                      borderRadius: BorderRadius.circular(10),
                      border: Border.all(
                        color: statusOk ? AppTheme.success : AppTheme.danger,
                      ),
                    ),
                    child: Text(
                      statusMsg!,
                      style: TextStyle(
                        fontSize: 12,
                        fontWeight: FontWeight.w700,
                        color: statusOk ? AppTheme.success : AppTheme.danger,
                      ),
                    ),
                  ),
                ],
                const SizedBox(height: 12),
                Row(
                  children: [
                    Expanded(
                      child: OutlinedButton.icon(
                        onPressed: testing ? null : runTest,
                        icon: testing
                            ? const SizedBox(
                                width: 16,
                                height: 16,
                                child: CircularProgressIndicator(strokeWidth: 2),
                              )
                            : const Icon(Icons.network_check, size: 18),
                        label: const Text('فحص'),
                      ),
                    ),
                    const SizedBox(width: 10),
                    Expanded(
                      flex: 2,
                      child: ElevatedButton.icon(
                        onPressed: saving ? null : saveAndApply,
                        icon: saving
                            ? const SizedBox(
                                width: 16,
                                height: 16,
                                child: CircularProgressIndicator(
                                  strokeWidth: 2,
                                  color: Colors.white,
                                ),
                              )
                            : const Icon(Icons.check_circle_outline, size: 18),
                        label: const Text('حفظ وتحويل'),
                      ),
                    ),
                  ],
                ),
                const SizedBox(height: 8),
                Row(
                  mainAxisAlignment: MainAxisAlignment.spaceBetween,
                  children: [
                    if (onOpenOfflineQueue != null)
                      TextButton.icon(
                        onPressed: () {
                          Navigator.pop(ctx);
                          onOpenOfflineQueue();
                        },
                        icon: const Icon(Icons.cloud_sync_outlined, size: 16),
                        label: Text(
                          pendingOfflineCount > 0
                              ? 'طابور الأوفلاين ($pendingOfflineCount)'
                              : 'طابور الأوفلاين',
                          style: const TextStyle(fontSize: 12),
                        ),
                      ),
                    TextButton.icon(
                      onPressed: () async {
                        Navigator.pop(ctx);
                        final changed = await Navigator.of(context).push<bool>(
                          MaterialPageRoute(builder: (_) => const ServerSettingsScreen()),
                        );
                        if (changed == true) onServerChanged?.call();
                      },
                      icon: const Icon(Icons.tune_rounded, size: 16),
                      label: const Text('إعدادات الخادم الكاملة', style: TextStyle(fontSize: 12)),
                    ),
                  ],
                ),
              ],
            ),
          ),
        );
      },
    ),
  );

  cloudCtrl.dispose();
  tunnelCtrl.dispose();
  lanCtrl.dispose();
}
