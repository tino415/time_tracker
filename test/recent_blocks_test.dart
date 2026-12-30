import 'package:flutter_test/flutter_test.dart';
import 'package:time_tracker/data/database.dart';
import 'package:time_tracker/domain/block.dart';
import 'package:time_tracker/domain/recent_blocks.dart';
import 'package:time_tracker/domain/unsorted.dart';

Activity act(String id, String name) => Activity(
  syncId: id,
  name: name,
  color: '#4F8FEE',
  bookmarked: false,
  aliases: const [],
  version: 1,
  dirty: false,
);

final email = act('email', 'Email');
final standup = act('standup', 'Standup');
final review = act('review', 'Review');
final call = act('call', 'Call');
final unnamed = act(kUnsortedActivityId, kUnsortedName);

/// Blocks newest first from oldest-first (activities, note) entries, the last
/// one running.
List<Block> timeline(List<(List<Activity>, String?)> oldestFirst) {
  final start = DateTime(2026, 11, 30, 8);
  final blocks = <Block>[
    for (var i = 0; i < oldestFirst.length; i++)
      Block(
        change: ActivityChange(
          syncId: 'c$i',
          changedAt: start.add(Duration(minutes: 10 * i)),
          comment: oldestFirst[i].$2,
          version: 1,
          dirty: false,
        ),
        start: start.add(Duration(minutes: 10 * i)),
        end: i + 1 < oldestFirst.length ? start.add(Duration(minutes: 10 * (i + 1))) : null,
        activities: oldestFirst[i].$1,
      ),
  ];
  return blocks.reversed.toList();
}

List<String> ids(List<Block> blocks) => [for (final b in blocks) b.change.syncId];

void main() {
  test('finished blocks come newest first and the running block last', () {
    final blocks = timeline([
      ([review], 'PR 31'),
      ([standup], null),
      ([email], 'reply to X'),
      ([call], 'vendor'),
    ]);

    expect(ids(recentBlocks(blocks)), ['c2', 'c1', 'c0', 'c3']);
  });

  test('each activity and note pair is listed once, at its newest block', () {
    final blocks = timeline([
      ([email], 'reply to X'),
      ([email], 'other'),
      ([review], null),
      ([email], 'reply to X'),
      ([review], ''),
      ([call], null),
    ]);

    expect(ids(recentBlocks(blocks)), ['c4', 'c3', 'c1', 'c5']);
  });

  test('an older block with the running pair is not listed above it', () {
    final blocks = timeline([
      ([call], 'vendor'),
      ([email], null),
      ([call], 'vendor'),
    ]);

    expect(ids(recentBlocks(blocks)), ['c1', 'c2']);
  });

  test('Unnamed and blocks with several activities are left out, running or not', () {
    final blocks = timeline([
      ([email, review], null),
      ([unnamed], null),
      ([standup], null),
      ([unnamed], null),
    ]);

    expect(ids(recentBlocks(blocks)), ['c2']);
  });

  test('at most 10, the running block included', () {
    final many = [
      for (var i = 0; i < 12; i++) ([email], 'note $i'),
    ];
    final blocks = timeline([
      ...many,
      ([call], null),
    ]);

    final recent = recentBlocks(blocks);

    expect(recent.length, 10);
    expect(ids(recent), [for (var i = 11; i >= 3; i--) 'c$i', 'c12']);
  });

  test('every block with the activity and note of a paused one is left out', () {
    final blocks = timeline([
      ([email], 'reply to X'),
      ([email], 'other'),
      ([email], 'reply to X'),
      ([call], 'vendor'),
      ([email], 'reply to X'),
    ]);

    expect(ids(recentBlocks(blocks, paused: [blocks[2]])), ['c3', 'c1']);
  });

  test('nothing to list is an empty list', () {
    expect(recentBlocks(const []), isEmpty);
    expect(
      recentBlocks(
        timeline([
          ([unnamed], null),
        ]),
      ),
      isEmpty,
    );
  });
}
