import 'package:flutter_test/flutter_test.dart';
import 'package:time_tracker/data/database.dart';
import 'package:time_tracker/domain/block.dart';
import 'package:time_tracker/domain/plan_day.dart';
import 'package:time_tracker/format.dart';

import 'support/plan_fixtures.dart';

const _activities = {'report', 'walk', 'mail', 'call', 'lunch', 'read', 'sleep'};

PlannedDay _day(
  List<PlanLine> lines, {
  List<Block> blocks = const [],
  DateTime? now,
  String day = today,
  Set<String> activities = _activities,
}) => PlannedDay.of(
  day: day,
  lines: lines,
  blocks: blocks,
  activityIds: activities,
  now: now ?? at('10:00'),
);

String _startOf(PlannedDay day, String id) => formatTimeOfDay(day.times.byLine[id]!.start);

List<String> _ids(List<PlanLine> lines) => [for (final line in lines) line.syncId];

void main() {
  group('the day', () {
    test('03:59 is still the day before and 04:00 is the new one', () {
      expect(planDayOf(at('03:59')), yesterday);
      expect(planDayOf(at('04:00')), today);
      expect(planDayOf(DateTime(2026, 1, 1, 3, 59)), '2025-12-31');
      expect(planDayAfter('2025-12-31'), '2026-01-01');
    });

    test('a fixed time of 00:30 is the night that ends the day', () {
      expect(instantOnPlanDay(today, minuteOf('00:30')), at('00:30', dayLater: 1));
      expect(instantOnPlanDay(today, minuteOf('03:59')), at('03:59', dayLater: 1));
      expect(instantOnPlanDay(today, minuteOf('04:00')), at('04:00'));

      final day = _day(
        inOrder([line('walk', minutes: 20), line('sleep', minutes: 30, fixed: '00:30')]),
        now: at('23:00'),
      );
      expect(day.next!.syncId, 'walk');
      expect(day.times.byLine['sleep']!.start, at('00:30', dayLater: 1));
      expect(day.times.byLine['sleep']!.free, const Duration(hours: 1, minutes: 10));
      expect(day.times.end, at('01:00', dayLater: 1));
    });
  });

  group('the state of a line', () {
    final walk = line('walk');

    test('is waiting without a block, running with an open one and done after it', () {
      expect(lineState(walk, const []), LineState.waiting);
      expect(lineState(walk, [block('walk', from: at('09:00'), line: 'walk')]), LineState.running);
      expect(
        lineState(walk, [block('walk', from: at('09:00'), until: at('09:20'), line: 'walk')]),
        LineState.done,
      );
    });

    test('is paused while its block waits, and running once that is back', () {
      final waits = block(
        'walk',
        from: at('09:00'),
        until: at('09:10'),
        line: 'walk',
        paused: true,
      );
      expect(lineState(walk, [waits]), LineState.paused);
      expect(
        lineState(walk, [block('walk', from: at('09:30'), line: 'walk'), waits]),
        LineState.running,
      );
    });

    test('is done after a split whose second half is something else', () {
      expect(
        lineState(walk, [
          block('mail', from: at('09:10'), line: null),
          block('walk', from: at('09:00'), until: at('09:10'), line: 'walk'),
        ]),
        LineState.done,
      );
    });

    test('is running after a split that keeps the activity', () {
      expect(
        lineState(walk, [
          block('walk', from: at('09:10'), line: 'walk'),
          block('walk', from: at('09:00'), until: at('09:10'), line: 'walk'),
        ]),
        LineState.running,
      );
    });

    test('is waiting again once its block is merged away or tracks something else', () {
      expect(lineState(walk, [block('report', from: at('08:00'))]), LineState.waiting);
      expect(lineState(walk, [block('mail', from: at('09:00'), line: 'walk')]), LineState.waiting);
    });

    test('of one of two lines with one activity says nothing about the other', () {
      final day = _day(
        inOrder([line('walk', id: 'first'), line('walk', id: 'second')]),
        blocks: [block('walk', from: at('09:00'), until: at('09:20'), line: 'first')],
      );
      expect(_ids(day.done), ['first']);
      expect(_ids(day.waiting), ['second']);
      expect(day.next!.syncId, 'second');
    });
  });

  group('next', () {
    test('is the first line by position', () {
      final day = _day([
        line('mail', position: 2),
        line('walk', position: 1),
        line('call', position: 3),
      ]);
      expect(_ids(day.waiting), ['walk', 'mail', 'call']);
      expect(day.next!.syncId, 'walk');
      expect(day.afterNext!.syncId, 'mail');
    });

    test('is a fixed line once its time has come, even with work above it', () {
      final lines = inOrder([line('mail', minutes: 30), line('lunch', fixed: '12:30')]);
      expect(_day(lines, now: at('12:29')).next!.syncId, 'mail');
      expect(_day(lines, now: at('12:30')).next!.syncId, 'lunch');
    });

    test('is never a paused line', () {
      final day = _day(
        inOrder([line('report'), line('walk')]),
        blocks: [
          block('call', from: at('09:30')),
          block('report', from: at('09:00'), until: at('09:30'), line: 'report', paused: true),
        ],
      );
      expect(_ids(day.paused), ['report']);
      expect(day.next!.syncId, 'walk');
    });

    test('is nothing on an empty day', () {
      final day = _day(const []);
      expect(day.next, isNull);
      expect(day.afterNext, isNull);
      expect(day.times.end, at('10:00'));
    });

    test('passes over a line whose activity was deleted', () {
      final day = _day(inOrder([line('walk'), line('mail')]), activities: {'mail'});
      expect(_ids(day.lines), ['mail']);
      expect(day.next!.syncId, 'mail');
    });
  });

  group('the times', () {
    final lines = inOrder([
      line('walk', minutes: 20),
      line('mail', minutes: 30),
      line('lunch', minutes: 40, fixed: '12:30'),
      line('read', minutes: 30),
    ]);

    test('run in order from now, and a fixed line waits for its time', () {
      final day = _day(lines, now: at('10:20'));
      expect(_startOf(day, 'walk'), '10:20');
      expect(_startOf(day, 'mail'), '10:40');
      expect(_startOf(day, 'lunch'), '12:30');
      expect(day.times.byLine['lunch']!.free, const Duration(hours: 1, minutes: 20));
      expect(gapText(day.times.byLine['lunch']!), 'free 1h 20m');
      expect(_startOf(day, 'read'), '13:10');
      expect(daySummaryText(day), '4 left · 2h · done 13:40');
      expect(shortDaySummaryText(day), '4 left · done 13:40');
    });

    test('start at the planned end of what runs', () {
      final day = _day(
        lines,
        blocks: [block('report', from: at('09:00'), plannedEnd: at('10:45'))],
      );
      expect(_startOf(day, 'walk'), '10:45');
    });

    test('start now when the planned end has passed', () {
      final day = _day(
        lines,
        blocks: [block('report', from: at('09:00'), plannedEnd: at('09:45'))],
      );
      expect(_startOf(day, 'walk'), '10:00');
    });

    test('leave room for what is left of a paused line of today, and only of today', () {
      Block waits(String line) => block(
        'report',
        from: at('09:00'),
        until: at('09:30'),
        plannedEnd: at('09:45'),
        line: line,
        paused: true,
      );
      final running = block('call', from: at('09:30'));
      final ownLine = line('report', position: 0);

      expect(
        _startOf(_day([ownLine, ...lines], blocks: [running, waits('report')]), 'walk'),
        '10:15',
      );
      expect(
        _startOf(
          _day([ownLine.copyWith(day: yesterday), ...lines], blocks: [running, waits('report')]),
          'walk',
        ),
        '10:00',
      );
    });

    test('say how late a fixed line would be', () {
      final day = _day(
        inOrder([line('mail', minutes: 60), line('lunch', minutes: 40, fixed: '12:30')]),
        now: at('12:00'),
      );
      expect(_startOf(day, 'lunch'), '13:00');
      expect(day.times.byLine['lunch']!.late, const Duration(minutes: 30));
      expect(gapText(day.times.byLine['lunch']!), '30m late');
    });

    test('put a fixed line that is due in front of the rest', () {
      final day = _day(lines, now: at('12:40'));
      expect(_startOf(day, 'lunch'), '12:40');
      expect(_startOf(day, 'walk'), '13:20');
      expect(fixedTimeText(day.next!, at('12:40')), '12:30, 10m late');
      expect(fixedTimeText(day.next!, at('12:30')), '12:30, now');
      expect(fixedTimeText(day.next!, at('12:00')), 'at 12:30');
    });

    test('of tomorrow start at 08:00, or at an earlier fixed time', () {
      final later = [for (final line in lines) line.copyWith(day: tomorrow)];
      expect(_startOf(_day(later, day: tomorrow), 'walk'), '08:00');

      final early = [...later, line('call', day: tomorrow, position: 9, fixed: '06:30')];
      expect(_startOf(_day(early, day: tomorrow), 'walk'), '06:30');
    });

    test('keep the clock right through the change in March', () {
      const sunday = '2026-03-29';
      final day = _day(
        inOrder([
          line('sleep', day: '2026-03-28', minutes: 60, fixed: '01:30'),
          line('walk', day: '2026-03-28', minutes: 30),
        ]),
        day: '2026-03-28',
        now: DateTime(2026, 3, 29, 1),
      );
      expect(planDayOf(DateTime(2026, 3, 29, 3, 59)), '2026-03-28');
      expect(planDayOf(DateTime(2026, 3, 29, 4)), sunday);
      expect(
        day.times.byLine['walk']!.start,
        DateTime(2026, 3, 29, 1, 30).add(const Duration(hours: 1)),
      );
      expect(instantOnPlanDay(sunday, minuteOf('12:30')), DateTime(2026, 3, 29, 12, 30));
      expect(planDayAfter('2026-03-28'), sunday);
      expect(planDayAfter(sunday), '2026-03-30');
      if (DateTime(2026, 3, 29, 12).timeZoneOffset != DateTime(2026, 3, 28, 12).timeZoneOffset) {
        expect(_startOf(day, 'walk'), '03:30');
      }
    });
  });

  group('a new line', () {
    final day = _day(
      inOrder([
        line('walk', minutes: 20),
        line('lunch', minutes: 40, fixed: '12:30'),
        line('read', minutes: 30),
      ]),
      now: at('11:00'),
    );

    test('goes by its fixed time', () {
      expect(placeLines(day, startsAt: minuteOf('11:30'), minutes: 10)!.syncId, 'lunch');
      expect(placeLines(day, startsAt: minuteOf('12:45'), minutes: 10)!.syncId, 'read');
      expect(placeLines(day, startsAt: minuteOf('18:00'), minutes: 10), isNull);
    });

    test('goes after a fixed line that is earlier but already late', () {
      final late = _day(
        inOrder([
          line('mail', minutes: 120),
          line('lunch', minutes: 40, fixed: '12:00'),
          line('read', minutes: 30),
        ]),
        now: at('11:00'),
      );
      expect(placeLines(late, startsAt: minuteOf('12:30'), minutes: 10)!.syncId, 'read');
    });

    test('takes the first free gap that is long enough, else the end', () {
      expect(placeLines(day, startsAt: null, minutes: 70)!.syncId, 'lunch');
      expect(placeLines(day, startsAt: null, minutes: 71), isNull);
    });

    test('gets a number halfway, until the gap is used up', () {
      final lines = inOrder([line('walk'), line('mail')]);
      expect(positionsInFrontOf(lines.last, lines, count: 1), [1.5]);
      expect(positionsInFrontOf(lines.first, lines, count: 2), [-1.0, 0.0]);
      expect(positionsInFrontOf(null, lines, count: 2), [3.0, 4.0]);
      expect(positionsInFrontOf(null, const [], count: 2), [1.0, 2.0]);

      final tight = [line('walk', position: 1), line('mail', position: 1 + 2.3e-16)];
      expect(positionsInFrontOf(tight.last, tight, count: 1), isNull);
    });
  });

  group('what was left', () {
    LeftLines? left(List<PlanLine> lines, {List<Block> blocks = const []}) => leftFromLastDay(
      today: today,
      lines: lines,
      blocks: blocks,
      activityIds: _activities,
      now: at('10:00'),
    );

    test('comes from the last day that had a plan', () {
      final lines = [
        line('mail', day: '2026-01-02'),
        line('walk', day: '2026-01-05', position: 2),
        line('call', day: '2026-01-05', position: 1),
        line('read'),
      ];
      final (:day, lines: waiting) = left(lines)!;
      expect(day, '2026-01-05');
      expect(_ids(waiting), ['call', 'walk']);
    });

    test('is not what is done or paused', () {
      final lines = inOrder([
        line('mail', day: yesterday),
        line('walk', day: yesterday),
        line('call', day: yesterday),
      ]);
      final blocks = [
        block('read', from: at('09:00')),
        block('walk', from: at('08:00'), until: at('09:00'), line: 'walk', paused: true),
        block('mail', from: at('07:00'), until: at('08:00'), line: 'mail'),
      ];
      expect(_ids(left(lines, blocks: blocks)!.lines), ['call']);
      expect(left([lines[0], lines[1]], blocks: blocks), isNull);
      expect(left([line('read')]), isNull);
    });
  });

  group('the usual minutes', () {
    Block walked(
      int dayAgo,
      int minutes, {
      String? line,
      String from = '09:00',
      bool paused = false,
    }) {
      final start = at(from, dayLater: -dayAgo);
      return block(
        'walk',
        from: start,
        until: start.add(Duration(minutes: minutes)),
        line: line,
        paused: paused,
      );
    }

    test('are 25 for an activity never tracked', () {
      expect(usualMinutes('walk', const []), 25);
    });

    test('are the median of the last five blocks, rounded to 5', () {
      final blocks = [
        walked(1, 22),
        walked(2, 180),
        walked(3, 18),
        walked(4, 23),
        walked(5, 31),
        walked(6, 300),
      ];
      expect(usualMinutes('walk', blocks), 25);
      expect(usualMinutes('walk', [walked(1, 1)]), 5);
    });

    test('count the pieces of one line as one', () {
      final blocks = [
        walked(1, 20, line: 'a', from: '11:00'),
        walked(1, 25, line: 'a'),
        walked(2, 45),
      ];
      expect(usualMinutes('walk', blocks), 45);
    });

    test('leave out a line that waits under Paused', () {
      final blocks = [walked(1, 10, line: 'a', paused: true), walked(2, 60)];
      expect(usualMinutes('walk', blocks), 60);
    });

    test('leave out the running block and blocks with two activities', () {
      final blocks = [
        block('walk', from: at('09:00')),
        block('walk+mail', from: at('05:00'), until: at('09:00')),
        walked(1, 20),
      ];
      expect(usualMinutes('walk', blocks), 20);
    });
  });

  group('a typed line', () {
    TypedLine? parse(String input) =>
        parsePlanLine(input, isName: (name) => name.toLowerCase() == 'sprint 42');

    test('has its minutes at the end', () {
      expect(parse('walk 20'), (name: 'walk', minutes: 20, startsAt: null));
      expect(parse('tidy the desk 15m'), (name: 'tidy the desk', minutes: 15, startsAt: null));
      expect(parse('walk'), (name: 'walk', minutes: null, startsAt: null));
      expect(parse('walk 0'), (name: 'walk 0', minutes: null, startsAt: null));
    });

    test('has a fixed time before or after the name', () {
      const lunch = (name: 'lunch', minutes: null, startsAt: 12 * 60 + 30);
      expect(parse('12:30 lunch'), lunch);
      expect(parse('lunch 12:30'), lunch);
      expect(parse('lunch 12:30 40'), (name: 'lunch', minutes: 40, startsAt: 12 * 60 + 30));
      expect(parse('lunch 40 12:30'), (name: 'lunch', minutes: 40, startsAt: 12 * 60 + 30));
      expect(parse('lunch 25:00'), (name: 'lunch 25:00', minutes: null, startsAt: null));
    });

    test('is a name first when an activity is called that', () {
      expect(parse('Sprint 42'), (name: 'Sprint 42', minutes: null, startsAt: null));
      expect(parse('sprint 42 30'), (name: 'sprint 42', minutes: 30, startsAt: null));
      expect(parse('Marathon 42'), (name: 'Marathon', minutes: 42, startsAt: null));
    });

    test('is nothing without a name', () {
      expect(parse('  '), isNull);
      expect(parse('20'), isNull);
      expect(parse('12:30 40'), isNull);
    });
  });

  test('a routine step says which of how many it is', () {
    final lines = inOrder([
      line('walk', run: 'r', routine: 'Morning'),
      line('mail'),
      line('read', run: 'r', routine: 'Morning'),
    ]);
    expect(routineStepText(lines[2], lines), 'Morning · 2 of 2');
    expect(routineStepText(lines[1], lines), isNull);
  });

  test('what is left of a routine folds into one group where its first line is', () {
    final lines = inOrder([
      line('walk', run: 'r', routine: 'Morning'),
      line('mail'),
      line('read', run: 'r', routine: 'Morning'),
      line('tea', run: 's', routine: 'Morning'),
    ]);
    expect(
      [
        for (final group in foldRoutineRuns(lines)) [for (final line in group) line.activityId],
      ],
      [
        ['walk', 'read'],
        ['mail'],
        ['tea'],
      ],
    );
  });
}
