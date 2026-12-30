import 'dart:async';

import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../domain/block.dart';
import 'database.dart';
import 'providers.dart';
import 'repositories.dart';

/// Enough history for the recent list to name ten distinct blocks through a run
/// of repeats, and small enough to re-read on every timeline write.
const newestBlocksReach = 41;

/// The newest blocks, derived from the newest [reach] changes only. Each block's
/// end is the next change's start, so every block in the window is whole.
Future<List<Block>> loadNewestBlocks(
  ChangeRepository changes,
  List<Activity> activities, {
  int reach = newestBlocksReach,
}) async {
  final window = await changes.loadChanges(limit: reach);
  return deriveBlocks(
    changes: window,
    activityIdsByChange: await changes.activityIdsForChanges([for (final c in window) c.syncId]),
    activitiesById: {for (final a in activities) a.syncId: a},
  );
}

/// The watch's recent list and merge tile read this rather than [blocksProvider],
/// whose cost grows with the whole history. Every edit writes its change row, so
/// [ChangeRepository.changeWrites] covers re-pointed and re-noted blocks too.
final newestBlocksProvider = StreamProvider.autoDispose<List<Block>>((ref) async* {
  final changes = ref.watch(changeRepositoryProvider);
  final activities = await ref.watch(activitiesStreamProvider.future);
  yield* reloadedOnWrites(changes, () => loadNewestBlocks(changes, activities));
});

/// What [load] gives now and after every write, one made during a load included.
Stream<T> reloadedOnWrites<T>(ChangeRepository changes, Future<T> Function() load) async* {
  final due = StreamController<void>()..add(null);
  final writes = changes.changeWrites().listen(due.add);
  try {
    await for (final _ in due.stream) {
      yield await load();
    }
  } finally {
    await writes.cancel();
  }
}
