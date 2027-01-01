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
  final bool compact;

  const ServerRouteChipButton({
    super.key,
    this.onServerChanged,
    this.onOpenOfflineQueue,
    this.pendingOfflineCount = 0,
    this.extraListenable,
    this.compact = true,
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
        final needsCloudAuth = isCloud && !api.hasCloudSession;
        final bgColor = isCloud
            ? AppTheme.purple.withOpacity(0.88)
            : Colors.white.withOpacity(0.16);
        final borderColor = needsCloudAuth
            ? const Color(0xFFFDE047)
            : (isCloud ? const Color(0xFFD8B4FE) : Colors.white.withOpacity(0.38));

        return Padding(
          padding: EdgeInsets.symmetric(vertical: compact ? 11 : 10, horizontal: 2),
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
                padding: EdgeInsets.symmetric(
                  horizontal: compact ? 6 : 8,
                  vertical: compact ? 3 : 4,
                ),
                decoration: BoxDecoration(
                  color: bgColor,
                  borderRadius: BorderRadius.circular(18),
                  border: Border.all(color: borderColor, width: needsCloudAuth ? 1.4 : 1),
                ),
                child: Row(
                  mainAxisSize: MainAxisSize.min,
                  children: [
                    Container(
                      width: compact ? 6 : 7,
                      height: compact ? 6 : 7,
                      decoration: BoxDecoration(
                        color: needsCloudAuth ? const Color(0xFFFDE047) : dotColor,
                        shape: BoxShape.circle,
                        boxShadow: [
                          BoxShadow(
                            color: dotColor.withOpacity(0.7),
                            blurRadius: 4,
                          ),
                        ],
                      ),
                    ),
                    SizedBox(width: compact ? 3 : 4),
                    Icon(routeIcon(route), size: compact ? 12 : 13, color: Colors.white),
                    const SizedBox(width: 3),
                    Text(
                      compact ? api.activeRouteCompactLabel : api.activeRouteShortLabel,
                      style: TextStyle(
                        fontSize: compact ? 10.5 : 11,
                        fontWeight: FontWeight.w800,
                        color: Colors.white,
                      ),
                    ),
                    if (isAuto && !compact) ...[
                      const SizedBox(width: 2),
                      const Icon(Icons.auto_awesome, size: 10, color: Color(0xFFFDE68A)),
                    ],
                    if (pendingOfflineCount > 0) ...[
                      const SizedBox(width: 3),
                      Container(
                        padding: const EdgeInsets.symmetric(horizontal: 4, vertical: 1),
                        decoration: BoxDecoration(
                          color: AppTheme.danger,
                          borderRadius: BorderRadius.circular(10),
                        ),
                        child: Text(
                          '$pendingOfflineCount',
                          style: const TextStyle(
                            color: Colors.white,
                            fontSize: 9.5,
                            fontWeight: FontWeight.w900,
                          ),
                        ),
                      ),
                    ],
                    Icon(
                      Icons.keyboard_arrow_down_rounded,
                      size: compact ? 13 : 14,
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

/// Quick Server Settings & Route Switcher Bottom Sheet (with Cloud/Server Auto-Auth linking).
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
  final authUserCtrl = TextEditingController(text: api.cloudUsername);
  final authPassCtrl = TextEditingController();

  ConnectionMode selectedMode = api.connectionMode;
  bool cloudFallbackEnabled = api.cloudPosEnabled;
  bool testing = false;
  bool saving = false;
  bool authenticating = false;
  bool obscurePass = true;
  bool showAuthForm = !api.hasCloudSession && !api.hasSavedCredentials;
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
                if (mode == ConnectionMode.cloudPos && !api.hasCloudSession && !api.hasSavedCredentials) {
                  showAuthForm = true;
                }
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

        Future<void> runQuickAuth() async {
          final u = authUserCtrl.text.trim();
          final p = authPassCtrl.text;
          final targetCloud = cloudCtrl.text.trim();
          if (u.isEmpty || p.isEmpty) {
            setSheetState(() {
              statusOk = false;
              statusMsg = 'أدخل اسم المستخدم وكلمة المرور لربط جلسة السحابي';
            });
            return;
          }
          if (targetCloud.isEmpty) {
            setSheetState(() {
              statusOk = false;
              statusMsg = 'أدخل رابط السحابي (pos-api) أولاً';
            });
            return;
          }
          setSheetState(() {
            authenticating = true;
            statusMsg = null;
          });
          try {
            await api.saveServerConfig(
              tunnelUrl: tunnelCtrl.text.trim(),
              lanUrl: lanCtrl.text.trim(),
              cloudPosUrl: targetCloud,
              cloudPosEnabled: cloudFallbackEnabled,
              mode: selectedMode,
            );
            await api.loginToServer(
              targetCloud,
              u,
              p,
              forCloudOnly: api.hasSavedCredentials,
            );
            if (!api.hasSavedCredentials) {
              await api.saveCredentials(u, p, forCloudOnly: false);
            }
            if (!ctx.mounted) return;
            setSheetState(() {
              statusOk = true;
              showAuthForm = false;
              authPassCtrl.clear();
              statusMsg = 'تم تفعيل جلسة السحابي وحفظ الدخول التلقائي بنجاح ✓';
            });
            onServerChanged?.call();
          } catch (e) {
            if (!ctx.mounted) return;
            setSheetState(() {
              statusOk = false;
              statusMsg = 'فشل ربط جلسة السحابي: $e';
            });
          } finally {
            if (ctx.mounted) setSheetState(() => authenticating = false);
          }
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
            // If user typed quick auth credentials right before pressing Save & Switch
            if (authUserCtrl.text.trim().isNotEmpty &&
                authPassCtrl.text.isNotEmpty &&
                cloudCtrl.text.trim().isNotEmpty) {
              try {
                await api.loginToServer(
                  cloudCtrl.text.trim(),
                  authUserCtrl.text.trim(),
                  authPassCtrl.text,
                  forCloudOnly: api.hasSavedCredentials,
                );
                if (!api.hasSavedCredentials) {
                  await api.saveCredentials(
                    authUserCtrl.text.trim(),
                    authPassCtrl.text,
                    forCloudOnly: false,
                  );
                }
              } catch (e) {
                if (!ctx.mounted) return;
                setSheetState(() {
                  statusOk = false;
                  statusMsg = 'تم حفظ الخادم لكن فشل تسجيل الدخول للسحابي: $e';
                });
                return;
              }
            }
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
                const SizedBox(height: 10),
                // Session status & one-time auto-login card for Cloud pos-api
                Container(
                  padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 9),
                  decoration: BoxDecoration(
                    color: (api.hasCloudSession ? AppTheme.success : AppTheme.warning).withOpacity(0.09),
                    borderRadius: BorderRadius.circular(12),
                    border: Border.all(
                      color: (api.hasCloudSession ? AppTheme.success : AppTheme.warning).withOpacity(0.45),
                    ),
                  ),
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      Row(
                        children: [
                          Icon(
                            api.hasCloudSession ? Icons.verified_user_rounded : Icons.lock_open_rounded,
                            size: 18,
                            color: api.hasCloudSession ? AppTheme.success : AppTheme.warning,
                          ),
                          const SizedBox(width: 8),
                          Expanded(
                            child: Text(
                              api.hasCloudSession
                                  ? 'جلسة السحابي مفعّلة (تبديل تلقائي بدون إعادة دخول)'
                                  : (api.hasSavedCredentials
                                      ? 'الدخول التلقائي جاهز (سيتم تفعيل السحابي تلقائياً)'
                                      : 'ربط جلسة السحابي مرة واحدة لمنع خطأ «غير مصرح»'),
                              style: TextStyle(
                                fontSize: 11.5,
                                fontWeight: FontWeight.w800,
                                color: api.hasCloudSession ? AppTheme.success : AppTheme.warning,
                              ),
                            ),
                          ),
                          TextButton(
                            style: TextButton.styleFrom(
                              padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 2),
                              minimumSize: Size.zero,
                              tapTargetSize: MaterialTapTargetSize.shrinkWrap,
                            ),
                            onPressed: () => setSheetState(() => showAuthForm = !showAuthForm),
                            child: Text(
                              showAuthForm ? 'إخفاء' : (api.hasCloudSession ? 'تحديث' : 'تفعيل الآن'),
                              style: const TextStyle(fontSize: 11.5, fontWeight: FontWeight.w800),
                            ),
                          ),
                        ],
                      ),
                      if (showAuthForm) ...[
                        const SizedBox(height: 8),
                        Row(
                          children: [
                            Expanded(
                              child: TextField(
                                controller: authUserCtrl,
                                decoration: const InputDecoration(
                                  labelText: 'اسم المستخدم',
                                  isDense: true,
                                  prefixIcon: Icon(Icons.person_outline, size: 18),
                                ),
                              ),
                            ),
                            const SizedBox(width: 8),
                            Expanded(
                              child: TextField(
                                controller: authPassCtrl,
                                obscureText: obscurePass,
                                decoration: InputDecoration(
                                  labelText: 'كلمة المرور',
                                  isDense: true,
                                  prefixIcon: const Icon(Icons.lock_outline, size: 18),
                                  suffixIcon: IconButton(
                                    icon: Icon(obscurePass ? Icons.visibility_off : Icons.visibility, size: 17),
                                    onPressed: () => setSheetState(() => obscurePass = !obscurePass),
                                  ),
                                ),
                              ),
                            ),
                          ],
                        ),
                        const SizedBox(height: 8),
                        SizedBox(
                          width: double.infinity,
                          child: ElevatedButton.icon(
                            style: ElevatedButton.styleFrom(
                              backgroundColor: AppTheme.purple,
                              foregroundColor: Colors.white,
                              padding: const EdgeInsets.symmetric(vertical: 9),
                            ),
                            onPressed: authenticating ? null : runQuickAuth,
                            icon: authenticating
                                ? const SizedBox(
                                    width: 15,
                                    height: 15,
                                    child: CircularProgressIndicator(strokeWidth: 2, color: Colors.white),
                                  )
                                : const Icon(Icons.key_rounded, size: 17),
                            label: Text(
                              authenticating ? 'جاري التفعيل...' : 'تسجيل دخول وربط السحابي تلقائياً',
                              style: const TextStyle(fontSize: 12, fontWeight: FontWeight.w800),
                            ),
                          ),
                        ),
                      ],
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
  authUserCtrl.dispose();
  authPassCtrl.dispose();
}
