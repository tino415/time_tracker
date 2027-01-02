// The Wear wire format. Pure — no channels, no database.
//
// Decoding is deliberately forgiving in one direction only: a malformed or
// unknown message is dropped, never thrown, because the peer may be running a
// different build of the app and must not be able to crash this one.

import 'package:flutter_test/flutter_test.dart';
import 'package:time_tracker/domain/wear_protocol.dart';

/// Round-trip through the shape the platform channel actually carries.
WearMessage? roundTrip(WearMessage message) =>
    WearMessage.decode(message.type, message.toPayload());

void main() {
  group('BookmarkSnapshot', () {
    test('round-trips activities and the current block', () {
      final original = BookmarkSnapshot(
        activities: const [
          WearActivity(syncId: 'a', name: 'Deep work', color: '#4F8FEE'),
          WearActivity(syncId: 'b', name: 'Email', color: '#EE7C4F'),
        ],
        current: CurrentBlock(
          changeId: 'c1',
          startedAt: DateTime.fromMillisecondsSinceEpoch(1770000000123),
          activity: const WearActivity(syncId: 'a', name: 'Deep work', color: '#4F8FEE'),
        ),
      );

      final decoded = roundTrip(original) as BookmarkSnapshot;

      expect(decoded.activities, original.activities);
      // The watch reproduces the phone's boundary, so the id and the instant
      // both have to survive exactly — otherwise it invents a second one and
      // its elapsed clock is wrong.
      expect(decoded.current!.changeId, 'c1');
      expect(decoded.current!.startedAt.millisecondsSinceEpoch, 1770000000123);
      expect(decoded.current!.activity.name, 'Deep work');
    });

    test('round-trips the past blocks and the notes of every block', () {
      const email = WearActivity(syncId: 'email', name: 'Email', color: '#3A7BC9');
      const review = WearActivity(syncId: 'review', name: 'Review', color: '#4AA39A');
      final original = BookmarkSnapshot(
        activities: const [],
        current: CurrentBlock(
          changeId: 'c3',
          startedAt: DateTime.fromMillisecondsSinceEpoch(1770000600000),
          activity: const WearActivity(syncId: 'call', name: 'Call', color: '#C9733A'),
          comment: 'vendor',
        ),
        acceptsMerge: true,
        past: [
          PastBlock(
            changeId: 'c2',
            startedAt: DateTime.fromMillisecondsSinceEpoch(1770000300000),
            activities: const [email],
            version: 4,
            comment: 'reply to X',
          ),
          PastBlock(
            changeId: 'c1',
            startedAt: DateTime.fromMillisecondsSinceEpoch(1770000000123),
            activities: const [email, review],
          ),
        ],
      );

      final decoded = roundTrip(original) as BookmarkSnapshot;

      expect(decoded.current!.comment, 'vendor');
      expect([for (final b in decoded.past) b.changeId], ['c2', 'c1']);
      expect(decoded.past[0].startedAt.millisecondsSinceEpoch, 1770000300000);
      expect(decoded.past[0].activities, [email]);
      expect(decoded.past[0].version, 4);
      expect(decoded.past[0].comment, 'reply to X');
      expect(decoded.past[1].startedAt.millisecondsSinceEpoch, 1770000000123);
      expect(decoded.past[1].activities, [email, review]);
      expect(decoded.past[1].version, isNull);
      expect(decoded.past[1].comment, isNull);
      expect(decoded.acceptsMerge, isTrue);
    });

    test('round-trips the paused blocks and the plan of the running one', () {
      const email = WearActivity(syncId: 'email', name: 'Email', color: '#3A7BC9');
      final plannedEnd = DateTime.fromMillisecondsSinceEpoch(1770001800123);
      PastBlock block(String id, int startedAt) => PastBlock(
        changeId: id,
        startedAt: DateTime.fromMillisecondsSinceEpoch(startedAt),
        activities: const [email],
        version: 2,
      );
      final original = BookmarkSnapshot(
        activities: const [],
        current: CurrentBlock(
          changeId: 'c3',
          startedAt: DateTime.fromMillisecondsSinceEpoch(1770000600000),
          activity: email,
          plannedEnd: plannedEnd,
        ),
        acceptsPause: true,
        paused: [
          WearPausedBlock(
            block: block('c1', 1770000000123),
            closedBy: block('c2', 1770000300000),
            plannedEnd: plannedEnd,
          ),
        ],
        pausedComplete: false,
      );

      final decoded = roundTrip(original) as BookmarkSnapshot;

      expect(decoded.current!.plannedEnd, plannedEnd);
      expect(decoded.current!.namesPlan, isTrue);
      expect(decoded.acceptsPause, isTrue);
      expect(decoded.pausedComplete, isFalse);
      expect(decoded.paused!.single.block.changeId, 'c1');
      expect(decoded.paused!.single.closedBy.changeId, 'c2');
      expect(decoded.paused!.single.plannedEnd, plannedEnd);
      expect(decoded.changeIds, {'c1', 'c2', 'c3'});
    });

    test('a snapshot from a build that does not know pauses says nothing about them', () {
      final decoded = BookmarkSnapshot.fromPayload({
        'activities': const [],
        'current': {
          'changeId': 'c1',
          'startedAt': 1770000000123,
          'activity': {'syncId': 'a', 'name': 'Deep work', 'color': '#4F8FEE'},
        },
      });

      expect(decoded.acceptsPause, isFalse);
      expect(decoded.paused, isNull);
      expect(decoded.current!.namesPlan, isFalse);
    });

    test('a list that lost a malformed paused block is not complete', () {
      final decoded = BookmarkSnapshot.fromPayload({
        'activities': const [],
        'paused': ['junk'],
        'pausedComplete': true,
      });

      expect(decoded.paused, isEmpty);
      expect(decoded.pausedComplete, isFalse);
    });

    test('a snapshot from a build without past blocks or notes still parses', () {
      final decoded =
          WearMessage.decode('bookmarks', {
                'activities': [
                  {'syncId': 'a', 'name': 'Deep work', 'color': '#4F8FEE'},
                ],
                'current': {
                  'changeId': 'c1',
                  'startedAt': 1770000000123,
                  'activity': {'syncId': 'a', 'name': 'Deep work', 'color': '#4F8FEE'},
                  'version': 2,
                },
                'credentialVersion': 1,
              })
              as BookmarkSnapshot;

      expect(decoded.activities.single.syncId, 'a');
      expect(decoded.current!.changeId, 'c1');
      expect(decoded.current!.comment, isNull);
      expect(decoded.past, isEmpty);
      expect(decoded.acceptsMerge, isFalse);
      expect(decoded.credentialVersion, 1);
    });

    test('a malformed past block is dropped, the rest survive', () {
      final decoded = BookmarkSnapshot.fromPayload({
        'activities': const [],
        'past': [
          {'changeId': '', 'startedAt': 1, 'activities': const []},
          {'changeId': 'c1', 'startedAt': '1', 'activities': const []},
          'junk',
          {'changeId': 'c2', 'startedAt': 2, 'activities': const []},
        ],
      });

      expect([for (final b in decoded.past) b.changeId], ['c2']);
    });

    test('the tracked activity travels whole, not as an id', () {
      // The phone may be tracking something that is not bookmarked, so it is
      // absent from `activities` — the watch still needs enough to draw it and
      // to give its block a row to point at.
      final decoded =
          roundTrip(
                BookmarkSnapshot(
                  activities: const [],
                  current: CurrentBlock(
                    changeId: 'c1',
                    startedAt: DateTime.fromMillisecondsSinceEpoch(1770000000000),
                    activity: const WearActivity(syncId: 'z', name: 'Ad hoc', color: '#123456'),
                  ),
                ),
              )
              as BookmarkSnapshot;

      expect(decoded.activities, isEmpty);
      expect(decoded.current!.activity.syncId, 'z');
      expect(decoded.current!.activity.color, '#123456');
    });

    test('an absent current block stays absent', () {
      final decoded = roundTrip(const BookmarkSnapshot(activities: [])) as BookmarkSnapshot;

      expect(decoded.activities, isEmpty);
      expect(decoded.current, isNull);
    });

    test('a malformed current block is dropped, the snapshot survives', () {
      final decoded = BookmarkSnapshot.fromPayload({
        'activities': [
          {'syncId': 'a', 'name': 'A', 'color': '#fff'},
        ],
        'current': {'changeId': 'c1'}, // no startedAt, no activity
      });

      expect(decoded.activities, hasLength(1));
      expect(decoded.current, isNull);
    });

    test('malformed activity entries are skipped, the rest survive', () {
      final decoded = BookmarkSnapshot.fromPayload({
        'activities': [
          {'syncId': 'a', 'name': 'Good', 'color': '#4F8FEE'},
          {'syncId': 'b', 'name': 'Missing colour'},
          'not a map',
          {'syncId': '', 'name': 'Empty id', 'color': '#000000'},
        ],
      });

      expect(decoded.activities.map((a) => a.syncId), ['a']);
    });
  });

  group('the plan', () {
    const line = WearPlanLine(
      id: 'line-1',
      day: '2026-02-03',
      activity: WearActivity(syncId: 'a', name: 'Walk', color: '#57A55A'),
      note: 'round the lake',
      minutes: 20,
      startsAt: 750,
      routineLabel: 'Morning · 2 of 3',
    );

    test('survives the wire', () {
      final decoded =
          roundTrip(const BookmarkSnapshot(activities: [], next: [line])) as BookmarkSnapshot;

      final next = decoded.next!.single;
      expect(next.id, 'line-1');
      expect(next.day, '2026-02-03');
      expect(next.activity, line.activity);
      expect(next.note, 'round the lake');
      expect(next.minutes, 20);
      expect(next.startsAt, 750);
      expect(next.routineLabel, 'Morning · 2 of 3');
    });

    test('an empty one is not the same as none', () {
      final empty = roundTrip(const BookmarkSnapshot(activities: [], next: [])) as BookmarkSnapshot;
      final none = roundTrip(const BookmarkSnapshot(activities: [])) as BookmarkSnapshot;
      expect(empty.next, isEmpty);
      expect(none.next, isNull);
    });

    test('a line it cannot read is left out', () {
      final decoded = BookmarkSnapshot.fromPayload({
        'activities': const <Object?>[],
        'next': [
          {...line.toPayload(), 'day': 'someday'},
          {...line.toPayload(), 'activity': null},
          'junk',
          line.toPayload(),
        ],
      });
      expect(decoded.next!.single.id, 'line-1');
    });

    test('the line of a block travels with it, and is not sent when there is none', () {
      final at = DateTime.fromMillisecondsSinceEpoch(1770000000000);
      final requests = [
        (String? id) => SwitchRequest(changeSyncId: 'c', activityId: 'a', at: at, planLineId: id),
        (String? id) =>
            AssignRequest(changeSyncId: 'c', activityId: 'a', version: 2, planLineId: id),
      ];
      for (final request in requests) {
        final sent = switch (roundTrip(request('line-1'))) {
          SwitchRequest(:final planLineId) || AssignRequest(:final planLineId) => planLineId,
          _ => null,
        };
        expect(sent, 'line-1');
        expect(request(null).toPayload(), isNot(contains('planLineId')));
      }
    });

    test('the line of the running block and of a paused one is in the snapshot', () {
      final at = DateTime.fromMillisecondsSinceEpoch(1770000000000);
      final block = PastBlock(changeId: 'p', startedAt: at, activities: [line.activity]);
      final decoded =
          roundTrip(
                BookmarkSnapshot(
                  activities: const [],
                  current: CurrentBlock(
                    changeId: 'c',
                    startedAt: at,
                    activity: line.activity,
                    planLineId: 'line-1',
                  ),
                  paused: [WearPausedBlock(block: block, closedBy: block, planLineId: 'line-2')],
                ),
              )
              as BookmarkSnapshot;
      expect(decoded.current!.planLineId, 'line-1');
      expect(decoded.paused!.single.planLineId, 'line-2');
    });
  });

  group('SwitchRequest', () {
    test('round-trips, keeping the instant exact', () {
      final at = DateTime.fromMillisecondsSinceEpoch(1770000000123);
      final decoded =
          roundTrip(SwitchRequest(changeSyncId: 'change-1', activityId: 'a', at: at))
              as SwitchRequest;

      expect(decoded.changeSyncId, 'change-1');
      expect(decoded.activityId, 'a');
      // Millisecond precision matters: it is the boundary's identity on the
      // timeline, and the phone stores epoch millis.
      expect(decoded.at, at);
      expect(decoded.at.millisecondsSinceEpoch, 1770000000123);
    });

    test('carries the note the new block opens with', () {
      final at = DateTime.fromMillisecondsSinceEpoch(1770000000123);
      final decoded =
          roundTrip(
                SwitchRequest(changeSyncId: 'change-1', activityId: 'a', at: at, comment: 'PR 31'),
              )
              as SwitchRequest;

      expect(decoded.comment, 'PR 31');
    });

    test('carries what a pause and a Back say', () {
      final at = DateTime.fromMillisecondsSinceEpoch(1770000000123);
      final plannedEnd = DateTime.fromMillisecondsSinceEpoch(1770001800123);
      final decoded =
          roundTrip(
                SwitchRequest(
                  changeSyncId: 'change-1',
                  activityId: 'a',
                  at: at,
                  pauses: true,
                  resumes: 'change-0',
                  plannedEnd: plannedEnd,
                  alarmTitle: 'title',
                  alarmBody: 'body',
                ),
              )
              as SwitchRequest;

      expect(decoded.pauses, isTrue);
      expect(decoded.resumes, 'change-0');
      expect(decoded.plannedEnd, plannedEnd);
      expect(decoded.alarmTitle, 'title');
      expect(decoded.alarmBody, 'body');
    });

    test('a switch from a build without pauses pauses nothing and brings nothing back', () {
      final decoded = SwitchRequest.fromPayload({'changeSyncId': 'c', 'activityId': 'a', 'at': 1})!;

      expect(decoded.pauses, isFalse);
      expect(decoded.resumes, isNull);
      expect(decoded.plannedEnd, isNull);
    });

    test('a switch from a build without notes opens with none', () {
      final decoded = SwitchRequest.fromPayload({'changeSyncId': 'c', 'activityId': 'a', 'at': 1});

      expect(decoded!.comment, isNull);
    });

    test('is rejected when any field is missing or the wrong type', () {
      expect(SwitchRequest.fromPayload({'activityId': 'a', 'at': 1}), isNull);
      expect(SwitchRequest.fromPayload({'changeSyncId': 'c', 'at': 1}), isNull);
      expect(SwitchRequest.fromPayload({'changeSyncId': 'c', 'activityId': 'a'}), isNull);
      expect(SwitchRequest.fromPayload({'changeSyncId': '', 'activityId': 'a', 'at': 1}), isNull);
      expect(
        SwitchRequest.fromPayload({'changeSyncId': 'c', 'activityId': 'a', 'at': '1'}),
        isNull,
      );
    });
  });

  group('AssignRequest', () {
    test('round-trips the change, the activity and the version', () {
      final decoded =
          roundTrip(const AssignRequest(changeSyncId: 'change-1', activityId: 'a', version: 7))
              as AssignRequest;

      expect(decoded.changeSyncId, 'change-1');
      expect(decoded.activityId, 'a');
      expect(decoded.version, 7);
    });

    test('is rejected when any field is missing or empty', () {
      expect(AssignRequest.fromPayload({'activityId': 'a', 'version': 1}), isNull);
      expect(AssignRequest.fromPayload({'changeSyncId': 'c', 'version': 1}), isNull);
      expect(
        AssignRequest.fromPayload({'changeSyncId': '', 'activityId': 'a', 'version': 1}),
        isNull,
      );
      expect(
        AssignRequest.fromPayload({'changeSyncId': 'c', 'activityId': '', 'version': 1}),
        isNull,
      );
    });

    test('a payload with no version is rejected rather than guessed at', () {
      // An older peer's correction. Refusing it is the protocol's existing
      // stance on anything it cannot read, and here it is also the safe one: a
      // guessed version is exactly what would let a stale value outrank a newer.
      expect(AssignRequest.fromPayload({'changeSyncId': 'c', 'activityId': 'a'}), isNull);
    });
  });

  group('RetimeRequest', () {
    test('round-trips, keeping the instant exact', () {
      final at = DateTime.fromMillisecondsSinceEpoch(1770000000123);
      final decoded =
          roundTrip(RetimeRequest(changeSyncId: 'change-1', at: at, version: 7)) as RetimeRequest;

      expect(decoded.changeSyncId, 'change-1');
      // Millisecond precision matters for the same reason SwitchRequest's does:
      // it is the boundary's identity on the timeline.
      expect(decoded.at, at);
      expect(decoded.at.millisecondsSinceEpoch, 1770000000123);
      // The version is what lets the receiver adopt this rather than re-apply
      // it, which is what makes replaying one from the outbox safe.
      expect(decoded.version, 7);
    });

    test('is rejected when any field is missing or the wrong type', () {
      expect(RetimeRequest.fromPayload({'at': 1, 'version': 1}), isNull);
      expect(RetimeRequest.fromPayload({'changeSyncId': 'c', 'version': 1}), isNull);
      expect(RetimeRequest.fromPayload({'changeSyncId': '', 'at': 1, 'version': 1}), isNull);
      // A String where an int belongs: a peer on an older or newer build must
      // not be able to crash this one by sending the wrong shape.
      expect(RetimeRequest.fromPayload({'changeSyncId': 'c', 'at': '1', 'version': 1}), isNull);
      expect(RetimeRequest.fromPayload({'changeSyncId': 'c', 'at': 1, 'version': '1'}), isNull);
    });

    test('a payload with no version is rejected rather than guessed at', () {
      expect(RetimeRequest.fromPayload({'changeSyncId': 'c', 'at': 1}), isNull);
    });
  });

  group('MergeRequest', () {
    test('round-trips the boundary and the version', () {
      final decoded =
          roundTrip(const MergeRequest(changeSyncId: 'change-1', version: 7)) as MergeRequest;

      expect(decoded.changeSyncId, 'change-1');
      expect(decoded.version, 7);
    });

    test('is rejected when any field is missing or the wrong type', () {
      expect(WearMessage.decode('merge', {'version': 7}), isNull);
      expect(WearMessage.decode('merge', {'changeSyncId': '', 'version': 7}), isNull);
      expect(WearMessage.decode('merge', {'changeSyncId': 'c'}), isNull);
      expect(WearMessage.decode('merge', {'changeSyncId': 'c', 'version': '7'}), isNull);
    });
  });

  group('decode', () {
    test('SnapshotRequest needs no payload', () {
      expect(WearMessage.decode('snapshot_request', null), isA<SnapshotRequest>());
      expect(roundTrip(const SnapshotRequest()), isA<SnapshotRequest>());
    });

    test('an unknown type is dropped, not thrown', () {
      expect(WearMessage.decode('something_from_the_future', {'a': 1}), isNull);
      expect(WearMessage.decode(null, null), isNull);
      expect(WearMessage.decode(42, {}), isNull);
    });

    test('a malformed switch is dropped rather than half-decoded', () {
      expect(WearMessage.decode('switch', {'activityId': 'a'}), isNull);
    });

    test('a malformed assign is dropped rather than half-decoded', () {
      expect(WearMessage.decode('assign', {'activityId': 'a'}), isNull);
    });

    test('a malformed retime is dropped rather than half-decoded', () {
      expect(WearMessage.decode('retime', {'changeSyncId': 'c'}), isNull);
    });
  });

  group('WearReachability', () {
    test('parses the states the bridge emits', () {
      expect(WearReachability.parse('reachable'), WearReachability.reachable);
      expect(
        WearReachability.parse('pairedButNotReachable'),
        WearReachability.pairedButNotReachable,
      );
      expect(WearReachability.parse('notPaired'), WearReachability.notPaired);
    });

    test('anything unexpected reads as not paired', () {
      // Failing closed matters: claiming reachable when we cannot tell would
      // make the watch show "waiting for the phone…" forever.
      expect(WearReachability.parse(null), WearReachability.notPaired);
      expect(WearReachability.parse('nonsense'), WearReachability.notPaired);
    });
  });
}
