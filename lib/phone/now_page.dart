import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../domain/plan_day.dart';

/// What the Now tab shows. Wide windows have the plan beside the card, so there
/// the card and the plan look the same.
enum NowPage { card, plan, routines }

final nowPageProvider = StateProvider<NowPage>((_) => NowPage.card);

/// The routine whose steps are open, or null for the list of them.
final openRoutineProvider = StateProvider<String?>((_) => null);

final planShowsTomorrowProvider = StateProvider<bool>((_) => false);

String shownPlanDay(WidgetRef ref, DateTime now) {
  final today = planDayOf(now);
  return ref.read(planShowsTomorrowProvider) ? planDayAfter(today) : today;
}

void showRoutines(WidgetRef ref) {
  ref.read(openRoutineProvider.notifier).state = null;
  ref.read(nowPageProvider.notifier).state = NowPage.routines;
}

/// One step back: a routine, the list of routines, the plan, the card.
void leaveNowPage(WidgetRef ref) {
  final page = ref.read(nowPageProvider.notifier);
  if (page.state != NowPage.routines) {
    page.state = NowPage.card;
  } else if (ref.read(openRoutineProvider) != null) {
    ref.read(openRoutineProvider.notifier).state = null;
  } else {
    page.state = NowPage.plan;
  }
}
