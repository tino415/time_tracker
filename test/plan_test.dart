// What a planned block says and when it is due an alert, with no clock but the
// one passed in.

import 'package:flutter_test/flutter_test.dart';
import 'package:time_tracker/data/database.dart';
import 'package:time_tracker/domain/block.dart';
import 'package:time_tracker/domain/plan.dart';

DateTime _at(int hour, int minute, [int second = 0]) => DateTime(2026, 1, 5, hour, minute, second);

Activity _activity(String id, String name) => Activity(
  syncId: id,
  name: name,
  color: '#4F8FEE',
  bookmarked: false,
  aliases: const [],
  version: 1,
  dirty: false,
);

Block _block({DateTime? plannedEnd, DateTime? end, List<Activity>? activities}) => Block(
  change: ActivityChange(
    syncId: 'c1',
    changedAt: _at(14, 0),
    plannedEnd: plannedEnd,
    version: 1,
    dirty: false,
  ),
  start: _at(14, 0),
  end: end,
  activities: activities ?? [_activity('a', 'Payout todos')],
);

void main() {
  group('planRowText', () {
    final block = _block(plannedEnd: _at(14, 25));

    test('names the end and the minutes left', () {
      expect(planRowText(block, _at(14, 7)), 'until 14:25 · 18m left');
    });

    test('rounds the minutes left up', () {
      expect(planRowText(block, _at(14, 7, 59)), 'until 14:25 · 18m left');
      expect(planRowText(block, _at(14, 24, 59)), 'until 14:25 · 1m left');
    });

    test('says that time is up for the first minute', () {
      expect(planRowText(block, _at(14, 25)), 'planned until 14:25 · time is up');
      expect(planRowText(block, _at(14, 25, 59)), 'planned until 14:25 · time is up');
    });

    test('rounds the minutes over down', () {
      expect(planRowText(block, _at(14, 28)), 'planned until 14:25 · 3m over');
      expect(planRowText(block, _at(14, 28, 59)), 'planned until 14:25 · 3m over');
    });

    test('names the day of an end that is not today', () {
      expect(
        planRowText(block, DateTime(2026, 1, 6, 9, 25)),
        'planned until Mon 14:25 · 19h 00m over',
      );
    });

    test('spells out hours', () {
      expect(planRowText(block, _at(12, 55)), 'until 14:25 · 1h 30m left');
    });
  });

  test('the card says when this device will not alert', () {
    expect(noAlertText, 'no alert on this device');
  });

  group('planAlertFor', () {
    test('names what is next, with its minutes when it has some', () {
      final block = _block(plannedEnd: _at(10, 5));
      String bodyWith(String next) => planAlertFor(block, _at(9, 40), next: next)!.body;

      expect(
        bodyWith(nextForAlert('Walk', 20)),
        'Planned until 10:05. Next: Walk, 20m. Still tracking.',
      );
      expect(
        bodyWith(nextForAlert('Walk', null)),
        'Planned until 10:05. Next: Walk. Still tracking.',
      );
    });

    test('is due at the planned end of the open block', () {
      final alert = planAlertFor(_block(plannedEnd: _at(14, 25)), _at(14, 7))!;

      expect(alert.changeId, 'c1');
      expect(alert.startedAt, _at(14, 0));
      expect(alert.endsAt, _at(14, 25));
      expect(alert.title, 'Payout todos · planned time is up');
      expect(alert.body, 'Planned until 14:25. Still tracking.');
    });

    test('names every activity of a tagged block', () {
      final block = _block(
        plannedEnd: _at(14, 25),
        activities: [_activity('a', 'Payout todos'), _activity('b', 'Review')],
      );

      expect(planAlertFor(block, _at(14, 7))!.title, 'Payout todos + Review · planned time is up');
    });

    test('is null for a past end', () {
      expect(planAlertFor(_block(plannedEnd: _at(14, 25)), _at(14, 25)), isNull);
      expect(planAlertFor(_block(plannedEnd: _at(14, 25)), _at(14, 40)), isNull);
    });

    test('is null for a closed block', () {
      final closed = _block(plannedEnd: _at(14, 25), end: _at(14, 5));
      expect(planAlertFor(closed, _at(14, 7)), isNull);
    });

    test('is null once the activities of the block are deleted', () {
      final empty = _block(plannedEnd: _at(14, 25), activities: const []);
      expect(planAlertFor(empty, _at(14, 7)), isNull);
    });

    test('is null with no plan and with nothing running', () {
      expect(planAlertFor(_block(), _at(14, 7)), isNull);
      expect(planAlertFor(null, _at(14, 7)), isNull);
    });
  });

  group('parsePlanInput', () {
    final now = _at(14, 0, 30);

    test('takes minutes from now', () {
      expect(parsePlanInput('40', now: now), _at(14, 40, 30));
      expect(parsePlanInput(' 5 ', now: now), _at(14, 5, 30));
      expect(parsePlanInput('150', now: now), _at(16, 30, 30));
    });

    test('takes a time of day later than now', () {
      expect(parsePlanInput('15:30', now: now), _at(15, 30));
      expect(parsePlanInput('15.30', now: now), _at(15, 30));
      expect(parsePlanInput('1530', now: now), _at(15, 30));
    });

    test('refuses a time that has passed, zero minutes and anything else', () {
      for (final input in ['13:59', '14:00', '0', '', '-5', '25:00', '15:', 'soon']) {
        expect(parsePlanInput(input, now: now), isNull, reason: input);
      }
    });
  });
}
