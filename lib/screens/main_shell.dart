import 'dart:async';
import 'package:flutter/material.dart';
import '../core/api_client.dart';
import '../core/app_theme.dart';
import '../core/notification_service.dart';
import '../core/offline_expense_queue.dart';
import '../core/offline_order_queue.dart';
import '../widgets/store_inbox_view.dart';
import 'add_order_screen.dart';
import 'cash_wallets_screen.dart';
import 'drivers_screen.dart';
import 'expenses_screen.dart';
import 'home_screen.dart';
import 'login_screen.dart';
import 'orders_screen.dart';
import 'sale_screen.dart';
import 'server_settings_screen.dart';
import 'suppliers_screen.dart';

class MainShell extends StatefulWidget {
  const MainShell({super.key});

  @override
  State<MainShell> createState() => _MainShellState();
}

class _MainShellState extends State<MainShell> with WidgetsBindingObserver {
  final GlobalKey<ScaffoldState> _scaffoldKey = GlobalKey<ScaffoldState>();
  int _index = 0;

  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addObserver(this);
    unawaited(ApiClient.instance.resolveBestConnection(allowSubnetScan: true, silent: true).then((_) {
      if (!mounted) return;
      ApiClient.instance.loadShopSettings().then((_) {
        if (mounted) setState(() {});
      });
    }));
    NotificationService.instance.onNotificationTap = (payload) {
      if (payload == 'store_order' && mounted) {
        setState(() => _index = 2);
        StoreInboxController.instance.requestOpenInboxTab();
      }
    };
    ApiClient.instance.startNetworkMonitoring(onBackOnline: _handleBackOnline);
    NotificationService.instance.startPolling();
    OfflineExpenseQueue.instance.startAutoSync();
    OfflineOrderQueue.instance.startAutoSync();
    unawaited(StoreInboxController.instance.refreshPendingCount());
  }

  void _handleBackOnline() {
    if (!ApiClient.instance.isLoggedIn) return;
    if (OfflineOrderQueue.instance.hasPending) {
      unawaited(OfflineOrderQueue.instance.syncAll());
    }
    if (OfflineExpenseQueue.instance.hasPending) {
      unawaited(OfflineExpenseQueue.instance.syncAll());
    }
    unawaited(ApiClient.instance.syncCatalogDelta(silent: true));
    unawaited(StoreInboxController.instance.refreshPendingCount());
  }

  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    if (state == AppLifecycleState.paused || state == AppLifecycleState.detached) {
      ApiClient.instance.setAppPaused(true);
      NotificationService.instance.stopPolling();
      OfflineExpenseQueue.instance.stopAutoSync();
      OfflineOrderQueue.instance.stopAutoSync();
    } else if (state == AppLifecycleState.resumed) {
      ApiClient.instance.setAppPaused(false);
      NotificationService.instance.startPolling();
      OfflineExpenseQueue.instance.startAutoSync();
      OfflineOrderQueue.instance.startAutoSync();
      unawaited(ApiClient.instance.resolveBestConnection(allowSubnetScan: true, silent: true).then((route) {
        if (route != ActiveRouteState.offline) {
          _handleBackOnline();
        }
      }));
    }
  }

  @override
  void dispose() {
    WidgetsBinding.instance.removeObserver(this);
    ApiClient.instance.stopNetworkMonitoring();
    NotificationService.instance.stopPolling();
    OfflineExpenseQueue.instance.stopAutoSync();
    OfflineOrderQueue.instance.stopAutoSync();
    super.dispose();
  }

  Future<void> _logout() async {
    final pendingExp = OfflineExpenseQueue.instance.pendingCount;
    final pendingOrd = OfflineOrderQueue.instance.pendingCount;
    if ((pendingExp > 0 || pendingOrd > 0) && mounted) {
      final parts = <String>[];
      if (pendingOrd > 0) parts.add('$pendingOrd طلبات إنترنت');
      if (pendingExp > 0) parts.add('$pendingExp مصروفات');
      final choice = await showDialog<String>(
        context: context,
        builder: (ctx) => AlertDialog(
          title: const Text('تنبيه: بيانات غير متزامنة'),
          content: Text('لديك ${parts.join(' و ')} محفوظة محلياً ولم تُرفع للخادم بعد. يُنصح بمزامنتها قبل تسجيل الخروج.'),
          actions: [
            TextButton(onPressed: () => Navigator.pop(ctx, 'cancel'), child: const Text('تراجع')),
            OutlinedButton(
              onPressed: () => Navigator.pop(ctx, 'sync'),
              child: const Text('مزامنة الآن'),
            ),
            ElevatedButton(
              style: ElevatedButton.styleFrom(backgroundColor: Colors.red),
              onPressed: () => Navigator.pop(ctx, 'force'),
              child: const Text('خروج رغم ذلك'),
            ),
          ],
        ),
      );
      if (choice == 'sync') {
        if (pendingOrd > 0) await OfflineOrderQueue.instance.syncAll(includeFailed: true);
        if (pendingExp > 0) await OfflineExpenseQueue.instance.syncAll(includeFailed: true);
        if (OfflineOrderQueue.instance.pendingCount > 0 || OfflineExpenseQueue.instance.pendingCount > 0) return;
      } else if (choice != 'force') {
        return;
      }
    }
    NotificationService.instance.stopPolling();
    OfflineExpenseQueue.instance.stopAutoSync();
    OfflineOrderQueue.instance.stopAutoSync();
    await ApiClient.instance.logout();
    if (!mounted) return;
    Navigator.of(context).pushReplacement(MaterialPageRoute(builder: (_) => const LoginScreen()));
  }

  void _openSaleScreen() {
    Navigator.of(context).push(MaterialPageRoute(builder: (_) => const SaleScreen()));
  }

  void _openDriversScreen() {
    Navigator.of(context).push(MaterialPageRoute(builder: (_) => const DriversScreen()));
  }

  void _openServerSettings() {
    Navigator.of(context).push(MaterialPageRoute(builder: (_) => const ServerSettingsScreen()));
  }

  void _openDrawer() {
    _scaffoldKey.currentState?.openDrawer();
  }

  @override
  Widget build(BuildContext context) {
    final api = ApiClient.instance;
    final userName = (api.currentUser?['full_name'] ?? api.currentUser?['username'] ?? 'المدير').toString();

    final pages = [
      HomeScreen(
        onNavigateTab: (i) => setState(() => _index = i),
        onOpenAddOrder: () => setState(() => _index = 1),
        onOpenSale: _openSaleScreen,
        onOpenDrawer: _openDrawer,
        onLogout: _logout,
      ),
      AddOrderScreen(
        embedded: true,
        onOpenDrawer: _openDrawer,
        onOrderCreated: () => setState(() => _index = 2),
      ),
      const OrdersScreen(),
      const ExpensesScreen(),
      const CashWalletsScreen(),
      const SuppliersScreen(),
    ];

    return Scaffold(
      key: _scaffoldKey,
      drawer: Drawer(
        child: SafeArea(
          child: Column(
            children: [
              Container(
                width: double.infinity,
                padding: const EdgeInsets.fromLTRB(16, 20, 16, 18),
                decoration: const BoxDecoration(
                  gradient: LinearGradient(
                    colors: [AppTheme.primary, AppTheme.primaryDark],
                    begin: Alignment.topRight,
                    end: Alignment.bottomLeft,
                  ),
                ),
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Row(
                      children: [
                        Container(
                          width: 46,
                          height: 46,
                          decoration: BoxDecoration(
                            color: Colors.white,
                            borderRadius: BorderRadius.circular(12),
                          ),
                          child: ClipRRect(
                            borderRadius: BorderRadius.circular(12),
                            child: Image.asset('assets/icon.png', fit: BoxFit.cover, errorBuilder: (_, __, ___) => const Icon(Icons.store, color: AppTheme.primary)),
                          ),
                        ),
                        const SizedBox(width: 12),
                        Expanded(
                          child: Column(
                            crossAxisAlignment: CrossAxisAlignment.start,
                            children: [
                              Text(
                                api.shopName,
                                maxLines: 1,
                                overflow: TextOverflow.ellipsis,
                                style: const TextStyle(color: Colors.white, fontWeight: FontWeight.w900, fontSize: 16),
                              ),
                              const SizedBox(height: 2),
                              Text(
                                userName,
                                style: const TextStyle(color: Colors.white70, fontSize: 12.5),
                              ),
                            ],
                          ),
                        ),
                      ],
                    ),
                    const SizedBox(height: 10),
                    ListenableBuilder(
                      listenable: api,
                      builder: (_, __) => Container(
                        padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 4),
                        decoration: BoxDecoration(
                          color: Colors.white.withOpacity(0.18),
                          borderRadius: BorderRadius.circular(20),
                        ),
                        child: Text(
                          '${api.activeRouteLabel}${api.connectionMode == ConnectionMode.auto ? ' • تلقائي' : ''}',
                          style: const TextStyle(color: Colors.white, fontSize: 11, fontWeight: FontWeight.w600),
                        ),
                      ),
                    ),
                  ],
                ),
              ),
              Expanded(
                child: ListView(
                  padding: const EdgeInsets.symmetric(vertical: 8),
                  children: [
                    _drawerItem(
                      icon: Icons.add_shopping_cart,
                      color: AppTheme.primary,
                      title: 'إنشاء طلب إنترنت',
                      subtitle: 'الشاشة الرئيسية لتجهيز طلبات التوصيل',
                      selected: _index == 1,
                      onTap: () {
                        Navigator.pop(context);
                        setState(() => _index = 1);
                      },
                    ),
                    _drawerItem(
                      icon: Icons.local_shipping_outlined,
                      color: Colors.indigo,
                      title: 'طلبات الإنترنت',
                      subtitle: 'متابعة الحالات والطباعة',
                      selected: _index == 2,
                      onTap: () {
                        Navigator.pop(context);
                        setState(() => _index = 2);
                      },
                    ),
                    _drawerItem(
                      icon: Icons.delivery_dining,
                      color: Colors.deepOrange,
                      title: 'المناديب والتسوية',
                      subtitle: 'حسابات المناديب واستلام الطلبات',
                      onTap: () {
                        Navigator.pop(context);
                        _openDriversScreen();
                      },
                    ),
                    const Divider(height: 18),
                    _drawerItem(
                      icon: Icons.receipt_long_outlined,
                      color: Colors.teal,
                      title: 'المصروفات',
                      selected: _index == 3,
                      onTap: () {
                        Navigator.pop(context);
                        setState(() => _index = 3);
                      },
                    ),
                    _drawerItem(
                      icon: Icons.account_balance_wallet_outlined,
                      color: AppTheme.purple,
                      title: 'الصندوق والمحافظ',
                      selected: _index == 4,
                      onTap: () {
                        Navigator.pop(context);
                        setState(() => _index = 4);
                      },
                    ),
                    _drawerItem(
                      icon: Icons.store_mall_directory_outlined,
                      color: Colors.brown,
                      title: 'الموردين والسندات',
                      selected: _index == 5,
                      onTap: () {
                        Navigator.pop(context);
                        setState(() => _index = 5);
                      },
                    ),
                    const Divider(height: 18),
                    const Padding(
                      padding: EdgeInsets.fromLTRB(16, 4, 16, 4),
                      child: Text(
                        'شاشات إضافية',
                        style: TextStyle(fontSize: 11.5, fontWeight: FontWeight.w700, color: Colors.grey),
                      ),
                    ),
                    _drawerItem(
                      icon: Icons.point_of_sale,
                      color: AppTheme.success,
                      title: 'نقطة البيع (شاشة إضافية)',
                      subtitle: 'فواتير البيع المباشر بالمحل',
                      onTap: () {
                        Navigator.pop(context);
                        _openSaleScreen();
                      },
                    ),
                    _drawerItem(
                      icon: Icons.dns_outlined,
                      color: Colors.blueGrey,
                      title: 'إعدادات الاتصال بالخادم',
                      onTap: () {
                        Navigator.pop(context);
                        _openServerSettings();
                      },
                    ),
                  ],
                ),
              ),
              const Divider(height: 1),
              ListTile(
                leading: const Icon(Icons.logout, color: AppTheme.danger),
                title: const Text('تسجيل الخروج', style: TextStyle(color: AppTheme.danger, fontWeight: FontWeight.w700)),
                onTap: () {
                  Navigator.pop(context);
                  _logout();
                },
              ),
            ],
          ),
        ),
      ),
      body: IndexedStack(index: _index, children: pages),
      bottomNavigationBar: BottomNavigationBar(
        currentIndex: _index,
        type: BottomNavigationBarType.fixed,
        selectedFontSize: 11,
        unselectedFontSize: 10.5,
        onTap: (i) => setState(() => _index = i),
        items: const [
          BottomNavigationBarItem(icon: Icon(Icons.dashboard_outlined), activeIcon: Icon(Icons.dashboard), label: 'الرئيسية'),
          BottomNavigationBarItem(icon: Icon(Icons.add_shopping_cart_outlined), activeIcon: Icon(Icons.add_shopping_cart), label: 'إنشاء طلب'),
          BottomNavigationBarItem(icon: Icon(Icons.local_shipping_outlined), activeIcon: Icon(Icons.local_shipping), label: 'الطلبات'),
          BottomNavigationBarItem(icon: Icon(Icons.receipt_long_outlined), activeIcon: Icon(Icons.receipt_long), label: 'المصروفات'),
          BottomNavigationBarItem(icon: Icon(Icons.account_balance_wallet_outlined), activeIcon: Icon(Icons.account_balance_wallet), label: 'الصندوق'),
          BottomNavigationBarItem(icon: Icon(Icons.store_mall_directory_outlined), activeIcon: Icon(Icons.store_mall_directory), label: 'الموردين'),
        ],
      ),
    );
  }

  Widget _drawerItem({
    required IconData icon,
    required Color color,
    required String title,
    String? subtitle,
    bool selected = false,
    required VoidCallback onTap,
  }) {
    return ListTile(
      selected: selected,
      selectedTileColor: AppTheme.primary.withOpacity(0.08),
      leading: CircleAvatar(
        radius: 18,
        backgroundColor: color.withOpacity(0.12),
        child: Icon(icon, color: color, size: 20),
      ),
      title: Text(title, style: TextStyle(fontWeight: selected ? FontWeight.w800 : FontWeight.w600, fontSize: 14)),
      subtitle: subtitle != null ? Text(subtitle, style: const TextStyle(fontSize: 11.5)) : null,
      onTap: onTap,
    );
  }
}
