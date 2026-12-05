import 'package:cloud_firestore/cloud_firestore.dart';
import 'package:fake_cloud_firestore/fake_cloud_firestore.dart';
import 'package:flutter/material.dart';
import 'package:flutter_screenutil/flutter_screenutil.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:get/get.dart';
import 'package:gps_cielo/core/constants/firestore_paths.dart';
import 'package:gps_cielo/core/data/user_repository.dart';
import 'package:gps_cielo/features/profile/presentation/controllers/profile_controller.dart';
import 'package:gps_cielo/features/profile/presentation/widgets/profile_contact_support_bottom_sheet.dart';

void main() {
  group('Contact Support sheet', () {
    late List<String> sent;

    Future<void> pump(
      WidgetTester tester,
      Future<SupportResult> Function(String) onSend,
    ) async {
      Get.testMode = true;
      tester.view.physicalSize = const Size(1080, 2400);
      tester.view.devicePixelRatio = 2.7;
      addTearDown(tester.view.reset);
      await tester.pumpWidget(
        ScreenUtilInit(
          designSize: const Size(400, 800),
          builder: (_, _) => MaterialApp(
            home: Scaffold(
              body: ProfileContactSupportBottomSheet(onSendMessage: onSend),
            ),
          ),
        ),
      );
    }

    setUp(() => sent = []);

    testWidgets('a short message shows an error and sends nothing', (
      tester,
    ) async {
      await pump(tester, (m) async {
        sent.add(m);
        return const SupportResult(SupportOutcome.sent, 'ok');
      });
      await tester.enterText(
        find.byKey(const ValueKey('support-message')),
        'hi',
      );
      await tester.tap(find.text('Send Message'));
      await tester.pump();
      expect(find.byKey(const ValueKey('support-error')), findsOneWidget);
      expect(
        find.text(
          'Please write at least ${ProfileController.supportMinLength} '
          'characters.',
        ),
        findsOneWidget,
      );
      expect(sent, isEmpty);
      expect(find.byKey(const ValueKey('support-sent')), findsNothing);
    });

    testWidgets('a saved ticket shows the "received" view', (tester) async {
      await pump(tester, (m) async {
        sent.add(m);
        return const SupportResult(
          SupportOutcome.saved,
          'The office will receive it shortly.',
          ticket: 't1',
        );
      });
      await tester.enterText(
        find.byKey(const ValueKey('support-message')),
        '  The map does not load at my address.  ',
      );
      await tester.tap(find.text('Send Message'));
      await tester.pump();
      expect(sent, ['The map does not load at my address.']);
      expect(find.byKey(const ValueKey('support-saved')), findsOneWidget);
      expect(find.byKey(const ValueKey('support-sent')), findsNothing);
      expect(find.text('Message received'), findsOneWidget);
      expect(find.text('The office will receive it shortly.'), findsOneWidget);
      expect(find.byKey(const ValueKey('support-message')), findsNothing);
    });

    testWidgets('a refused ticket keeps the form and says why', (tester) async {
      await pump(
        tester,
        (_) async => const SupportResult(
          SupportOutcome.limited,
          'Please wait a minute before sending another message.',
        ),
      );
      await tester.enterText(
        find.byKey(const ValueKey('support-message')),
        'Another question for the office',
      );
      await tester.tap(find.text('Send Message'));
      await tester.pump();
      expect(find.byKey(const ValueKey('support-error')), findsOneWidget);
      expect(
        find.text('Please wait a minute before sending another message.'),
        findsOneWidget,
      );
      expect(find.byKey(const ValueKey('support-message')), findsOneWidget);
    });
  });

  group('UserRepository.sendSupportTicket (rate limit)', () {
    late FakeFirebaseFirestore db;
    late UserRepository users;

    Future<String> send() => users.sendSupportTicket(
      uid: 'me',
      email: 'me@example.com',
      message: 'Please help me with my address',
    );

    String today() => DateTime.now().toUtc().toIso8601String().substring(0, 10);

    Future<void> seedRate(int count) =>
        db.doc('${FirestorePaths.supportRate}/me').set({
          'lastAt': Timestamp.fromDate(
            DateTime.now().subtract(const Duration(minutes: 5)),
          ),
          'day': today(),
          'count': count,
        });

    setUp(() {
      db = FakeFirebaseFirestore();
      users = UserRepository(firestore: db);
    });

    test('saves a ticket and counts it', () async {
      final id = await send();
      final ticket = await db.doc('${FirestorePaths.supportTickets}/$id').get();
      expect(ticket.get('uid'), 'me');
      expect(ticket.get('emailStatus'), 'pending');
      final rate = await db.doc('${FirestorePaths.supportRate}/me').get();
      expect(rate.get('count'), 1);
    });

    test('a second ticket within a minute is refused', () async {
      await send();
      await expectLater(send(), throwsA(isA<SupportLimitException>()));
      expect(
        (await db.collection(FirestorePaths.supportTickets).get()).size,
        1,
      );
    });

    test('the 5th ticket of the day is saved, the 6th refused', () async {
      await seedRate(4);
      await send();
      expect(
        (await db.doc('${FirestorePaths.supportRate}/me').get()).get('count'),
        5,
      );

      await seedRate(5); // a minute later: only the daily limit is left
      await expectLater(
        send(),
        throwsA(
          isA<SupportLimitException>().having(
            (e) => e.message,
            'message',
            contains('5 messages today'),
          ),
        ),
      );
      expect(
        (await db.collection(FirestorePaths.supportTickets).get()).size,
        1,
      );
    });

    test('yesterday\'s count does not limit today', () async {
      await db.doc('${FirestorePaths.supportRate}/me').set({
        'lastAt': Timestamp.fromDate(
          DateTime.now().subtract(const Duration(days: 1)),
        ),
        'day': '2000-01-01',
        'count': 5,
      });
      await send();
      expect(
        (await db.doc('${FirestorePaths.supportRate}/me').get()).get('count'),
        1,
      );
    });
  });
}
