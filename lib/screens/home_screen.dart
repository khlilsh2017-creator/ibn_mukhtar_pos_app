import 'package:flutter/material.dart';
import '../core/api_client.dart';
import '../core/app_theme.dart';
import '../core/formatters.dart';
import '../core/notification_service.dart';
import '../widgets/notifications_sheet.dart';
import '../widgets/server_route_switcher.dart';
import 'drivers_screen.dart';
import 'reservations_screen.dart';
import 'products_screen.dart';
import 'server_settings_screen.dart';

class HomeScreen extends StatefulWidget {
  final ValueChanged<int> onNavigateTab;
  final VoidCallback onOpenAddOrder;
  final VoidCallback? onOpenSale;
  final VoidCallback? onOpenDrawer;
  final VoidCallback onLogout;

  const HomeScreen({
    super.key,
    required this.onNavigateTab,
    required this.onOpenAddOrder,
    this.onOpenSale,
    this.onOpenDrawer,
    required this.onLogout,
  });

  @override
  State<HomeScreen> createState() => _HomeScreenState();
}

class _HomeScreenState extends State<HomeScreen> {
  bool _loading = true;
  String? _error;

  double _todaySalesTotal = 0;
  int _todaySalesCount = 0;
  double _cashBaseTotal = 0;
  double _walletsBaseTotal = 0;
  double _todayExpensesTotal = 0;
  int _activeOnlineOrders = 0;
  int _newOnlineOrders = 0;
  int _shortagesCount = 0;
  List<Map<String, dynamic>> _shortageGroups = [];
  String _shiftLabel = 'غير محددة';
  String _syncLabel = 'متصل';

  @override
  void initState() {
    super.initState();
    _loadDashboard();
  }

  Future<void> _loadDashboard() async {
    setState(() {
      _loading = true;
      _error = null;
    });
    final api = ApiClient.instance;
    final today = Fmt.todayIso();
    NotificationService.instance.refresh(silent: true);
    try {
      final results = await Future.wait([
        api.get('/sales', query: {'from': today, 'to': today, 'limit': 200, 'exclude_online': 1}).catchError((_) => []),
        api.get('/cash').catchError((_) => {}),
        api.get('/wallets').catchError((_) => []),
        api.get('/online-orders', query: {'page': 1, 'limit': 100}).catchError((_) => []),
        api.get('/expenses', query: {'from': today, 'to': today, 'status': 'active', 'limit': 100}).catchError((_) => []),
        api.get('/shifts/current').catchError((_) => {}),
        api.get('/api/sync/status').catchError((_) => {}),
        api.get('/api/shortages/by-supplier').catchError((_) => {}),
      ]);

      final salesList = ApiClient.extractList(results[0]);
      double salesSum = 0;
      for (final s in salesList) {
        if ((s['status'] ?? 'completed').toString() != 'cancelled') {
          salesSum += Fmt.toDouble(s['total_amount'] ?? s['net_total'] ?? s['total']);
        }
      }

      double cashTotal = 0;
      final cashRes = results[1];
      if (cashRes is Map) {
        cashTotal = Fmt.toDouble(
          cashRes['total_cash_base'] ??
              cashRes['totalCashBase'] ??
              cashRes['total_base'] ??
              cashRes['totalBase'] ??
              cashRes['balance'],
        );
        if (cashTotal == 0) {
          final rawBals = cashRes['cash_balances'] ?? cashRes['balances'];
          final Iterable<dynamic> balEntries = rawBals is Map
              ? rawBals.values
              : (rawBals is List ? rawBals : const []);
          for (final b in balEntries) {
            if (b is Map) {
              cashTotal += Fmt.toDouble(
                b['balance_base'] ??
                    b['balance_base_book'] ??
                    b['balance_base_current'] ??
                    b['amount'] ??
                    b['balance'],
              );
            }
          }
        }
      }

      final walletsList = ApiClient.extractList(results[2]);
      double walletsSum = 0;
      for (final w in walletsList) {
        if (w['balances'] is List) {
          for (final b in w['balances']) {
            walletsSum += Fmt.toDouble(b['balance']) * Fmt.toDouble(b['rate_to_base'], 1);
          }
        } else {
          walletsSum += Fmt.toDouble(w['balance']);
        }
      }

      final ordersList = ApiClient.extractList(results[3]);
      int activeOrd = 0;
      int newOrd = 0;
      for (final o in ordersList) {
        final st = (o['status'] ?? '').toString().trim();
        if (st == 'جديد') {
          newOrd++;
          activeOrd++;
        } else if (st == 'مُسند لمندوب' || st == 'قيد التوصيل') {
          activeOrd++;
        }
      }

      final expList = ApiClient.extractList(results[4]);
      double expSum = 0;
      for (final e in expList) {
        if ((e['status'] ?? 'active').toString() != 'cancelled') {
          expSum += Fmt.toDouble(e['amount']);
        }
      }

      String shiftTxt = 'لا توجد وردية مفتوحة';
      final shiftRes = results[5];
      if (shiftRes is Map && (shiftRes['shift'] is Map || shiftRes['id'] != null)) {
        final sh = shiftRes['shift'] is Map ? shiftRes['shift'] : shiftRes;
        shiftTxt = 'وردية #${sh['id'] ?? ''} مفتوحة';
      }

      String syncTxt = ApiClient.instance.activeRouteLabel;
      final syncRes = results[6];
      if (syncRes is Map && syncRes['last_sync_at'] != null) {
        syncTxt = 'آخر مزامنة: ${Fmt.dateShort(syncRes['last_sync_at']).split(' ').last}';
      }

      int shortCount = 0;
      final List<Map<String, dynamic>> shortGroups = [];
      final shortRes = results[7];
      if (shortRes is Map) {
        final rawGroups = shortRes['groups'] ?? shortRes['suppliers'];
        if (rawGroups is List) {
          for (final g in rawGroups) {
            if (g is Map) {
              final gm = Map<String, dynamic>.from(g);
              shortGroups.add(gm);
              if (gm['items'] is List) {
                shortCount += (gm['items'] as List).length;
              }
            }
          }
        }
        if (shortCount == 0) {
          shortCount = Fmt.toInt(shortRes['total_items'] ?? shortRes['count']);
        }
      }

      if (!mounted) return;
      setState(() {
        _todaySalesTotal = salesSum;
        _todaySalesCount = salesList.length;
        _cashBaseTotal = cashTotal;
        _walletsBaseTotal = walletsSum;
        _activeOnlineOrders = activeOrd;
        _newOnlineOrders = newOrd;
        _todayExpensesTotal = expSum;
        _shiftLabel = shiftTxt;
        _syncLabel = syncTxt;
        _shortagesCount = shortCount;
        _shortageGroups = shortGroups;
        _loading = false;
      });
    } catch (e) {
      if (!mounted) return;
      setState(() {
        _error = e.toString();
        _loading = false;
      });
    }
  }

  @override
  Widget build(BuildContext context) {
    final user = ApiClient.instance.currentUser;
    final displayName = (user?['name'] ?? user?['username'] ?? 'المستخدم').toString();

    return Scaffold(
      body: RefreshIndicator(
        onRefresh: _loadDashboard,
        child: CustomScrollView(
          slivers: [
            SliverToBoxAdapter(
              child: Container(
                decoration: const BoxDecoration(
                  gradient: AppTheme.primaryGradient,
                  borderRadius: BorderRadius.vertical(bottom: Radius.circular(26)),
                ),
                padding: EdgeInsets.fromLTRB(16, MediaQuery.of(context).padding.top + 10, 16, 20),
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Row(
                      children: [
                        if (widget.onOpenDrawer != null)
                          IconButton(
                            tooltip: 'القائمة الجانبية',
                            visualDensity: VisualDensity.compact,
                            padding: const EdgeInsets.all(6),
                            constraints: const BoxConstraints(minWidth: 36, minHeight: 36),
                            icon: const Icon(Icons.menu, color: Colors.white),
                            onPressed: widget.onOpenDrawer,
                          ),
                        const SizedBox(width: 4),
                        Expanded(
                          child: Column(
                            crossAxisAlignment: CrossAxisAlignment.start,
                            children: [
                              Text(
                                'أهلاً، $displayName',
                                maxLines: 1,
                                overflow: TextOverflow.ellipsis,
                                style: const TextStyle(color: Colors.white, fontSize: 17, fontWeight: FontWeight.w800),
                              ),
                              ListenableBuilder(
                                listenable: ApiClient.instance,
                                builder: (_, __) => Text(
                                  ApiClient.instance.shopName,
                                  maxLines: 1,
                                  overflow: TextOverflow.ellipsis,
                                  style: const TextStyle(color: Colors.white70, fontSize: 12),
                                ),
                              ),
                            ],
                          ),
                        ),
                        IconTheme(
                          data: const IconThemeData(color: Colors.white),
                          child: Row(
                            mainAxisSize: MainAxisSize.min,
                            children: [
                              const NotificationBellButton(),
                              IconButton(
                                tooltip: 'الوضع الليلي/الفاتح',
                                visualDensity: VisualDensity.compact,
                                padding: const EdgeInsets.all(6),
                                constraints: const BoxConstraints(minWidth: 36, minHeight: 36),
                                icon: Icon(ThemeController.instance.isDark ? Icons.light_mode : Icons.dark_mode),
                                onPressed: () => ThemeController.instance.toggle(),
                              ),
                              IconButton(
                                tooltip: 'إعدادات الاتصال',
                                visualDensity: VisualDensity.compact,
                                padding: const EdgeInsets.all(6),
                                constraints: const BoxConstraints(minWidth: 36, minHeight: 36),
                                icon: const Icon(Icons.settings_ethernet),
                                onPressed: () async {
                                  final changed = await Navigator.of(context).push<bool>(
                                    MaterialPageRoute(builder: (_) => const ServerSettingsScreen()),
                                  );
                                  if (changed == true) _loadDashboard();
                                },
                              ),
                              IconButton(
                                tooltip: 'تسجيل الخروج',
                                visualDensity: VisualDensity.compact,
                                padding: const EdgeInsets.all(6),
                                constraints: const BoxConstraints(minWidth: 36, minHeight: 36),
                                icon: const Icon(Icons.logout),
                                onPressed: widget.onLogout,
                              ),
                            ],
                          ),
                        ),
                      ],
                    ),
                    const SizedBox(height: 12),
                    Wrap(
                      spacing: 8,
                      runSpacing: 6,
                      crossAxisAlignment: WrapCrossAlignment.center,
                      children: [
                        _pillBadge(Icons.schedule, _shiftLabel),
                        ListenableBuilder(
                          listenable: ApiClient.instance,
                          builder: (_, __) {
                            final api = ApiClient.instance;
                            final isCloud = api.activeRoute == ActiveRouteState.cloudPos;
                            final needsAuth = isCloud && !api.hasCloudSession;
                            return Tooltip(
                              message: _syncLabel,
                              child: _pillBadge(
                                ServerRouteChipButton.routeIcon(api.activeRoute),
                                api.activeRouteLabel,
                                showArrow: true,
                                highlightBorder: needsAuth,
                                bgColor: isCloud ? AppTheme.purple.withOpacity(0.72) : null,
                                onTap: () => showServerSwitcherSheet(
                                  context,
                                  onServerChanged: _loadDashboard,
                                ),
                              ),
                            );
                          },
                        ),
                      ],
                    ),
                    const SizedBox(height: 14),
                    Container(
                      padding: const EdgeInsets.all(14),
                      decoration: BoxDecoration(
                        color: Colors.white.withOpacity(0.14),
                        borderRadius: BorderRadius.circular(16),
                      ),
                      child: Row(
                        mainAxisAlignment: MainAxisAlignment.spaceBetween,
                        children: [
                          Column(
                            crossAxisAlignment: CrossAxisAlignment.start,
                            children: [
                              const Text('إجمالي السيولة (صندوق + محافظ)', style: TextStyle(color: Colors.white70, fontSize: 12)),
                              const SizedBox(height: 4),
                              Text(
                                Fmt.money(_cashBaseTotal + _walletsBaseTotal),
                                style: const TextStyle(color: Colors.white, fontSize: 22, fontWeight: FontWeight.w900),
                              ),
                            ],
                          ),
                          ElevatedButton.icon(
                            style: ElevatedButton.styleFrom(
                              backgroundColor: Colors.white,
                              foregroundColor: AppTheme.primary,
                              padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 10),
                            ),
                            onPressed: widget.onOpenAddOrder,
                            icon: const Icon(Icons.add_shopping_cart, size: 18),
                            label: const Text('طلب جديد'),
                          ),
                        ],
                      ),
                    ),
                  ],
                ),
              ),
            ),
            SliverPadding(
              padding: const EdgeInsets.all(14),
              sliver: SliverList(
                delegate: SliverChildListDelegate([
                  if (_error != null)
                    Card(
                      color: AppTheme.danger.withOpacity(0.1),
                      child: Padding(
                        padding: const EdgeInsets.all(12),
                        child: Text(_error!, style: const TextStyle(color: AppTheme.danger)),
                      ),
                    ),
                  if (_loading)
                    const Padding(
                      padding: EdgeInsets.symmetric(vertical: 28),
                      child: Center(child: CircularProgressIndicator()),
                    )
                  else ...[
                    GridView.count(
                      crossAxisCount: 2,
                      shrinkWrap: true,
                      physics: const NeverScrollableScrollPhysics(),
                      crossAxisSpacing: 10,
                      mainAxisSpacing: 10,
                      childAspectRatio: 1.42,
                      children: [
                        _kpiCard('مبيعات اليوم', Fmt.money(_todaySalesTotal), '$_todaySalesCount فاتورة',
                            Icons.point_of_sale, AppTheme.primary, () => widget.onOpenSale?.call()),
                        _kpiCard('طلبات الإنترنت', '$_activeOnlineOrders نشط', '$_newOnlineOrders طلب جديد',
                            Icons.local_shipping_outlined, AppTheme.warning, () => widget.onNavigateTab(2)),
                        _kpiCard('رصيد الصندوق', Fmt.money(_cashBaseTotal), 'النقد المتاح',
                            Icons.payments_outlined, AppTheme.success, () => widget.onNavigateTab(4)),
                        _kpiCard('أرصدة المحافظ', Fmt.money(_walletsBaseTotal), 'المحافظ والبنوك',
                            Icons.account_balance_wallet_outlined, AppTheme.purple, () => widget.onNavigateTab(4)),
                        _kpiCard('مصروفات اليوم', Fmt.money(_todayExpensesTotal), 'المصروفات النشطة',
                            Icons.receipt_long_outlined, AppTheme.danger, () => widget.onNavigateTab(3)),
                        _kpiCard('النواقص والتنبيهات', '$_shortagesCount صنف', 'أصناف تحت الحد',
                            Icons.warning_amber_rounded, AppTheme.accent, _openShortagesSheet),
                      ],
                    ),
                    const SizedBox(height: 16),
                    ListenableBuilder(
                      listenable: NotificationService.instance,
                      builder: (context, _) {
                        final unread = NotificationService.instance.items.where((e) => !e.isRead).take(3).toList();
                        if (unread.isEmpty) return const SizedBox.shrink();
                        return Column(
                          crossAxisAlignment: CrossAxisAlignment.start,
                          children: [
                            Row(
                              mainAxisAlignment: MainAxisAlignment.spaceBetween,
                              children: [
                                const Text('أحدث الإشعارات', style: TextStyle(fontSize: 16, fontWeight: FontWeight.w800)),
                                TextButton(
                                  onPressed: () => NotificationsSheet.open(context),
                                  child: const Text('عرض الكل'),
                                ),
                              ],
                            ),
                            ...unread.map((n) => Card(
                                  child: ListTile(
                                    dense: true,
                                    leading: const CircleAvatar(
                                      radius: 16,
                                      backgroundColor: Color(0xFFE0ECFF),
                                      child: Icon(Icons.notifications_active, size: 16, color: AppTheme.primary),
                                    ),
                                    title: Text(n.title, style: const TextStyle(fontWeight: FontWeight.w700, fontSize: 13)),
                                    subtitle: Text(n.body, maxLines: 1, overflow: TextOverflow.ellipsis),
                                    onTap: () => NotificationsSheet.open(context),
                                  ),
                                )),
                            const SizedBox(height: 12),
                          ],
                        );
                      },
                    ),
                    const Text('الوصول السريع للشاشات', style: TextStyle(fontSize: 16, fontWeight: FontWeight.w800)),
                    const SizedBox(height: 10),
                    GridView.count(
                      crossAxisCount: 2,
                      shrinkWrap: true,
                      physics: const NeverScrollableScrollPhysics(),
                      crossAxisSpacing: 10,
                      mainAxisSpacing: 10,
                      childAspectRatio: 2.15,
                      children: [
                        _actionTile(Icons.add_shopping_cart, AppTheme.primary, 'إنشاء طلب إنترنت', widget.onOpenAddOrder),
                        _actionTile(Icons.local_shipping, AppTheme.purple, 'إدارة الطلبات', () => widget.onNavigateTab(2)),
                        _actionTile(Icons.receipt_long, AppTheme.danger, 'المصروفات', () => widget.onNavigateTab(3)),
                        _actionTile(Icons.account_balance, AppTheme.success, 'الصندوق والمحافظ', () => widget.onNavigateTab(4)),
                        _actionTile(Icons.store_mall_directory_outlined, AppTheme.accent, 'الموردون',
                            () => widget.onNavigateTab(5)),
                        _actionTile(Icons.delivery_dining, Colors.teal, 'المناديب والتسوية',
                            () => Navigator.of(context).push(MaterialPageRoute(builder: (_) => const DriversScreen()))),
                        _actionTile(Icons.point_of_sale, Colors.blueGrey, 'نقطة البيع (إضافية)',
                            () => widget.onOpenSale?.call()),
                        _actionTile(Icons.bookmark_added_outlined, Colors.amber.shade800, 'طلبات الحجز',
                            () => Navigator.of(context).push(MaterialPageRoute(builder: (_) => const ReservationsScreen()))),
                        _actionTile(Icons.inventory_2_outlined, const Color(0xFF16A34A), 'قائمة المنتجات',
                            () => Navigator.of(context).push(MaterialPageRoute(builder: (_) => const ProductsScreen()))),
                      ],
                    ),
                    const SizedBox(height: 20),
                  ],
                ]),
              ),
            ),
          ],
        ),
      ),
    );
  }

  void _openShortagesSheet() {
    showModalBottomSheet(
      context: context,
      isScrollControlled: true,
      shape: const RoundedRectangleBorder(borderRadius: BorderRadius.vertical(top: Radius.circular(22))),
      builder: (ctx) => DraggableScrollableSheet(
        expand: false,
        initialChildSize: 0.78,
        maxChildSize: 0.94,
        builder: (_, scrollCtrl) => Column(
          children: [
            Padding(
              padding: const EdgeInsets.fromLTRB(16, 14, 16, 10),
              child: Row(
                children: [
                  const Icon(Icons.warning_amber_rounded, color: AppTheme.accent),
                  const SizedBox(width: 8),
                  Expanded(
                    child: Text(
                      'النواقص والأصناف تحت الحد ($_shortagesCount صنف)',
                      style: const TextStyle(fontSize: 15.5, fontWeight: FontWeight.w900),
                    ),
                  ),
                  IconButton(icon: const Icon(Icons.close), onPressed: () => Navigator.pop(ctx)),
                ],
              ),
            ),
            const Divider(height: 1),
            Expanded(
              child: _shortageGroups.isEmpty
                  ? Center(
                      child: Column(
                        mainAxisSize: MainAxisSize.min,
                        children: [
                          Icon(Icons.check_circle_outline, size: 52, color: AppTheme.success.withOpacity(0.7)),
                          const SizedBox(height: 8),
                          const Text('لا توجد نواقص حالياً — جميع الأصناف فوق الحد', style: TextStyle(color: Colors.grey)),
                        ],
                      ),
                    )
                  : ListView.builder(
                      controller: scrollCtrl,
                      padding: const EdgeInsets.all(12),
                      itemCount: _shortageGroups.length,
                      itemBuilder: (_, gi) {
                        final grp = _shortageGroups[gi];
                        final supName = (grp['supplier_name'] ?? 'بدون مورد محدد').toString();
                        final items = (grp['items'] is List) ? (grp['items'] as List) : const [];
                        return Card(
                          margin: const EdgeInsets.only(bottom: 10),
                          child: ExpansionTile(
                            initiallyExpanded: gi == 0,
                            leading: CircleAvatar(
                              backgroundColor: AppTheme.accent.withOpacity(0.14),
                              child: const Icon(Icons.inventory_2_outlined, color: AppTheme.accent, size: 18),
                            ),
                            title: Text(supName, style: const TextStyle(fontWeight: FontWeight.w800, fontSize: 14)),
                            subtitle: Text('${items.length} صنف ناقص', style: const TextStyle(fontSize: 12, color: Colors.grey)),
                            children: items.whereType<Map>().map((it) {
                              final stock = Fmt.toDouble(it['stock_quantity']);
                              final minSt = Fmt.toDouble(it['effective_min_stock']);
                              final sugg = Fmt.toDouble(it['suggested_qty']);
                              final isOut = stock <= 0;
                              return ListTile(
                                dense: true,
                                title: Text(
                                  (it['name'] ?? '').toString(),
                                  style: const TextStyle(fontWeight: FontWeight.w700, fontSize: 13),
                                ),
                                subtitle: Text(
                                  'المتوفر: ${Fmt.qty(stock)}  •  الحد الأدنى: ${Fmt.qty(minSt)}  •  المقترح للطلب: ${Fmt.qty(sugg)}',
                                  style: const TextStyle(fontSize: 11.5),
                                ),
                                trailing: Container(
                                  padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 3),
                                  decoration: BoxDecoration(
                                    color: (isOut ? AppTheme.danger : AppTheme.warning).withOpacity(0.14),
                                    borderRadius: BorderRadius.circular(10),
                                  ),
                                  child: Text(
                                    isOut ? 'نافد' : 'منخفض',
                                    style: TextStyle(
                                      fontSize: 11,
                                      fontWeight: FontWeight.w800,
                                      color: isOut ? AppTheme.danger : AppTheme.warning,
                                    ),
                                  ),
                                ),
                              );
                            }).toList(),
                          ),
                        );
                      },
                    ),
            ),
          ],
        ),
      ),
    );
  }

  Widget _pillBadge(
    IconData icon,
    String label, {
    VoidCallback? onTap,
    bool showArrow = false,
    bool highlightBorder = false,
    Color? bgColor,
  }) {
    final child = Container(
      padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 5),
      decoration: BoxDecoration(
        color: bgColor ?? Colors.white.withOpacity(0.18),
        borderRadius: BorderRadius.circular(999),
        border: highlightBorder
            ? Border.all(color: const Color(0xFFFDE047), width: 1.2)
            : (onTap != null ? Border.all(color: Colors.white.withOpacity(0.32)) : null),
      ),
      child: Row(
        mainAxisSize: MainAxisSize.min,
        children: [
          Icon(icon, color: Colors.white, size: 14),
          const SizedBox(width: 5),
          Text(label, style: const TextStyle(color: Colors.white, fontSize: 11.5, fontWeight: FontWeight.w700)),
          if (showArrow) ...[
            const SizedBox(width: 2),
            const Icon(Icons.keyboard_arrow_down_rounded, color: Colors.white70, size: 15),
          ],
        ],
      ),
    );
    if (onTap == null) return child;
    return Material(
      color: Colors.transparent,
      child: InkWell(
        borderRadius: BorderRadius.circular(999),
        onTap: onTap,
        child: child,
      ),
    );
  }

  Widget _kpiCard(String title, String value, String sub, IconData icon, Color color, VoidCallback onTap) {
    return InkWell(
      borderRadius: BorderRadius.circular(16),
      onTap: onTap,
      child: Card(
        margin: EdgeInsets.zero,
        child: Padding(
          padding: const EdgeInsets.all(13),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            mainAxisAlignment: MainAxisAlignment.spaceBetween,
            children: [
              Row(
                children: [
                  Container(
                    padding: const EdgeInsets.all(7),
                    decoration: BoxDecoration(color: color.withOpacity(0.13), borderRadius: BorderRadius.circular(10)),
                    child: Icon(icon, color: color, size: 18),
                  ),
                  const SizedBox(width: 8),
                  Expanded(
                    child: Text(title, maxLines: 1, overflow: TextOverflow.ellipsis,
                        style: const TextStyle(fontSize: 12, fontWeight: FontWeight.w700)),
                  ),
                ],
              ),
              Text(value, maxLines: 1, overflow: TextOverflow.ellipsis,
                  style: TextStyle(fontSize: 19, fontWeight: FontWeight.w900, color: color)),
              Text(sub, maxLines: 1, overflow: TextOverflow.ellipsis,
                  style: TextStyle(fontSize: 11, color: Colors.grey.shade500)),
            ],
          ),
        ),
      ),
    );
  }

  Widget _actionTile(IconData icon, Color color, String title, VoidCallback onTap) {
    return InkWell(
      borderRadius: BorderRadius.circular(14),
      onTap: onTap,
      child: Card(
        margin: EdgeInsets.zero,
        child: Padding(
          padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 10),
          child: Row(
            children: [
              CircleAvatar(
                radius: 18,
                backgroundColor: color.withOpacity(0.13),
                child: Icon(icon, color: color, size: 19),
              ),
              const SizedBox(width: 10),
              Expanded(
                child: Text(title, maxLines: 1, overflow: TextOverflow.ellipsis,
                    style: const TextStyle(fontWeight: FontWeight.w700, fontSize: 13)),
              ),
            ],
          ),
        ),
      ),
    );
  }
}
