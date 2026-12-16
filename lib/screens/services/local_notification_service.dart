import 'package:flutter/foundation.dart';
import 'package:flutter_local_notifications/flutter_local_notifications.dart';

/// Shows Android system notifications for events the app's Firestore
/// listener receives. This only works while the app process is alive
/// (foreground or background). It does NOT work when the app is fully
/// closed: that would need FCM push + Cloud Functions (Blaze plan).
class LocalNotificationService {
  LocalNotificationService._();

  static const _channelId = 'municipality_default';
  static final _plugin = FlutterLocalNotificationsPlugin();
  static bool _initialized = false;

  /// Called with the notification's payload when the user taps it.
  static void Function(String? payload)? onTap;

  static AndroidFlutterLocalNotificationsPlugin? get _android =>
      _plugin.resolvePlatformSpecificImplementation<
          AndroidFlutterLocalNotificationsPlugin>();

  /// Initializes the plugin and creates (or renames, for the current
  /// language) the default channel. Safe to call more than once.
  static Future<void> init({
    required String channelName,
    required String channelDescription,
  }) async {
    if (kIsWeb || defaultTargetPlatform != TargetPlatform.android) return;
    try {
      if (!_initialized) {
        await _plugin.initialize(
          settings: const InitializationSettings(
            android: AndroidInitializationSettings('@mipmap/ic_launcher'),
          ),
          onDidReceiveNotificationResponse: (response) =>
              onTap?.call(response.payload),
        );
        _initialized = true;
      }
      await _android?.createNotificationChannel(
        AndroidNotificationChannel(
          _channelId,
          channelName,
          description: channelDescription,
          importance: Importance.high,
        ),
      );
    } catch (e) {
      debugPrint('Local notifications init failed: $e');
    }
  }

  /// Asks for the Android 13+ POST_NOTIFICATIONS permission
  /// (no-op on older Android versions).
  static Future<void> requestPermission() async {
    if (!_initialized) return;
    try {
      await _android?.requestNotificationsPermission();
    } catch (e) {
      debugPrint('Notification permission request failed: $e');
    }
  }

  static Future<void> show({
    required int id,
    required String title,
    required String body,
    required String channelName,
    String? payload,
  }) async {
    if (!_initialized) return;
    try {
      await _plugin.show(
        id: id,
        title: title,
        body: body,
        payload: payload,
        notificationDetails: NotificationDetails(
          android: AndroidNotificationDetails(
            _channelId,
            channelName,
            importance: Importance.high,
            priority: Priority.high,
            styleInformation: BigTextStyleInformation(body),
          ),
        ),
      );
    } catch (e) {
      debugPrint('Showing local notification failed: $e');
    }
  }
}
