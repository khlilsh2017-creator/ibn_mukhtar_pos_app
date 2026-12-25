import 'dart:async';
import 'package:flutter/foundation.dart';
import 'package:flutter_local_notifications/flutter_local_notifications.dart';
import 'api_client.dart';

class AppNotification {
  final String id;
  final String title;
  final String body;
  final String type;
  final String severity;
  final String createdAt;
  bool isRead;

  AppNotification({
    required this.id,
    required this.title,
    required this.body,
    required this.type,
    required this.severity,
    required this.createdAt,
    required this.isRead,
  });

  factory AppNotification.fromMap(Map<String, dynamic> m) {
    final readVal = m['is_read'] ?? m['read'];
    final read = readVal == true || readVal == 1 || readVal == '1';
    return AppNotification(
      id: (m['id'] ?? '').toString(),
      title: (m['title'] ?? 'إشعار جديد').toString(),
      body: (m['body'] ?? m['message'] ?? '').toString(),
      type: (m['type'] ?? 'system').toString(),
      severity: (m['severity'] ?? 'info').toString(),
      createdAt: (m['created_at'] ?? m['createdAt'] ?? '').toString(),
      isRead: read,
    );
  }
}

class NotificationService extends ChangeNotifier {
  NotificationService._();
  static final NotificationService instance = NotificationService._();

  final FlutterLocalNotificationsPlugin _plugin = FlutterLocalNotificationsPlugin();
  final Set<String> _shownLocalIds = {};
  List<AppNotification> _items = [];
  Timer? _timer;
  bool _initialized = false;
  bool _firstFetchDone = false;
  bool _loading = false;

  List<AppNotification> get items => _items;
  bool get loading => _loading;
  int get unreadCount => _items.where((e) => !e.isRead).length;

  Future<void> init() async {
    if (_initialized) return;
    const androidInit = AndroidInitializationSettings('@mipmap/ic_launcher');
    const settings = InitializationSettings(android: androidInit);
    try {
      await _plugin.initialize(settings);
      final androidPlugin =
          _plugin.resolvePlatformSpecificImplementation<AndroidFlutterLocalNotificationsPlugin>();
      await androidPlugin?.requestNotificationsPermission();
    } catch (_) {}
    _initialized = true;
  }

  void startPolling() {
    stopPolling();
    if (!ApiClient.instance.isLoggedIn) return;
    refresh(silent: false);
    _timer = Timer.periodic(const Duration(seconds: 25), (_) {
      if (ApiClient.instance.isLoggedIn) {
        refresh(silent: true);
      }
    });
  }

  void stopPolling() {
    _timer?.cancel();
    _timer = null;
  }

  Future<void> refresh({bool silent = false}) async {
    if (!ApiClient.instance.isLoggedIn) return;
    if (!silent) {
      _loading = true;
      notifyListeners();
    }
    try {
      final res = await ApiClient.instance.get('/api/notifications/feed');
      final list = ApiClient.extractList(res).map(AppNotification.fromMap).toList();

      // Trigger local Android system notifications for brand-new unread items
      for (final n in list) {
        if (!n.isRead && n.id.isNotEmpty && !_shownLocalIds.contains(n.id)) {
          _shownLocalIds.add(n.id);
          if (_firstFetchDone) {
            await _showLocalBanner(n);
          }
        }
      }
      _firstFetchDone = true;
      _items = list;
    } catch (_) {
    } finally {
      _loading = false;
      notifyListeners();
    }
  }

  Future<void> _showLocalBanner(AppNotification n) async {
    try {
      const androidDetails = AndroidNotificationDetails(
        'ibn_mukhtar_pos_alerts',
        'تنبيهات نظام ابن المختار POS',
        channelDescription: 'إشعارات الطلبات الجديدة والنواقص وتحديثات النظام المحاسبي',
        importance: Importance.max,
        priority: Priority.high,
        playSound: true,
        enableVibration: true,
      );
      await _plugin.show(
        n.id.hashCode & 0x7FFFFFFF,
        n.title,
        n.body,
        const NotificationDetails(android: androidDetails),
      );
    } catch (_) {}
  }

  Future<void> markRead(String id) async {
    for (final n in _items) {
      if (n.id == id) n.isRead = true;
    }
    notifyListeners();
    try {
      await ApiClient.instance.post('/api/notifications/read', {'id': id});
    } catch (_) {}
  }

  Future<void> markAllRead() async {
    for (final n in _items) {
      n.isRead = true;
    }
    notifyListeners();
    try {
      await ApiClient.instance.post('/api/notifications/read', {'all': true});
    } catch (_) {}
  }

  Future<void> clearAll() async {
    _items = [];
    notifyListeners();
    try {
      await ApiClient.instance.post('/api/notifications/clear', {});
    } catch (_) {}
  }
}
