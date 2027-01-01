import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../data/providers.dart';
import '../../data/tracker_controller.dart';
import '../../domain/block.dart';
import '../../domain/paused.dart';
import '../../format.dart';
import 'neo.dart';

const _shownAtFirst = 3;

/// The blocks waiting to be brought back, newest first, or nothing at all.
class PausedSection extends ConsumerStatefulWidget {
  const PausedSection({super.key});

  @override
  ConsumerState<PausedSection> createState() => _PausedSectionState();
}

class _PausedSectionState extends ConsumerState<PausedSection> {
  var _showsAll = false;

  @override
  Widget build(BuildContext context) {
    final paused = pausedBlocks(ref.watch(blocksProvider));
    if (paused.isEmpty) return const SizedBox.shrink();

    final hidden = paused.length - _shownAtFirst;
    return SecondTicker(
      period: const Duration(minutes: 1),
      builder: (context, now) => Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          const NeoSectionHeader('Paused'),
          const SizedBox(height: 12),
          for (final block in _showsAll ? paused : paused.take(_shownAtFirst))
            Padding(
              padding: const EdgeInsets.only(bottom: 10),
              child: _PausedRow(block: block, now: now),
            ),
          if (hidden > 0)
            NeoButton(
              label: _showsAll ? 'show fewer' : 'show $hidden more',
              shadowOffset: 3,
              onTap: () => setState(() => _showsAll = !_showsAll),
            ),
          const SizedBox(height: 18),
        ],
      ),
    );
  }
}

class _PausedRow extends ConsumerWidget {
  const _PausedRow({required this.block, required this.now});

  final Block block;
  final DateTime now;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final t = neo(context);
    final note = block.comment;
    final controller = ref.read(trackerControllerProvider);
    return Container(
      key: ValueKey('paused-${block.change.syncId}'),
      decoration: t.card(shadowOffset: 4),
      padding: const EdgeInsets.fromLTRB(10, 8, 10, 8),
      child: Row(
        children: [
          NeoSwatch(parseHexColor(block.activities.first.color), size: 14),
          const SizedBox(width: 10),
          Expanded(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                _line(
                  context,
                  block.activities.map((a) => a.name).join('  +  '),
                  weight: FontWeight.w800,
                ),
                _line(context, pausedRowText(block, now), size: 12),
                if (note != null && note.isNotEmpty) _line(context, '✎ $note', size: 12),
              ],
            ),
          ),
          IconButton(
            tooltip: 'Stop waiting',
            onPressed: () => controller.dropPaused(block.change.syncId),
            icon: Text('✕', style: mono(context, size: 15, weight: FontWeight.w800)),
          ),
          NeoPressable(
            onTap: () => controller.bringBack(block),
            fill: t.brand,
            shadowOffset: 3,
            borderWidth: 2,
            padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 11),
            child: Text(
              'BACK',
              style: mono(context, size: 12, weight: FontWeight.w800, color: t.brandInk),
            ),
          ),
          const SizedBox(width: 3),
        ],
      ),
    );
  }

  Widget _line(
    BuildContext context,
    String text, {
    double size = 13,
    FontWeight weight = FontWeight.w700,
  }) => Text(
    text,
    maxLines: 1,
    overflow: TextOverflow.ellipsis,
    style: mono(context, size: size, weight: weight),
  );
}
