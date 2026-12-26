import 'package:flutter/material.dart';
import '../core/api_client.dart';
import '../core/notification_service.dart';
import '../core/offline_expense_queue.dart';
import 'add_order_screen.dart';
import 'cash_wallets_screen.dart';
import 'expenses_screen.dart';
import 'home_screen.dart';
import 'login_screen.dart';
import 'orders_screen.dart';
import 'sale_screen.dart';
import 'suppliers_screen.dart';

class MainShell extends StatefulWidget {
  const MainShell({super.key});

  @override
  State<MainShell> createState() => _MainShellState();
}

class _MainShellState extends State<MainShell> {
  int _index = 0;

  @override
  void initState() {
    super.initState();
    NotificationService.instance.startPolling();
    OfflineExpenseQueue.instance.startAutoSync();
  }

  @override
  void dispose() {
    NotificationService.instance.stopPolling();
    OfflineExpenseQueue.instance.stopAutoSync();
    super.dispose();
  }

  Future<void> _logout() async {
    final pending = OfflineExpenseQueue.instance.pendingCount;
    if (pending > 0 && mounted) {
      final choice = await showDialog<String>(
        context: context,
        builder: (ctx) => AlertDialog(
          title: const Text('تنبيه: مصروفات غير متزامنة'),
          content: Text('لديك $pending مصروفات محفوظة محلياً ولم تُرفع للخادم بعد. يُنصح بمزامنتها قبل تسجيل الخروج.'),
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
        await OfflineExpenseQueue.instance.syncAll(includeFailed: true);
        if (OfflineExpenseQueue.instance.pendingCount > 0) return;
      } else if (choice != 'force') {
        return;
      }
    }
    NotificationService.instance.stopPolling();
    OfflineExpenseQueue.instance.stopAutoSync();
    await ApiClient.instance.logout();
    if (!mounted) return;
    Navigator.of(context).pushReplacement(MaterialPageRoute(builder: (_) => const LoginScreen()));
  }

  void _openAddOrder() {
    Navigator.of(context).push(MaterialPageRoute(builder: (_) => const AddOrderScreen()));
  }

  @override
  Widget build(BuildContext context) {
    final pages = [
      HomeScreen(onNavigateTab: (i) => setState(() => _index = i), onOpenAddOrder: _openAddOrder, onLogout: _logout),
      const SaleScreen(),
      const OrdersScreen(),
      const ExpensesScreen(),
      const CashWalletsScreen(),
      const SuppliersScreen(),
    ];

    return Scaffold(
      body: IndexedStack(index: _index, children: pages),
      bottomNavigationBar: BottomNavigationBar(
        currentIndex: _index,
        type: BottomNavigationBarType.fixed,
        selectedFontSize: 11,
        unselectedFontSize: 10.5,
        onTap: (i) => setState(() => _index = i),
        items: const [
          BottomNavigationBarItem(icon: Icon(Icons.dashboard_outlined), activeIcon: Icon(Icons.dashboard), label: 'الرئيسية'),
          BottomNavigationBarItem(icon: Icon(Icons.point_of_sale_outlined), activeIcon: Icon(Icons.point_of_sale), label: 'البيع'),
          BottomNavigationBarItem(icon: Icon(Icons.local_shipping_outlined), activeIcon: Icon(Icons.local_shipping), label: 'الطلبات'),
          BottomNavigationBarItem(icon: Icon(Icons.receipt_long_outlined), activeIcon: Icon(Icons.receipt_long), label: 'المصروفات'),
          BottomNavigationBarItem(icon: Icon(Icons.account_balance_wallet_outlined), activeIcon: Icon(Icons.account_balance_wallet), label: 'الصندوق'),
          BottomNavigationBarItem(icon: Icon(Icons.store_mall_directory_outlined), activeIcon: Icon(Icons.store_mall_directory), label: 'الموردين'),
        ],
      ),
    );
  }
}
