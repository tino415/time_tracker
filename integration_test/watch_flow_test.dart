// The Wear OS shell on a real Wear device. Run with `just e2e-watch`.
//
// This replaces the old arrangement, where e2e-watch ran the *phone* flow on the
// watch and was expected to fail on layout. There is a watch shell now, so the
// watch emulator gets a suite that belongs to it.
//
// The peer is a FakeWearBridge: a real exchange needs two paired devices, which
// a single emulator is not. What runs here is everything the watch itself
// decides — rendering at the real screen size, applying a snapshot, and turning
// a tap into a local boundary plus a relay. Actual delivery between two devices
// is in the manual pass.

import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:drift/native.dart';
import 'package:integration_test/integration_test.dart';
import 'package:time_tracker/data/database.dart';
import 'package:time_tracker/data/drift_plan_repository.dart';
import 'package:time_tracker/data/drift_repositories.dart';
import 'package:time_tracker/data/sync_store.dart';
import 'package:time_tracker/data/wear_outbox.dart';
import 'package:time_tracker/data/providers.dart';
import 'package:time_tracker/data/wear_bridge.dart';
import 'package:time_tracker/data/wear_sync.dart';
import 'package:time_tracker/domain/plan_day.dart';
import 'package:time_tracker/domain/wear_protocol.dart';
import 'package:time_tracker/watch/watch_app.dart';

import '../test/support/fake_wear_bridge.dart';
import '../test/support/flow_harness.dart';

/// A switch tile, by the activity it switches to — keyed, because the running
/// activity's name also appears in the hero above it, in the same scroll view.
Finder tile(String syncId) => find.byKey(ValueKey('tile-$syncId'));

/// Tiles arm on first tap and act on the second; a misfire on a wrist is
/// neither visible nor easy to undo.
Future<void> tapTile(WidgetTester tester, Finder finder) async {
  await tester.tap(finder);
  await settle(tester);
  await tester.tap(finder);
  await settle(tester);
}

/// Pump until [ready], or give up and let the assertion that follows report it.
///
/// Needed because a real device has a real database. The watch's first snapshot
/// request is sent from a fire-and-forget retry loop that reads the stored
/// credential version on its way out, so "has it asked yet" is a question about
/// elapsed time rather than about `start()` having returned. Waiting on the
/// condition rather than on a fixed number of frames keeps that explicit — and
/// keeps the test fast when the answer arrives immediately.
Future<void> pumpUntil(
  WidgetTester tester,
  bool Function() ready, {
  Duration timeout = const Duration(seconds: 5),
}) async {
  final deadline = DateTime.now().add(timeout);
  while (!ready() && DateTime.now().isBefore(deadline)) {
    await tester.pump(const Duration(milliseconds: 50));
  }
}

void main() {
  IntegrationTestWidgetsFlutterBinding.ensureInitialized();

  testWidgets('adopts a phone snapshot, then switches and relays', (tester) async {
    final bridge = FakeWearBridge();
    addTearDown(bridge.dispose);

    final db = AppDatabase.forTesting(NativeDatabase.memory());
    addTearDown(db.close);

    await tester.pumpWidget(
      ProviderScope(
        overrides: [
          databaseProvider.overrideWithValue(db),
          wearBridgeProvider.overrideWithValue(bridge),
          isWatchProvider.overrideWithValue(true),
        ],
        child: const WatchApp(),
      ),
    );
    await settle(tester);

    // Nothing until the phone says otherwise.
    expect(find.textContaining('bookmark on the phone'), findsOneWidget);

    // The watch's own sync service, driven by the fake peer.
    final sync = WearSyncService(
      bridge: bridge,
      activities: DriftActivityRepository(db),
      changes: DriftChangeRepository(db),
      plan: DriftPlanRepository(db),
      syncStore: SyncStore(db),
      outbox: WearOutboxStore(db),
      isWatch: true,
    );
    addTearDown(sync.dispose);
    await sync.start();

    await pumpUntil(tester, () => bridge.sent.whereType<SnapshotRequest>().isNotEmpty);
    expect(
      bridge.sent.whereType<SnapshotRequest>(),
      isNotEmpty,
      reason: 'the watch asks the phone for the bookmark set on start',
    );

    // emit + settle rather than receive: this binding happens to use a real
    // clock, but the widget-test one does not, and the difference is not worth
    // depending on.
    bridge.emit(
      const BookmarkSnapshot(
        activities: [
          WearActivity(syncId: 'a', name: 'Deep work', color: '#4F8FEE'),
          WearActivity(syncId: 'b', name: 'Email', color: '#EE7C4F'),
        ],
      ),
    );
    await settle(tester);

    expect(tile('a'), findsOneWidget);
    expect(find.text('nothing tracked'), findsOneWidget);

    // The second bookmark is a scroll away rather than absent: the clock is the
    // first row of this list and opens at the top of the screen, so a round
    // watch face fits it and about one tile. test/watch_flow_test.dart scrolls
    // for the same reason — this is the on-device half of that.
    await tester.scrollUntilVisible(tile('b'), 40);
    expect(tile('b'), findsOneWidget);

    // Back up before tapping, so the tile is on screen to hit and the hero is
    // on screen to read afterwards.
    await tester.scrollUntilVisible(tile('a'), -40);

    // A tap has to do both halves: record locally so the watch is honest with
    // the phone out of range, and relay so the phone converges on the same row.
    await tapTile(tester, tile('a'));

    final rows = await DriftChangeRepository(db).loadChanges();
    expect(rows, hasLength(1));
    expect(bridge.sent.whereType<SwitchRequest>().single.changeSyncId, rows.single.syncId);
    expect(find.text('nothing tracked'), findsNothing);

    // What the phone has planned next: one tap asks, the second starts it with
    // the note and the line, and the tile is gone.
    bridge.emit(
      BookmarkSnapshot(
        activities: const [
          WearActivity(syncId: 'a', name: 'Deep work', color: '#4F8FEE'),
          WearActivity(syncId: 'b', name: 'Email', color: '#EE7C4F'),
        ],
        acceptsPause: true,
        next: [
          WearPlanLine(
            id: 'line-1',
            day: planDayOf(DateTime.now()),
            activity: const WearActivity(syncId: 'w', name: 'Walk', color: '#57A55A'),
            note: 'round the lake',
            minutes: 20,
          ),
        ],
      ),
    );
    await settle(tester);
    final nextTile = find.byKey(const ValueKey('next-line-1'));
    await tester.scrollUntilVisible(nextTile, 40);
    await tester.tap(nextTile);
    await settle(tester);
    expect(find.text('⇅ SWAP'), findsOneWidget);
    await tester.tap(find.byKey(const ValueKey('next-start')));
    await settle(tester);

    final started = (await DriftChangeRepository(db).currentChange())!;
    expect(started.planLineId, 'line-1');
    expect(started.comment, 'round the lake');
    expect(bridge.sent.whereType<SwitchRequest>().last.changeSyncId, started.syncId);
    expect(nextTile, findsNothing);

    // Everything above rendered on the real watch screen without overflowing.
    expect(tester.takeException(), isNull);

    await disposeApp(tester);
  });
}
