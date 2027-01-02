import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../now_page.dart';
import '../widgets/neo.dart';
import '../widgets/plan_list.dart';

/// The plan over the Now tab, where the window has no room for both.
class PlanScreen extends ConsumerWidget {
  const PlanScreen({super.key});

  @override
  Widget build(BuildContext context, WidgetRef ref) => Column(
    children: [
      PageHeader(
        title: 'PLAN',
        onBack: () => ref.read(nowPageProvider.notifier).state = NowPage.card,
      ),
      const Expanded(child: PlanPane()),
    ],
  );
}

class PageHeader extends StatelessWidget {
  const PageHeader({super.key, required this.title, required this.onBack});

  final String title;
  final VoidCallback onBack;

  @override
  Widget build(BuildContext context) {
    final t = neo(context);
    return Container(
      decoration: BoxDecoration(
        color: t.surface,
        border: Border.symmetric(horizontal: BorderSide(color: t.line, width: 3)),
      ),
      padding: const EdgeInsets.fromLTRB(4, 4, 12, 4),
      child: Row(
        children: [
          IconButton(
            tooltip: 'Back',
            onPressed: onBack,
            icon: Text('‹', style: mono(context, size: 20, weight: FontWeight.w800)),
          ),
          Expanded(
            child: Text(title, style: mono(context, size: 15, weight: FontWeight.w800)),
          ),
        ],
      ),
    );
  }
}
