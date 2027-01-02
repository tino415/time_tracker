import 'package:flutter_riverpod/flutter_riverpod.dart';

/// What the Now tab shows. Wide windows have the plan beside the card, so there
/// both look the same.
enum NowPage { card, plan }

final nowPageProvider = StateProvider<NowPage>((_) => NowPage.card);

final planShowsTomorrowProvider = StateProvider<bool>((_) => false);
