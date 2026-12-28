import 'package:flutter/material.dart';
import '../core/app_theme.dart';
import '../core/formatters.dart';
import '../core/notification_service.dart';

class NotificationBellButton extends StatelessWidget {
  const NotificationBellButton({super.key});

  @override
  Widget build(BuildContext context) {
    return ListenableBuilder(
      listenable: NotificationService.instance,
      builder: (context, _) {
        final count = NotificationService.instance.unreadCount;
        return Stack(
          alignment: Alignment.center,
          children: [
            IconButton(
              tooltip: 'الإشعارات',
              icon: const Icon(Icons.notifications_outlined),
              onPressed: () => NotificationsSheet.open(context),
            ),
            if (count > 0)
              Positioned(
                top: 8,
                left: 8,
                child: IgnorePointer(
                  child: Container(
                    padding: const EdgeInsets.symmetric(horizontal: 5, vertical: 1),
                    decoration: BoxDecoration(
                      color: AppTheme.danger,
                      borderRadius: BorderRadius.circular(999),
                      border: Border.all(color: Colors.white, width: 1.2),
                    ),
                    child: Text(
                      count > 99 ? '99+' : '$count',
                      style: const TextStyle(color: Colors.white, fontSize: 10, fontWeight: FontWeight.w800),
                    ),
                  ),
                ),
              ),
          ],
        );
      },
    );
  }
}

class NotificationsSheet extends StatefulWidget {
  const NotificationsSheet({super.key});

  static void open(BuildContext context) {
    NotificationService.instance.refresh(silent: false);
    showModalBottomSheet(
      context: context,
      isScrollControlled: true,
      shape: const RoundedRectangleBorder(borderRadius: BorderRadius.vertical(top: Radius.circular(22))),
      builder: (_) => SizedBox(
        height: MediaQuery.of(context).size.height * 0.78,
        child: const NotificationsSheet(),
      ),
    );
  }

  @override
  State<NotificationsSheet> createState() => _NotificationsSheetState();
}

class _NotificationsSheetState extends State<NotificationsSheet> {
  bool _onlyUnread = false;

  IconData _iconFor(AppNotification n) {
    if (n.type == 'store_order') return Icons.shopping_bag_rounded;
    final t = '${n.type} ${n.title}'.toLowerCase();
    if (t.contains('order') || t.contains('طلب')) return Icons.local_shipping_outlined;
    if (t.contains('stock') || t.contains('نقص') || t.contains('مخزون')) return Icons.inventory_2_outlined;
    if (t.contains('sale') || t.contains('بيع')) return Icons.point_of_sale;
    if (n.severity == 'danger' || n.severity == 'error') return Icons.error_outline;
    if (n.severity == 'warning') return Icons.warning_amber_rounded;
    return Icons.notifications_active_outlined;
  }

  Color _colorFor(AppNotification n) {
    if (n.type == 'store_order') return const Color(0xFFEA580C);
    switch (n.severity) {
      case 'danger':
      case 'error':
        return AppTheme.danger;
      case 'warning':
        return AppTheme.warning;
      case 'success':
        return AppTheme.success;
      default:
        return AppTheme.primary;
    }
  }

  @override
  Widget build(BuildContext context) {
    return ListenableBuilder(
      listenable: NotificationService.instance,
      builder: (context, _) {
        final svc = NotificationService.instance;
        final list = _onlyUnread ? svc.items.where((e) => !e.isRead).toList() : svc.items;
        return Column(
          children: [
            Container(
              padding: const EdgeInsets.fromLTRB(16, 14, 16, 10),
              decoration: BoxDecoration(
                border: Border(bottom: BorderSide(color: Colors.grey.withOpacity(0.2))),
              ),
              child: Column(
                children: [
                  Row(
                    children: [
                      const Icon(Icons.notifications_active, color: AppTheme.primary),
                      const SizedBox(width: 8),
                      Expanded(
                        child: Text(
                          'مركز الإشعارات (${svc.unreadCount} غير مقروء)',
                          style: const TextStyle(fontSize: 16, fontWeight: FontWeight.w800),
                        ),
                      ),
                      IconButton(
                        tooltip: 'تحديث',
                        icon: const Icon(Icons.refresh),
                        onPressed: () => svc.refresh(),
                      ),
                      IconButton(
                        icon: const Icon(Icons.close),
                        onPressed: () => Navigator.pop(context),
                      ),
                    ],
                  ),
                  const SizedBox(height: 6),
                  Row(
                    children: [
                      ChoiceChip(
                        label: const Text('الكل'),
                        selected: !_onlyUnread,
                        onSelected: (_) => setState(() => _onlyUnread = false),
                      ),
                      const SizedBox(width: 8),
                      ChoiceChip(
                        label: Text('غير المقروءة (${svc.unreadCount})'),
                        selected: _onlyUnread,
                        onSelected: (_) => setState(() => _onlyUnread = true),
                      ),
                      const Spacer(),
                      TextButton(
                        onPressed: svc.unreadCount == 0 ? null : () => svc.markAllRead(),
                        child: const Text('قراءة الكل'),
                      ),
                      TextButton(
                        onPressed: svc.items.isEmpty ? null : () => svc.clearAll(),
                        child: const Text('مسح', style: TextStyle(color: AppTheme.danger)),
                      ),
                    ],
                  ),
                ],
              ),
            ),
            Expanded(
              child: svc.loading && svc.items.isEmpty
                  ? const Center(child: CircularProgressIndicator())
                  : list.isEmpty
                      ? Center(
                          child: Column(
                            mainAxisSize: MainAxisSize.min,
                            children: [
                              Icon(Icons.notifications_off_outlined, size: 52, color: Colors.grey.shade400),
                              const SizedBox(height: 8),
                              Text('لا توجد إشعارات حالياً', style: TextStyle(color: Colors.grey.shade600)),
                            ],
                          ),
                        )
                      : ListView.builder(
                          padding: const EdgeInsets.all(12),
                          itemCount: list.length,
                          itemBuilder: (_, i) {
                            final n = list[i];
                            final color = _colorFor(n);
                            return Dismissible(
                              key: ValueKey('notif_${n.id}_$i'),
                              direction: DismissDirection.endToStart,
                              background: Container(
                                alignment: Alignment.centerLeft,
                                padding: const EdgeInsets.symmetric(horizontal: 20),
                                margin: const EdgeInsets.symmetric(vertical: 4),
                                decoration: BoxDecoration(
                                  color: AppTheme.danger,
                                  borderRadius: BorderRadius.circular(12),
                                ),
                                child: const Icon(Icons.delete_outline, color: Colors.white),
                              ),
                              onDismissed: (_) => svc.dismissOne(n.id),
                              child: Card(
                              color: n.isRead ? null : color.withOpacity(0.06),
                              child: ListTile(
                                onTap: () {
                                  svc.markRead(n.id);
                                  if (n.type == 'store_order') {
                                    Navigator.pop(context);
                                    svc.onNotificationTap?.call('store_order');
                                  }
                                },
                                leading: CircleAvatar(
                                  backgroundColor: color.withOpacity(0.14),
                                  child: Icon(_iconFor(n), color: color, size: 20),
                                ),
                                title: Row(
                                  children: [
                                    Expanded(
                                      child: Text(
                                        n.title,
                                        style: TextStyle(
                                          fontWeight: n.isRead ? FontWeight.w600 : FontWeight.w800,
                                          fontSize: 14,
                                        ),
                                      ),
                                    ),
                                    if (!n.isRead)
                                      Container(
                                        width: 8,
                                        height: 8,
                                        decoration: BoxDecoration(color: color, shape: BoxShape.circle),
                                      ),
                                  ],
                                ),
                                subtitle: Column(
                                  crossAxisAlignment: CrossAxisAlignment.start,
                                  children: [
                                    if (n.body.isNotEmpty) ...[
                                      const SizedBox(height: 3),
                                      Text(n.body, style: const TextStyle(fontSize: 12.5)),
                                    ],
                                    const SizedBox(height: 4),
                                    Text(
                                      Fmt.dateShort(n.createdAt),
                                      style: TextStyle(fontSize: 11, color: Colors.grey.shade500),
                                    ),
                                  ],
                                ),
                              ),
                            ),
                            );
                          },
                        ),
            ),
          ],
        );
      },
    );
  }
}
