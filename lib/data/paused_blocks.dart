import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../domain/block.dart';
import '../domain/paused.dart';
import 'database.dart';
import 'newest_blocks.dart';
import 'providers.dart';
import 'repositories.dart';

/// A paused block with the one that closed it.
typedef PausedPair = ({Block paused, Block closedBy});

Future<List<PausedPair>> loadPausedPairs(
  ChangeRepository changes,
  List<Activity> activities,
) async {
  final byId = {for (final a in activities) a.syncId: a};
  final pairs = <PausedPair>[];
  for (final row in await changes.loadPausedBlocks()) {
    final [closedBy, paused] = deriveBlocks(
      changes: [row.change, row.closedBy],
      activityIdsByChange: {
        row.change.syncId: row.activityIds,
        row.closedBy.syncId: row.closedByActivityIds,
      },
      activitiesById: byId,
    );
    if (isPaused(paused)) pairs.add((paused: paused, closedBy: closedBy));
  }
  return pairs;
}

/// What the watch can bring back, newest first. A paused block can be older
/// than everything [newestBlocksProvider] reads, so it is looked up by its mark.
/// The watch cannot start a set, so a block with two activities is left out.
final watchPausedBlocksProvider = StreamProvider.autoDispose<List<Block>>((ref) async* {
  final changes = ref.watch(changeRepositoryProvider);
  final activities = await ref.watch(activitiesStreamProvider.future);

  Future<List<Block>> load() async => [
    for (final (:paused, closedBy: _) in await loadPausedPairs(changes, activities))
      if (paused.activities.length == 1) paused,
  ];

  yield* reloadedOnWrites(changes, load);
});
