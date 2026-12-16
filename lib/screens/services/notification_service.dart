import 'package:cloud_firestore/cloud_firestore.dart';
import 'package:firebase_auth/firebase_auth.dart';
import 'package:uuid/uuid.dart';

class NotificationService {
  static Future<void> send({
    required String uid,
    required String title,
    required String body,
    required String type,
    String? issueId,
  }) async {
    try {
      final id = const Uuid().v4();
      await FirebaseFirestore.instance
          .collection('notifications')
          .doc(id)
          .set({
        'uid': uid,
        'title': title,
        'body': body,
        'type': type,
        'issueId': issueId,
        'isRead': false,
        // Lets the recipient's pop-up listener skip notifications
        // the user created themselves.
        'senderUid': FirebaseAuth.instance.currentUser?.uid,
        'createdAt': FieldValue.serverTimestamp(),
      });
    } catch (_) {
      // Notification failure should never block main flow
    }
  }

  /// Notifies every admin that a citizen reported a new issue.
  static Future<void> notifyAdminsOfNewIssue({
    required String issueId,
    required String issueTitle,
  }) async {
    try {
      final admins = await FirebaseFirestore.instance
          .collection('users')
          .where('role', isEqualTo: 'admin')
          .get();
      for (final admin in admins.docs) {
        await send(
          uid: admin.id,
          title: 'New Issue Reported 🆕',
          body: 'A citizen reported "$issueTitle"',
          type: 'new_issue',
          issueId: issueId,
        );
      }
    } catch (_) {
      // Notification failure should never block main flow
    }
  }
}
