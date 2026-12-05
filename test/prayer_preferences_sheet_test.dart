import 'package:flutter/material.dart';
import 'package:flutter_screenutil/flutter_screenutil.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:gps_cielo/core/config/feature_flags.dart';
import 'package:gps_cielo/features/profile/presentation/widgets/profile_prayer_preferences_bottom_sheet.dart';
import 'package:gps_cielo/shared/widgets/inputs/option_chips.dart';

void main() {
  // These tests cover the old `households` path (km range) unless a test
  // turns cell households on; the app default is on.
  setUp(() => FeatureFlags.useCellHouseholds = false);
  tearDown(
    () => FeatureFlags.useCellHouseholds = FeatureFlags.cellHouseholdsDefault,
  );

  Future<void> pumpInline(
    WidgetTester tester, {
    required int initialTarget,
    required int initialRadius,
    required double initialRangeKm,
    required void Function(int, int, double) onSave,
    int availableHomes = 0,
  }) async {
    tester.view.physicalSize = const Size(400, 1400);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.reset);
    await tester.pumpWidget(
      ScreenUtilInit(
        designSize: const Size(400, 1400),
        builder: (_, _) => MaterialApp(
          home: Scaffold(
            body: ProfilePrayerPreferencesBottomSheet(
              initialTarget: initialTarget,
              initialRadius: initialRadius,
              initialRangeKm: initialRangeKm,
              availableHomes: availableHomes,
              onSavePreferences: onSave,
            ),
          ),
        ),
      ),
    );
  }

  group('Homes in my neighborhood: choices follow the homes there are', () {
    setUp(() => FeatureFlags.useCellHouseholds = true);

    testWidgets('1-5 homes: no 5/10 choice, all homes used, setting kept', (
      tester,
    ) async {
      (int, int, double)? saved;
      await pumpInline(
        tester,
        initialTarget: 2,
        initialRadius: 10,
        initialRangeKm: 5,
        availableHomes: 2,
        onSave: (target, homes, km) => saved = (target, homes, km),
      );
      expect(find.byKey(const ValueKey('homes-5')), findsNothing);
      expect(find.byKey(const ValueKey('homes-10')), findsNothing);
      expect(
        find.text('Your neighborhood: all 2 homes within 150 m'),
        findsOneWidget,
      );
      await tester.tap(find.byKey(const ValueKey('goal-1')));
      await tester.pump();
      expect(find.textContaining('all 2 neighbors'), findsOneWidget);
      await tester.tap(find.text('Save Preferences'));
      await tester.pump();
      expect(saved, (1, 10, 5.0), reason: 'the saved count is not changed');
    });

    testWidgets('1 home: "2 a day" is off', (tester) async {
      await pumpInline(
        tester,
        initialTarget: 2,
        initialRadius: 10,
        initialRangeKm: 5,
        availableHomes: 1,
        onSave: (_, _, _) {},
      );
      expect(
        find.text('Your neighborhood: 1 home within 150 m'),
        findsOneWidget,
      );
      await tester.tap(find.byKey(const ValueKey('goal-2')));
      await tester.pump();
      expect(
        find.textContaining('all 1 neighbor in about 1 day'),
        findsOneWidget,
      );
    });

    testWidgets('7 homes: "5 homes" or "All 7 homes"', (tester) async {
      (int, int, double)? saved;
      await pumpInline(
        tester,
        initialTarget: 1,
        initialRadius: 10,
        initialRangeKm: 5,
        availableHomes: 7,
        onSave: (target, homes, km) => saved = (target, homes, km),
      );
      expect(find.byKey(const ValueKey('homes-5')), findsOneWidget);
      expect(find.byKey(const ValueKey('homes-10')), findsOneWidget);
      expect(find.text('All'), findsOneWidget);
      expect(find.text('7 homes'), findsOneWidget);
      expect(find.text('7 homes within 150 m'), findsOneWidget);
      await tester.tap(find.byKey(const ValueKey('homes-5')));
      await tester.pump();
      expect(find.text('5 homes within 150 m'), findsOneWidget);
      await tester.tap(find.text('Save Preferences'));
      await tester.pump();
      expect(saved, (1, 5, 5.0));
    });

    testWidgets('10 homes: "5" or "10"', (tester) async {
      await pumpInline(
        tester,
        initialTarget: 2,
        initialRadius: 10,
        initialRangeKm: 5,
        availableHomes: 10,
        onSave: (_, _, _) {},
      );
      expect(find.text('All'), findsNothing);
      expect(find.text('10'), findsOneWidget);
      expect(find.text('5'), findsOneWidget);
      expect(find.text('10 homes within 150 m'), findsOneWidget);
    });
  });

  testWidgets('saves the daily target, number of households and the range', (
    tester,
  ) async {
    (int, int, double)? saved;
    await pumpInline(
      tester,
      initialTarget: 1,
      initialRadius: 5,
      initialRangeKm: 5,
      onSave: (target, homes, km) => saved = (target, homes, km),
    );

    expect(find.text('Within 5 km'), findsOneWidget);
    expect(find.text('Up to 5 homes within 150 m'), findsOneWidget);

    // Range: 5 km -> 2 km.
    await tester.tap(find.byKey(const ValueKey('range-km-2.0')));
    await tester.pump();
    expect(find.text('Within 2 km'), findsOneWidget);

    // Households: 5 -> 10 (the neighborhood maximum).
    await tester.tap(find.byKey(const ValueKey('homes-10')));
    await tester.pump();
    expect(find.text('Up to 10 homes within 150 m'), findsOneWidget);

    // Goal: 1 -> 2 (the daily prayer limit).
    await tester.tap(find.byKey(const ValueKey('goal-2')));
    await tester.pump();
    expect(
      find.text(
        "At 2 a day you'll pray for all 10 neighbors in about 5 days. "
        'Then a new round starts.',
      ),
      findsOneWidget,
    );
    await tester.tap(find.text('Save Preferences'));
    await tester.pump();
    expect(saved, (2, 10, 2.0));
  });

  testWidgets('the households chips stop at 10; old larger sizes open as 10', (
    tester,
  ) async {
    (int, int, double)? saved;
    await pumpInline(
      tester,
      initialTarget: 2,
      initialRadius: 25, // saved by an older version
      initialRangeKm: 5,
      onSave: (target, homes, km) => saved = (target, homes, km),
    );
    expect(find.byKey(const ValueKey('homes-5')), findsOneWidget);
    expect(find.byKey(const ValueKey('homes-10')), findsOneWidget);
    for (final n in [15, 20, 25, 50]) {
      expect(find.byKey(ValueKey('homes-$n')), findsNothing);
    }
    expect(find.text('Up to 10 homes within 150 m'), findsOneWidget);
    await tester.tap(find.text('Save Preferences'));
    await tester.pump();
    expect(saved, (2, 10, 5.0));
  });

  testWidgets('with cell households there is no km range to pick', (
    tester,
  ) async {
    FeatureFlags.useCellHouseholds = true;
    addTearDown(
      () => FeatureFlags.useCellHouseholds = FeatureFlags.cellHouseholdsDefault,
    );
    (int, int, double)? saved;
    await pumpInline(
      tester,
      initialTarget: 2,
      initialRadius: 50,
      initialRangeKm: 2,
      onSave: (target, homes, km) => saved = (target, homes, km),
    );
    expect(find.byKey(const ValueKey('range-km-2.0')), findsNothing);
    expect(find.text('Search range'), findsNothing);
    expect(find.textContaining('km'), findsNothing);
    expect(find.text('Up to 10 homes within 150 m'), findsOneWidget);
    await tester.tap(find.text('Save Preferences'));
    await tester.pump();
    // The stored range is kept as it was.
    expect(saved, (2, 10, 2.0));
  });

  Future<void> openSheet(
    WidgetTester tester, {
    int initialTarget = 2,
    int initialRadius = 10,
    void Function(int, int, double)? onSave,
  }) async {
    tester.view.physicalSize = const Size(1080, 2400);
    tester.view.devicePixelRatio = 2.7;
    addTearDown(tester.view.reset);
    await tester.pumpWidget(
      ScreenUtilInit(
        designSize: const Size(400, 800),
        builder: (_, _) => MaterialApp(
          home: Scaffold(
            body: Builder(
              builder: (context) => Center(
                child: TextButton(
                  onPressed: () => ProfilePrayerPreferencesBottomSheet.show(
                    context,
                    initialTarget: initialTarget,
                    initialRadius: initialRadius,
                    onSavePreferences: onSave ?? (_, _, _) {},
                  ),
                  child: const Text('open'),
                ),
              ),
            ),
          ),
        ),
      ),
    );
    await tester.tap(find.text('open'));
    await tester.pumpAndSettle();
    expect(find.text('Prayer Preferences'), findsOneWidget);
  }

  testWidgets('the close button closes the sheet', (tester) async {
    await openSheet(tester);
    await tester.tap(find.byKey(const ValueKey('prefs-close')));
    await tester.pumpAndSettle();
    expect(find.text('Prayer Preferences'), findsNothing);
  });

  testWidgets('dragging the sheet down closes it', (tester) async {
    await openSheet(tester);
    await tester.fling(
      find.textContaining('How many households would you like to pray'),
      const Offset(0, 600),
      2000,
    );
    await tester.pumpAndSettle();
    expect(find.text('Prayer Preferences'), findsNothing);
  });

  testWidgets('a picked goal survives a rebuild', (tester) async {
    await openSheet(tester);
    await tester.tap(find.byKey(const ValueKey('goal-1')));
    await tester.pump();
    // Rotating / resizing rebuilds the sheet.
    tester.view.physicalSize = const Size(1080, 2300);
    await tester.pumpAndSettle();
    final chip = tester.widget<OptionChips>(
      find.ancestor(
        of: find.byKey(const ValueKey('goal-1')),
        matching: find.byType(OptionChips),
      ),
    );
    expect(chip.selected, 1);
  });

  testWidgets('the sheet stays below the status bar', (tester) async {
    tester.view.padding = const FakeViewPadding(top: 300, bottom: 90);
    addTearDown(tester.view.resetPadding);
    await openSheet(tester);
    final top = tester.getTopLeft(
      find.byType(ProfilePrayerPreferencesBottomSheet),
    );
    expect(top.dy, greaterThanOrEqualTo(300 / 2.7));
  });

  testWidgets('no goal above the daily prayer limit can be picked', (
    tester,
  ) async {
    int? saved;
    await openSheet(tester, onSave: (target, _, _) => saved = target);
    expect(find.text('Up to 10 homes within 150 m'), findsOneWidget);
    expect(find.byKey(const ValueKey('goal-1')), findsOneWidget);
    expect(find.byKey(const ValueKey('goal-2')), findsOneWidget);
    for (final g in [3, 5, 10, 15]) {
      expect(find.byKey(ValueKey('goal-$g')), findsNothing);
    }
    // Every offered goal fits the smallest neighborhood (5 homes).
    expect(find.byKey(const ValueKey('goal-too-big-hint')), findsNothing);

    await tester.tap(find.byKey(const ValueKey('goal-1')));
    await tester.pump();
    await tester.ensureVisible(find.text('Save Preferences'));
    await tester.tap(find.text('Save Preferences'));
    await tester.pump();
    expect(saved, 1);
  });

  testWidgets('a goal saved above the limit opens lowered, with why', (
    tester,
  ) async {
    int? saved;
    await openSheet(
      tester,
      initialTarget: 15,
      onSave: (target, _, _) => saved = target,
    );
    expect(find.byKey(const ValueKey('goal-above-homes')), findsOneWidget);
    expect(
      find.text(
        'Your daily goal is now 2 a day, so it fits the 10 homes in your '
        'neighborhood.',
      ),
      findsOneWidget,
    );
    await tester.ensureVisible(find.text('Save Preferences'));
    await tester.tap(find.text('Save Preferences'));
    await tester.pump();
    expect(saved, 2);
  });
}
