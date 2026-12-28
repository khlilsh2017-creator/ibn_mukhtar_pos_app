import 'dart:async';
import 'package:firebase_core/firebase_core.dart';
import 'package:firebase_messaging/firebase_messaging.dart';
import 'package:flutter/foundation.dart';
import 'package:flutter_local_notifications/flutter_local_notifications.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'api_client.dart';
import '../widgets/store_inbox_view.dart';

@pragma('vm:entry-point')
Future<void> firebaseMessagingBackgroundHandler(RemoteMessage message) async {
  try {
    await Firebase.initializeApp();
  } catch (_) {}
}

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

  static const String _channelId = 'ibn_mukhtar_pos_alerts';
  static const String _channelName = 'تنبيهات إدارة لمسات منزلية';
  static const String _channelDesc = 'إشعارات الطلبات الجديدة والنواقص وتحديثات النظام المحاسبي';
  static const String _storeChannelId = 'ibn_mukhtar_store_orders';
  static const String _storeChannelName = 'طلبات المتجر الإلكتروني';
  static const String _storeChannelDesc = 'تنبيهات فورية عالية الأهمية عند وصول طلبات جديدة من المتجر الإلكتروني';

  void Function(String? payload)? onNotificationTap;

  static const String _kDismissedIdsKey = 'pos_dismissed_notif_ids';
  final FlutterLocalNotificationsPlugin _plugin = FlutterLocalNotificationsPlugin();
  final Set<String> _shownLocalIds = {};
  final Set<String> _dismissedIds = {};
  bool _dismissedLoaded = false;
  List<AppNotification> _items = [];
  Timer? _timer;
  bool _isPolling = false;
  bool _initialized = false;
  bool _firstFetchDone = false;
  bool _loading = false;
  String? _fcmToken;
  bool _fcmRegistered = false;

  List<AppNotification> get items => _items;
  bool get loading => _loading;
  int get unreadCount => _items.where((e) => !e.isRead).length;
  String? get fcmToken => _fcmToken;
  bool get fcmRegistered => _fcmRegistered;

  Future<void> init() async {
    if (_initialized) return;
    const androidInit = AndroidInitializationSettings('@mipmap/ic_launcher');
    const settings = InitializationSettings(android: androidInit);
    try {
      await _plugin.initialize(
        settings,
        onDidReceiveNotificationResponse: (resp) {
          onNotificationTap?.call(resp.payload);
        },
      );
      final androidPlugin =
          _plugin.resolvePlatformSpecificImplementation<AndroidFlutterLocalNotificationsPlugin>();
      await androidPlugin?.requestNotificationsPermission();
      await androidPlugin?.createNotificationChannel(
        const AndroidNotificationChannel(
          _channelId,
          _channelName,
          description: _channelDesc,
          importance: Importance.max,
          playSound: true,
          enableVibration: true,
        ),
      );
      await androidPlugin?.createNotificationChannel(
        const AndroidNotificationChannel(
          _storeChannelId,
          _storeChannelName,
          description: _storeChannelDesc,
          importance: Importance.max,
          playSound: true,
          enableVibration: true,
        ),
      );
    } catch (_) {}

    // Initialize Firebase Cloud Messaging listeners
    try {
      final fcm = FirebaseMessaging.instance;
      await fcm.requestPermission(
        alert: true,
        badge: true,
        sound: true,
        provisional: false,
      );
      await fcm.setForegroundNotificationPresentationOptions(
        alert: true,
        badge: true,
        sound: true,
      );

      FirebaseMessaging.onMessage.listen((RemoteMessage msg) {
        final title = msg.notification?.title ??
            (msg.data['title']?.toString()) ??
            'إدارة لمسات منزلية';
        final body = msg.notification?.body ??
            (msg.data['body']?.toString()) ??
            (msg.data['message']?.toString()) ??
            '';
        final msgId = msg.messageId ?? '${title}_${body}_${DateTime.now().millisecondsSinceEpoch}';
        _showRawBanner(msgId, title, body);
        if (ApiClient.instance.isLoggedIn) {
          refresh(silent: true);
        }
      });

      FirebaseMessaging.onMessageOpenedApp.listen((RemoteMessage msg) {
        final t = (msg.data['type'] ?? '').toString();
        if (t == 'store_order') {
          onNotificationTap?.call('store_order');
        }
        if (ApiClient.instance.isLoggedIn) {
          refresh(silent: true);
        }
      });

      fcm.onTokenRefresh.listen((newToken) {
        _fcmToken = newToken;
        if (ApiClient.instance.isLoggedIn) {
          registerFcmToken(forcedToken: newToken);
        }
      });
    } catch (_) {}

    _initialized = true;
  }

  Future<void> registerFcmToken({String? forcedToken}) async {
    if (!ApiClient.instance.isLoggedIn) return;
    try {
      final token = forcedToken ?? await FirebaseMessaging.instance.getToken();
      if (token == null || token.trim().isEmpty) return;
      _fcmToken = token;
      await ApiClient.instance.post('/api/register-admin-fcm-token', {
        'token': token,
        'device_info': 'Android - إدارة لمسات منزلية',
      });
      _fcmRegistered = true;
      notifyListeners();
    } catch (_) {
      // Non-admin users receive 403 from /api/register-admin-fcm-token; ignore silently.
    }
  }

  Duration get _adaptivePollInterval =>
      ApiClient.instance.activeRoute == ActiveRouteState.lan
          ? const Duration(seconds: 25)
          : const Duration(seconds: 50);

  void _scheduleNextPoll() {
    _timer?.cancel();
    if (!_isPolling || !ApiClient.instance.isLoggedIn) return;
    _timer = Timer(_adaptivePollInterval, () async {
      if (!_isPolling || !ApiClient.instance.isLoggedIn) return;
      await refresh(silent: true);
      _scheduleNextPoll();
    });
  }

  void startPolling() {
    stopPolling();
    if (!ApiClient.instance.isLoggedIn) return;
    _isPolling = true;
    registerFcmToken();
    refresh(silent: false);
    _scheduleNextPoll();
  }

  void stopPolling() {
    _isPolling = false;
    _timer?.cancel();
    _timer = null;
  }

  Future<void> _ensureDismissedLoaded() async {
    if (_dismissedLoaded) return;
    try {
      final prefs = await SharedPreferences.getInstance();
      final saved = prefs.getStringList(_kDismissedIdsKey) ?? const [];
      _dismissedIds.addAll(saved);
    } catch (_) {}
    _dismissedLoaded = true;
  }

  Future<void> _persistDismissedIds() async {
    try {
      final prefs = await SharedPreferences.getInstance();
      final list = _dismissedIds.toList();
      final trimmed = list.length > 500 ? list.sublist(list.length - 500) : list;
      await prefs.setStringList(_kDismissedIdsKey, trimmed);
    } catch (_) {}
  }

  Future<void> refresh({bool silent = false}) async {
    if (!ApiClient.instance.isLoggedIn) return;
    await _ensureDismissedLoaded();
    if (!silent) {
      _loading = true;
      notifyListeners();
    }
    try {
      final res = await ApiClient.instance.get('/api/notifications/feed');
      final list = ApiClient.extractList(res)
          .map(AppNotification.fromMap)
          .where((n) => n.id.isEmpty || !_dismissedIds.contains(n.id))
          .toList();

      // Trigger local Android system notifications for brand-new unread items
      bool sawStoreOrder = false;
      for (final n in list) {
        if (n.type == 'store_order') sawStoreOrder = true;
        if (!n.isRead && n.id.isNotEmpty && !_shownLocalIds.contains(n.id)) {
          _shownLocalIds.add(n.id);
          if (_firstFetchDone) {
            await _showRawBanner(
              n.id,
              n.title,
              n.body,
              isStoreOrder: n.type == 'store_order',
              payload: n.type,
            );
          }
        }
      }
      if (sawStoreOrder) {
        unawaited(StoreInboxController.instance.refreshPendingCount());
      }
      _firstFetchDone = true;
      _items = list;
    } catch (_) {
    } finally {
      _loading = false;
      notifyListeners();
    }
  }

  Future<void> _showRawBanner(
    String key,
    String title,
    String body, {
    bool isStoreOrder = false,
    String? payload,
  }) async {
    try {
      final androidDetails = AndroidNotificationDetails(
        isStoreOrder ? _storeChannelId : _channelId,
        isStoreOrder ? _storeChannelName : _channelName,
        channelDescription: isStoreOrder ? _storeChannelDesc : _channelDesc,
        importance: Importance.max,
        priority: Priority.high,
        playSound: true,
        enableVibration: true,
        ticker: isStoreOrder ? 'طلب متجر إلكتروني جديد' : null,
      );
      await _plugin.show(
        key.hashCode & 0x7FFFFFFF,
        title,
        body,
        NotificationDetails(android: androidDetails),
        payload: payload,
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

  Future<void> dismissOne(String id) async {
    await _ensureDismissedLoaded();
    if (id.isNotEmpty) {
      _dismissedIds.add(id);
      await _persistDismissedIds();
    }
    _items.removeWhere((e) => e.id == id);
    notifyListeners();
    try {
      await ApiClient.instance.post('/api/notifications/read', {'id': id});
    } catch (_) {}
  }

  Future<void> clearAll() async {
    await _ensureDismissedLoaded();
    for (final n in _items) {
      if (n.id.isNotEmpty) _dismissedIds.add(n.id);
    }
    await _persistDismissedIds();
    _items = [];
    notifyListeners();
    try {
      await _plugin.cancelAll();
    } catch (_) {}
    try {
      await ApiClient.instance.post('/api/notifications/clear', {});
    } catch (_) {
      try {
        await ApiClient.instance.post('/api/notifications/read', {'all': true});
      } catch (_) {}
    }
  }
}
