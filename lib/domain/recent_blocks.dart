import 'block.dart';
import 'unsorted.dart';

/// The blocks the watch offers to go back to: newest first, each activity and
/// note pair once, and the running block last, where restarting it is in reach
/// without being the first row. "start now" covers Unnamed, and the watch
/// cannot start a set, so neither is listed. Nor is anything with the activity
/// and note of a [paused] block, which has a row of its own above these.
List<Block> recentBlocks(List<Block> newestFirst, {List<Block> paused = const [], int limit = 10}) {
  if (newestFirst.isEmpty || limit <= 0) return const [];

  final running = newestFirst.first;
  final waiting = {for (final block in paused.where(_canResume)) _pairOf(block)};
  final runningListed =
      running.isOpen && _canResume(running) && !waiting.contains(_pairOf(running));
  final finished = running.isOpen ? newestFirst.skip(1) : newestFirst;

  final seen = {...waiting, if (runningListed) _pairOf(running)};
  final listed = <Block>[];
  final room = runningListed ? limit - 1 : limit;
  for (final block in finished) {
    if (listed.length >= room) break;
    if (!_canResume(block)) continue;
    if (!seen.add(_pairOf(block))) continue;
    listed.add(block);
  }

  return [...listed, if (runningListed) running];
}

bool _canResume(Block block) => block.activities.length == 1 && !isUnsortedSet(block.activities);

(String, String) _pairOf(Block block) => (block.activities.single.syncId, block.comment ?? '');
