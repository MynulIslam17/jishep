import 'dart:async';

import 'package:cloud_firestore/cloud_firestore.dart';
import 'package:gps_cielo/core/constants/firestore_paths.dart';
import 'package:gps_cielo/core/models/prayer_round.dart';
import 'package:gps_cielo/core/models/user_model.dart';

/// Reads and writes the `users/{uid}` profile document.
class UserRepository {
  final FirebaseFirestore _db;

  UserRepository({FirebaseFirestore? firestore})
    : _db = firestore ?? FirebaseFirestore.instance;

  DocumentReference<Map<String, dynamic>> _doc(String uid) =>
      _db.doc(FirestorePaths.user(uid));

  Future<UserModel?> getUser(String uid) async {
    final snapshot = await _doc(uid).get();
    if (!snapshot.exists) return null;
    return UserModel.fromFirestore(snapshot);
  }

  Stream<UserModel?> watchUser(String uid) {
    return _doc(uid).snapshots().map(
      (snapshot) => snapshot.exists ? UserModel.fromFirestore(snapshot) : null,
    );
  }

  /// Creates the profile only if it does not exist and returns the stored one.
  Future<UserModel> createUser(UserModel user) {
    final doc = _doc(user.id);
    return _db.runTransaction((transaction) async {
      final snapshot = await transaction.get(doc);
      if (snapshot.exists) return UserModel.fromFirestore(snapshot);

      transaction.set(doc, {
        ...user.toFirestore(),
        'createdAt': FieldValue.serverTimestamp(),
        'updatedAt': FieldValue.serverTimestamp(),
      });
      return user;
    });
  }

  Future<void> updateFields(String uid, Map<String, dynamic> fields) {
    return _doc(uid).set({
      ...fields,
      'updatedAt': FieldValue.serverTimestamp(),
    }, SetOptions(merge: true));
  }

  Future<void> updateLocation({
    required String uid,
    required String address,
    required double latitude,
    required double longitude,
    int? radiusHomes,
  }) {
    return updateFields(uid, {
      'address': address,
      'latitude': latitude,
      'longitude': longitude,
      'radiusHomes': ?radiusHomes,
    });
  }

  /// Saves a small base64 JPEG on the profile document. Firebase Storage is
  /// not used so the project can stay on the free Spark plan.
  Future<void> saveAvatar(String uid, String base64Jpeg) {
    return updateFields(uid, {'avatarBase64': base64Jpeg});
  }

  /// Starts a new prayer round: records its homes ([round]: the same homes
  /// as the round before), closes the previous round, and moves
  /// `prayerCycleStartedAt` to [at]. Prayer history, visits, invitations and
  /// follow-ups are not touched, and no property lookup is made.
  ///
  /// The round documents are written first (so the new round's homes are in
  /// the local cache before the profile changes) but never block the round:
  /// rules deployed before `prayer_rounds` existed deny them, and the
  /// profile update alone still starts the round.
  Future<void> startPrayerRound(
    String uid, {
    required DateTime? previousStart,
    required PrayerRound round,
    DateTime? at,
  }) {
    final start = Timestamp.fromDate(at ?? DateTime.now());
    final rounds = _db.collection(FirestorePaths.userPrayerRounds(uid));
    final batch = _db.batch()
      ..set(rounds.doc(FirestorePaths.roundId(previousStart)), {
        'completedAt': start,
        'updatedAt': FieldValue.serverTimestamp(),
      }, SetOptions(merge: true))
      ..set(rounds.doc(FirestorePaths.roundId(start.toDate())), {
        ...round.toFirestore(),
        'startedAt': start,
        'updatedAt': FieldValue.serverTimestamp(),
      });
    unawaited(batch.commit().catchError((Object _) {}));
    return _doc(uid).set({
      'prayerCycleStartedAt': start,
      'updatedAt': FieldValue.serverTimestamp(),
    }, SetOptions(merge: true));
  }

  /// Deletes the profile and every per-user subcollection document.
  Future<void> deleteUserData(String uid) async {
    await _deleteCollection(FirestorePaths.userHouseholdStatus(uid));
    await _deleteCollection(FirestorePaths.userNotifications(uid));
    // Push-token documents are optional clean-up: rules deployed before
    // `devices` existed deny access, which must not block deletion.
    await _deleteCollection(FirestorePaths.userDevices(uid), optional: true);
    // Prayer history: optional like devices (older deployed rules have no
    // rule for it). Server-written Melissa results are removed by the
    // cleanupDeletedUser function when the account is deleted.
    await _deleteCollection(FirestorePaths.userPrayerLog(uid), optional: true);
    await _deleteCollection(
      FirestorePaths.userPrayerRounds(uid),
      optional: true,
    );
    await _deleteSupportMessages(uid);
    await _doc(uid).delete();
  }

  Future<void> _deleteCollection(String path, {bool optional = false}) async {
    try {
      while (true) {
        final page = await _db.collection(path).limit(400).get();
        if (page.docs.isEmpty) break;
        final batch = _db.batch();
        for (final doc in page.docs) {
          batch.delete(doc.reference);
        }
        await batch.commit();
      }
    } on FirebaseException catch (e) {
      if (!optional || e.code != 'permission-denied') rethrow;
    }
  }

  /// The user's own Contact Support tickets and older messages.
  Future<void> _deleteSupportMessages(String uid) async {
    await _deleteOwnSupport(FirestorePaths.supportTickets, uid);
    await _deleteOwnSupport(FirestorePaths.supportMessages, uid);
  }

  Future<void> _deleteOwnSupport(String collection, String uid) async {
    final messages = _db.collection(collection).where('uid', isEqualTo: uid);
    try {
      while (true) {
        final page = await messages.limit(400).get();
        if (page.docs.isEmpty) break;
        final batch = _db.batch();
        for (final doc in page.docs) {
          batch.delete(doc.reference);
        }
        await batch.commit();
      }
    } on FirebaseException catch (e) {
      // Rules that predate owner delete must not block account deletion.
      if (e.code != 'permission-denied') rethrow;
    }
  }

  /// Saves a Contact Support ticket (`support_tickets/{id}`). A Cloud
  /// Function emails it to the church office and records the delivery on
  /// the ticket (`emailStatus`). The ticket id is created here, so a retried
  /// tap can never save the same ticket twice; the server's rate limit
  /// (`support_rate/{uid}`: one per minute, five per day) is written in the
  /// same transaction. Throws [SupportLimitException] when over a limit.
  Future<String> sendSupportTicket({
    required String uid,
    required String email,
    required String message,
    String? name,
    String? phone,
    String? subject,
    String? platform,
    String? ticketId,
  }) async {
    final ticket = ticketId == null
        ? _db.collection(FirestorePaths.supportTickets).doc()
        : _db.collection(FirestorePaths.supportTickets).doc(ticketId);
    final rateRef = _db.collection(FirestorePaths.supportRate).doc(uid);
    await _db.runTransaction((tx) async {
      final rate = await tx.get(rateRef);
      final now = DateTime.now().toUtc();
      final today = now.toIso8601String().substring(0, 10);
      final last = rate.data()?['lastAt'];
      final lastAt = last is Timestamp ? last.toDate().toUtc() : null;
      if (lastAt != null && now.difference(lastAt).inSeconds < 65) {
        throw const SupportLimitException(
          'Please wait a minute before sending another message.',
        );
      }
      final sameDay = rate.data()?['day'] == today;
      final count = sameDay ? ((rate.data()?['count'] as num?) ?? 0) : 0;
      if (count >= 5) {
        throw const SupportLimitException(
          "You've sent 5 messages today. Please try again tomorrow, or "
          'email office@gaccchurch.org.',
        );
      }
      String? opt(String? v) =>
          v == null || v.trim().isEmpty ? null : v.trim();
      tx.set(ticket, {
        'uid': uid,
        'email': email,
        'name': ?opt(name),
        'phone': ?opt(phone),
        'subject': ?opt(subject),
        'message': message,
        'platform': ?opt(platform),
        'status': 'open',
        'emailStatus': 'pending',
        'createdAt': FieldValue.serverTimestamp(),
      });
      tx.set(rateRef, {
        'lastAt': FieldValue.serverTimestamp(),
        'day': today,
        'count': count + 1,
      });
    });
    return ticket.id;
  }

  /// The ticket's delivery state as the server records it: `pending`,
  /// `sending`, `sent`, `failed` or `gave_up`. Emits until [timeout], or
  /// until the email was sent or given up.
  Stream<String> watchSupportDelivery(
    String ticketId, {
    Duration timeout = const Duration(seconds: 20),
  }) {
    return _db
        .collection(FirestorePaths.supportTickets)
        .doc(ticketId)
        .snapshots()
        .map((s) => s.data()?['emailStatus']?.toString() ?? 'pending')
        .timeout(timeout, onTimeout: (sink) => sink.close());
  }
}

/// Contact Support refused for spam protection (too soon / too many).
class SupportLimitException implements Exception {
  const SupportLimitException(this.message);

  final String message;

  @override
  String toString() => message;
}
