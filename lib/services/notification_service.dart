import 'package:flutter_local_notifications/flutter_local_notifications.dart';
import 'package:timezone/data/latest.dart' as tzdata;
import 'package:timezone/timezone.dart' as tz;

/// Daily reminders: Fajr (time set in Settings) and 9 PM goals reminder.
/// V4: every 30 min from 8 AM to 10 PM "Tumhare X goals baaki hain",
/// and instant "task completed" alerts from the partner.
class NotificationService {
  static final FlutterLocalNotificationsPlugin _plugin = FlutterLocalNotificationsPlugin();
  static bool _ready = false;

  static const _details = NotificationDetails(
    android: AndroidNotificationDetails(
      'duodeen_reminders',
      'DuoDeen reminders',
      channelDescription: 'Fajr and daily goal reminders',
      importance: Importance.high,
      priority: Priority.high,
    ),
  );

  static Future<void> init() async {
    try {
      tzdata.initializeTimeZones();
      const settings = InitializationSettings(
        android: AndroidInitializationSettings('@mipmap/ic_launcher'),
      );
      await _plugin.initialize(settings);
      _ready = true;
    } catch (_) {
      _ready = false;
    }
  }

  static Future<void> requestPermission() async {
    try {
      final android = _plugin.resolvePlatformSpecificImplementation<
          AndroidFlutterLocalNotificationsPlugin>();
      await android?.requestNotificationsPermission();
    } catch (_) {}
  }

  /// Next time (today or tomorrow) at hour:minute, expressed in UTC.
  /// Repeating daily on that UTC time = same local time every day.
  static tz.TZDateTime _next(int hour, int minute) {
    final now = DateTime.now();
    var t = DateTime(now.year, now.month, now.day, hour, minute);
    if (!t.isAfter(now)) t = DateTime(now.year, now.month, now.day + 1, hour, minute);
    return tz.TZDateTime.from(t, tz.UTC);
  }

  static Future<void> scheduleDaily({required String fajrTime}) async {
    if (!_ready) return;
    try {
      final parts = fajrTime.split(':');
      final h = int.tryParse(parts.isNotEmpty ? parts[0] : '') ?? 5;
      final m = int.tryParse(parts.length > 1 ? parts[1] : '') ?? 0;

      await _plugin.cancel(1);
      await _plugin.cancel(2);

      await _plugin.zonedSchedule(
        1,
        'Time for Fajr 🌅',
        'Wake up for Fajr. +5 points are waiting!',
        _next(h, m),
        _details,
        androidScheduleMode: AndroidScheduleMode.inexactAllowWhileIdle,
        matchDateTimeComponents: DateTimeComponents.time,
      );
      await _plugin.zonedSchedule(
        2,
        'Complete your goals ⏳',
        '1 hour left! The daily winner is decided at 10 PM.',
        _next(21, 0),
        _details,
        androidScheduleMode: AndroidScheduleMode.inexactAllowWhileIdle,
        matchDateTimeComponents: DateTimeComponents.time,
      );
    } catch (_) {}
  }

  // ================= V4: 30-MIN GOAL REMINDERS =================
  static const _todayBase = 100; // ids 100..128: today, exact goals count
  static const _dailyBase = 200; // ids 200..228: from tomorrow, repeats daily
  static const _slots = 29; // 08:00, 08:30 … 22:00

  static const _goalDetails = NotificationDetails(
    android: AndroidNotificationDetails(
      'duodeen_goal_reminders',
      'Goal reminders (every 30 min)',
      channelDescription: 'Every 30 minutes from 8 AM to 10 PM: goals left today',
      importance: Importance.high,
      priority: Priority.high,
    ),
  );

  static DateTime _slotTime(DateTime day, int i) =>
      DateTime(day.year, day.month, day.day, 8 + (i * 30) ~/ 60, (i * 30) % 60);

  /// Called whenever my goals change (and when the app opens).
  /// Today's remaining slots show the exact count; from tomorrow on a daily
  /// repeating reminder runs until the app opens again and refreshes the count.
  static Future<void> scheduleGoalReminders({required int goalsLeft, required int totalGoals}) async {
    if (!_ready) return;
    try {
      for (var i = 0; i < _slots; i++) {
        await _plugin.cancel(_todayBase + i);
        await _plugin.cancel(_dailyBase + i);
      }
      final now = DateTime.now();
      final tomorrow = DateTime(now.year, now.month, now.day + 1);

      String? todayBody;
      if (totalGoals == 0) {
        todayBody = 'Tumhare aaj ke goals abhi add nahi huye. Goals add karo 🎯';
      } else if (goalsLeft > 0) {
        todayBody = 'Tumhare $goalsLeft goals baaki hain 💪';
      } // all done → no more reminders today

      for (var i = 0; i < _slots; i++) {
        final t = _slotTime(now, i);
        if (todayBody != null && t.isAfter(now)) {
          await _plugin.zonedSchedule(
            _todayBase + i,
            'Goals reminder ⏳',
            todayBody,
            tz.TZDateTime.from(t, tz.UTC),
            _goalDetails,
            androidScheduleMode: AndroidScheduleMode.inexactAllowWhileIdle,
          );
        }
        await _plugin.zonedSchedule(
          _dailyBase + i,
          'Goals reminder ⏳',
          'Tumhare goals baaki hain. DuoDeen kholo aur complete karo 💪',
          tz.TZDateTime.from(_slotTime(tomorrow, i), tz.UTC),
          _goalDetails,
          androidScheduleMode: AndroidScheduleMode.inexactAllowWhileIdle,
          matchDateTimeComponents: DateTimeComponents.time,
        );
      }
    } catch (_) {}
  }

  // ================= V4: INSTANT ALERTS (task completed) =================
  static int _instantId = 1000;

  static const _alertDetails = NotificationDetails(
    android: AndroidNotificationDetails(
      'duodeen_task_done',
      'Task completed alerts',
      channelDescription: 'When your partner (or team member) completes a task',
      importance: Importance.high,
      priority: Priority.high,
    ),
  );

  static Future<void> showNow(String title, String body) async {
    if (!_ready) return;
    try {
      _instantId = _instantId >= 9000 ? 1000 : _instantId + 1;
      await _plugin.show(_instantId, title, body, _alertDetails);
    } catch (_) {}
  }

  static Future<void> cancelAll() async {
    try {
      await _plugin.cancelAll();
    } catch (_) {}
  }
}
