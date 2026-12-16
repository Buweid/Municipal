import 'dart:async';

import 'package:cloud_firestore/cloud_firestore.dart';
import 'package:firebase_auth/firebase_auth.dart';
import 'package:flutter/material.dart';
import 'package:provider/provider.dart';

import '../l10n/app_localizations.dart';
import '../providers/settings_provider.dart';
import '../screens/constants/app_theme.dart';
import '../screens/services/local_notification_service.dart';
import '../screens/shared/notifications_screen.dart';

/// Wraps the app (via MaterialApp.builder) and, while a user is signed in,
/// listens for NEW notifications addressed to them. Broadcasts are already
/// fanned out into one `notifications` doc per recipient, so one listener
/// covers status updates, tasks, new issues and admin broadcasts.
///
/// - Broadcast  -> centered dialog with an OK button.
/// - Others     -> top banner that auto-dismisses after 5 seconds.
/// - Every event also shows an Android system notification.
///
/// The listener is cancelled on sign-out and when this widget is disposed
/// (RestartWidget rebuilds the whole app on a language change).
class NotificationPopupListener extends StatefulWidget {
  final GlobalKey<NavigatorState> navigatorKey;
  final Widget child;

  const NotificationPopupListener({
    super.key,
    required this.navigatorKey,
    required this.child,
  });

  @override
  State<NotificationPopupListener> createState() =>
      _NotificationPopupListenerState();
}

class _NotificationPopupListenerState
    extends State<NotificationPopupListener> {
  static const _bannerDuration = Duration(seconds: 5);

  /// Notifications created more than this long before the listener
  /// started are treated as old, even if Firestore reports them as added
  /// (e.g. when the first snapshot came from an empty local cache).
  static const _clockSkewTolerance = Duration(minutes: 1);

  StreamSubscription<User?>? _authSub;
  StreamSubscription<QuerySnapshot<Map<String, dynamic>>>? _notifSub;
  String? _uid;
  DateTime _listeningSince = DateTime.now();
  bool _primed = false;
  final Set<String> _handled = {};

  OverlayEntry? _banner;
  Timer? _bannerTimer;

  void _onSystemNotificationTap(String? _) => _openNotificationsScreen();

  @override
  void initState() {
    super.initState();
    LocalNotificationService.onTap = _onSystemNotificationTap;
    _authSub = FirebaseAuth.instance.authStateChanges().listen(_onAuthChanged);
  }

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    // Create / rename the Android channel in the current language.
    final l10n = AppLocalizations.of(context);
    if (l10n != null) {
      LocalNotificationService.init(
        channelName: l10n.notifChannelName,
        channelDescription: l10n.notifChannelDescription,
      );
    }
  }

  @override
  void dispose() {
    _authSub?.cancel();
    _stopListening();
    // On a language restart the new listener registers before this one is
    // disposed, so only clear the callback if it is still ours.
    // (Tear-offs of the same method on the same object compare equal.)
    if (LocalNotificationService.onTap == _onSystemNotificationTap) {
      LocalNotificationService.onTap = null;
    }
    super.dispose();
  }

  // ── LISTENER LIFECYCLE ────────────────────────────────────────────
  void _onAuthChanged(User? user) {
    if (user?.uid == _uid) return;
    _stopListening();
    if (user != null) _startListening(user.uid);
  }

  void _startListening(String uid) {
    _uid = uid;
    _listeningSince = DateTime.now();
    _primed = false;
    _handled.clear();
    LocalNotificationService.requestPermission();

    _notifSub = FirebaseFirestore.instance
        .collection('notifications')
        .where('uid', isEqualTo: uid)
        .where('isRead', isEqualTo: false)
        .snapshots()
        .listen(_onSnapshot, onError: (Object e) {
      debugPrint('Notification listener error: $e');
    });
  }

  void _stopListening() {
    _notifSub?.cancel();
    _notifSub = null;
    _uid = null;
    _removeBanner();
  }

  void _onSnapshot(QuerySnapshot<Map<String, dynamic>> snap) {
    // Ignore everything up to and including the first server snapshot:
    // those are notifications that existed before we started listening.
    if (!_primed) {
      if (!snap.metadata.isFromCache) _primed = true;
      return;
    }
    for (final change in snap.docChanges) {
      if (change.type != DocumentChangeType.added) continue;
      if (!_handled.add(change.doc.id)) continue;
      final data = change.doc.data();
      if (data == null || !_isNew(data) || !_shouldShow(data)) continue;
      _present(change.doc.id, data);
    }
  }

  bool _isNew(Map<String, dynamic> data) {
    final createdAt = data['createdAt'];
    // A pending server timestamp means it was just written.
    if (createdAt is! Timestamp) return true;
    return createdAt
        .toDate()
        .isAfter(_listeningSince.subtract(_clockSkewTolerance));
  }

  bool _shouldShow(Map<String, dynamic> data) {
    if (data['senderUid'] != null && data['senderUid'] == _uid) {
      return false; // created by this user themselves
    }
    final settings = context.read<SettingsProvider>();
    switch (data['type']) {
      case 'broadcast':
        return settings.notifBroadcast;
      case 'task_assigned':
        return settings.notifTasks;
      default:
        return settings.notifIssueUpdates;
    }
  }

  // ── PRESENTATION ──────────────────────────────────────────────────
  void _present(String docId, Map<String, dynamic> data) {
    final navContext = widget.navigatorKey.currentContext;
    if (navContext == null) return;
    final l10n = AppLocalizations.of(navContext)!;

    final type = data['type'] as String? ?? '';
    final isBroadcast = type == 'broadcast';
    final title = isBroadcast
        ? (data['title'] as String? ?? l10n.notifBroadcastLabel)
        : _localizedTitle(type, l10n);
    final body = data['body'] as String? ?? '';

    LocalNotificationService.show(
      id: docId.hashCode,
      title: title,
      body: body,
      channelName: l10n.notifChannelName,
      payload: docId,
    );

    if (isBroadcast) {
      _showBroadcastDialog(docId, title, body);
    } else {
      _showBanner(docId, type, title, body);
    }
  }

  String _localizedTitle(String type, AppLocalizations l10n) {
    switch (type) {
      case 'issue_approved':
        return l10n.notifPopupIssueApproved;
      case 'issue_rejected':
        return l10n.notifPopupIssueRejected;
      case 'issue_in_progress':
        return l10n.notifPopupIssueInProgress;
      case 'issue_resolved':
        return l10n.notifPopupIssueResolved;
      case 'task_assigned':
        return l10n.notifPopupTaskAssigned;
      case 'task_accepted':
        return l10n.notifPopupTaskAccepted;
      case 'new_issue':
        return l10n.notifPopupNewIssue;
      default:
        return l10n.notifPopupGeneric;
    }
  }

  void _showBroadcastDialog(String docId, String title, String body) {
    final navContext = widget.navigatorKey.currentContext;
    if (navContext == null) return;
    showDialog<void>(
      context: navContext,
      builder: (ctx) {
        final l10n = AppLocalizations.of(ctx)!;
        return AlertDialog(
          backgroundColor: AppTheme.cardColor(ctx),
          icon: const Icon(Icons.campaign_outlined,
              color: AppTheme.primary, size: 36),
          title: Column(
            children: [
              Text(
                l10n.notifBroadcastLabel,
                style: TextStyle(
                  fontSize: 12,
                  color: AppTheme.textSecondaryColor(ctx),
                ),
              ),
              const SizedBox(height: 4),
              Text(
                title,
                textAlign: TextAlign.center,
                style: TextStyle(color: AppTheme.textPrimaryColor(ctx)),
              ),
            ],
          ),
          content: Text(
            body,
            style: TextStyle(color: AppTheme.textPrimaryColor(ctx)),
          ),
          actions: [
            TextButton(
              onPressed: () => Navigator.of(ctx).pop(),
              child: Text(l10n.ok),
            ),
          ],
        );
      },
    ).then((_) => _markRead(docId));
  }

  void _showBanner(String docId, String type, String title, String body) {
    final overlay = widget.navigatorKey.currentState?.overlay;
    if (overlay == null) return;
    _removeBanner();

    _banner = OverlayEntry(
      builder: (_) => _NotificationBanner(
        icon: _iconFor(type),
        title: title,
        body: body,
        onTap: () {
          _removeBanner();
          _markRead(docId);
          _openNotificationsScreen();
        },
        onDismissed: _removeBanner,
      ),
    );
    overlay.insert(_banner!);
    _bannerTimer = Timer(_bannerDuration, _removeBanner);
  }

  void _removeBanner() {
    _bannerTimer?.cancel();
    _bannerTimer = null;
    _banner?.remove();
    _banner = null;
  }

  IconData _iconFor(String type) {
    switch (type) {
      case 'issue_approved':
        return Icons.check_circle_outline;
      case 'issue_rejected':
        return Icons.cancel_outlined;
      case 'issue_in_progress':
        return Icons.engineering;
      case 'issue_resolved':
        return Icons.task_alt;
      case 'task_assigned':
        return Icons.assignment;
      case 'task_accepted':
        return Icons.assignment_turned_in;
      case 'new_issue':
        return Icons.report_outlined;
      default:
        return Icons.notifications_active_outlined;
    }
  }

  void _openNotificationsScreen() {
    if (FirebaseAuth.instance.currentUser == null) return;
    widget.navigatorKey.currentState?.push(
      MaterialPageRoute(builder: (_) => const NotificationsScreen()),
    );
  }

  Future<void> _markRead(String docId) async {
    try {
      await FirebaseFirestore.instance
          .collection('notifications')
          .doc(docId)
          .update({'isRead': true});
    } catch (e) {
      debugPrint('Failed to mark notification read: $e');
    }
  }

  @override
  Widget build(BuildContext context) => widget.child;
}

// ── BANNER ──────────────────────────────────────────────────────────
class _NotificationBanner extends StatefulWidget {
  final IconData icon;
  final String title;
  final String body;
  final VoidCallback onTap;
  final VoidCallback onDismissed;

  const _NotificationBanner({
    required this.icon,
    required this.title,
    required this.body,
    required this.onTap,
    required this.onDismissed,
  });

  @override
  State<_NotificationBanner> createState() => _NotificationBannerState();
}

class _NotificationBannerState extends State<_NotificationBanner>
    with SingleTickerProviderStateMixin {
  late final AnimationController _controller = AnimationController(
    vsync: this,
    duration: const Duration(milliseconds: 250),
  )..forward();

  @override
  void dispose() {
    _controller.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final l10n = AppLocalizations.of(context)!;
    return Positioned(
      top: 0,
      left: 0,
      right: 0,
      child: SafeArea(
        child: SlideTransition(
          position: Tween(begin: const Offset(0, -1.2), end: Offset.zero)
              .animate(CurvedAnimation(
                  parent: _controller, curve: Curves.easeOut)),
          child: Dismissible(
            key: const ValueKey('notification_banner'),
            direction: DismissDirection.up,
            onDismissed: (_) => widget.onDismissed(),
            child: Padding(
              padding: const EdgeInsets.all(AppTheme.spaceMd),
              child: Material(
                color: AppTheme.cardColor(context),
                elevation: 8,
                borderRadius: BorderRadius.circular(AppTheme.radiusMd),
                child: InkWell(
                  borderRadius: BorderRadius.circular(AppTheme.radiusMd),
                  onTap: widget.onTap,
                  child: Container(
                    padding: const EdgeInsets.all(14),
                    decoration: BoxDecoration(
                      borderRadius:
                          BorderRadius.circular(AppTheme.radiusMd),
                      border:
                          Border.all(color: AppTheme.borderColor(context)),
                    ),
                    child: Row(
                      children: [
                        Container(
                          padding: const EdgeInsets.all(8),
                          decoration: BoxDecoration(
                            color: AppTheme.primary.withValues(alpha: 0.12),
                            shape: BoxShape.circle,
                          ),
                          child: Icon(widget.icon,
                              color: AppTheme.primary, size: 22),
                        ),
                        const SizedBox(width: 12),
                        Expanded(
                          child: Column(
                            crossAxisAlignment: CrossAxisAlignment.start,
                            mainAxisSize: MainAxisSize.min,
                            children: [
                              Text(
                                widget.title,
                                style: TextStyle(
                                  fontWeight: FontWeight.w700,
                                  fontSize: 14,
                                  color: AppTheme.textPrimaryColor(context),
                                ),
                              ),
                              if (widget.body.isNotEmpty) ...[
                                const SizedBox(height: 2),
                                Text(
                                  widget.body,
                                  maxLines: 2,
                                  overflow: TextOverflow.ellipsis,
                                  style: TextStyle(
                                    fontSize: 12,
                                    color:
                                        AppTheme.textSecondaryColor(context),
                                  ),
                                ),
                              ],
                              const SizedBox(height: 4),
                              Text(
                                l10n.notifTapToView,
                                style: const TextStyle(
                                  fontSize: 11,
                                  fontWeight: FontWeight.w600,
                                  color: AppTheme.primary,
                                ),
                              ),
                            ],
                          ),
                        ),
                      ],
                    ),
                  ),
                ),
              ),
            ),
          ),
        ),
      ),
    );
  }
}
