import 'package:flutter_test/flutter_test.dart';
import 'package:zaiki_app/core/day_schedule.dart';

List<String> _row(Map<int, String> cells) {
  final row = List<String>.filled(20, '');
  row[0] = '2026年11月22日日曜日';
  cells.forEach((index, value) => row[index] = value);
  return row;
}

void main() {
  vehicleTests();
  group('findTimeSpan', () {
    test('時刻・時間帯を読み取る', () {
      expect(findTimeSpan('搬入9:00'), const TimeSpan(start: 540));
      expect(findTimeSpan('搬出　１５：３０'), const TimeSpan(start: 930));
      expect(
        findTimeSpan('返却9:30～10:30ごろ'),
        const TimeSpan(start: 570, end: 630),
      );
      expect(findTimeSpan('渡邉さま19時ごろ'), const TimeSpan(start: 1140));
    });

    test('時だけの表記は allowHourOnly のときだけ読む', () {
      expect(findTimeSpan('返却10～19'), isNull);
      expect(
        findTimeSpan('返却10～19', allowHourOnly: true),
        const TimeSpan(start: 600, end: 1140),
      );
      expect(
        findTimeSpan('西村9.5-', allowHourOnly: true),
        const TimeSpan(start: 570),
      );
      expect(
        findTimeSpan('TR -13', allowHourOnly: true),
        const TimeSpan(end: 780),
      );
    });

    test('人数表記を時刻と誤認しない', () {
      expect(findTimeSpan('1-2P カラオケ', allowHourOnly: true), isNull);
      expect(findTimeSpan('2P野崎西村', allowHourOnly: true), isNull);
    });
  });

  group('parseShiftRowDate', () {
    test('A列の日付を読む', () {
      expect(parseShiftRowDate('2026年11月22日日曜日'), DateTime(2026, 11, 22));
      expect(parseShiftRowDate('事務所'), isNull);
    });
  });

  group('parseJobsCell', () {
    test('空行区切りで案件に分け、搬入・搬出と担当者を読む', () {
      const cell =
          '✅📝トラ　古川さま　服部緑地\n'
          '1-2P\n'
          '灰塚村江ﾚｼﾞｱｽ\n'
          '搬入9：00\n'
          '搬出17：00\n'
          '\n'
          '【仮】トラ 梅田 飯島様\n'
          '2P楽器のみ\n'
          '搬入14:00';
      final jobs = parseJobsCell(
        cell,
        ScheduleJobSource.transport,
        knownStaff: const ['灰塚', '村江'],
      );

      expect(jobs, hasLength(2));
      expect(jobs[0].title, 'トラ　古川さま　服部緑地');
      expect(jobs[0].progress, ['準備済', '機材リスト完成']);
      expect(jobs[0].staff, ['灰塚', '村江']);
      expect(jobs[0].milestones.map((m) => m.label), ['搬入', '搬出']);
      expect(jobs[0].span, const TimeSpan(start: 540, end: 1020));
      expect(jobs[0].isTentative, isFalse);

      expect(jobs[1].isTentative, isTrue);
      expect(jobs[1].span, const TimeSpan(start: 840, end: 840));
    });

    test('【店頭】見出しと「引取り」小見出しを後続ブロックに引き継ぐ', () {
      const cell =
          '【店頭】\n'
          '\n'
          '引取り\n'
          '渡邉さま13：00～15：00\n'
          '\n'
          'あだちさま20：00';
      final jobs = parseJobsCell(cell, ScheduleJobSource.store);

      expect(jobs, hasLength(2));
      expect(jobs[0].section, '店頭');
      expect(jobs[0].title, '渡邉さま');
      expect(jobs[0].milestones.single.label, '引取');
      expect(jobs[1].title, 'あだちさま');
      expect(jobs[1].milestones.single.label, '引取');
      expect(jobs[1].milestones.single.time, const TimeSpan(start: 1200));
    });

    test('----見出し---- を区分として扱い、キャンセルを判定する', () {
      const cell =
          '----------KY案件----------\n'
          '学際 トラ おしきり様\n'
          '搬入9:00\n'
          '----------------------------\n'
          '\n'
          'キャン　オペ　岸和田';
      final jobs = parseJobsCell(cell, ScheduleJobSource.transport);

      expect(jobs, hasLength(2));
      expect(jobs[0].section, 'KY案件');
      expect(jobs[1].section, isNull);
      expect(jobs[1].isCancelled, isTrue);
    });
  });

  group('findStaffNames', () {
    test('敬称つきの名前と、地名の一部になった1文字の名前を除く', () {
      expect(findStaffNames('野田さま（小林さま）', const ['小林']), isEmpty);
      expect(findStaffNames('トラ 宗右衛門町 本田さま', const ['町']), isEmpty);
      expect(findStaffNames('泊まり 町', const ['町']), ['町']);
    });
  });

  group('parseZaikiDaySchedule', () {
    test('出勤・Field・予定・休みの欄からスタッフの1日を組み立てる', () {
      final schedule = parseZaikiDaySchedule(
        date: DateTime(2026, 11, 22),
        row: _row({
          ZaikiShiftColumns.transport: 'トラ 北区\n1P\n松原西村\n搬入11:00\n搬出16:00',
          ZaikiShiftColumns.desk: '松縄夕方',
          ZaikiShiftColumns.field: '灰塚8-\n\n西村9.5-\n松原10-\n仮\nニコ12-18',
          ZaikiShiftColumns.attendance: '松縄\n灰塚\n西村\nニコ\n松原ok',
          ZaikiShiftColumns.unavailable: '野添×\nニコ15-17MTｘ\n松原◯',
          ZaikiShiftColumns.off: '村江',
        }),
      );

      final byName = {for (final s in schedule.staff) s.name: s};
      expect(byName.keys, containsAll(['松縄', '灰塚', '西村', 'ニコ', '松原']));
      expect(byName.containsKey('仮'), isFalse);
      expect(byName['灰塚']!.time, const TimeSpan(start: 480));
      expect(byName['西村']!.time, const TimeSpan(start: 570));
      expect(byName['ニコ']!.time, const TimeSpan(start: 720, end: 1080));
      expect(byName['ニコ']!.unavailable, [
        const TimeSpan(start: 900, end: 1020),
      ]);
      expect(byName['松縄']!.roles, ['Desk']);
      expect(byName['松縄']!.notes, ['夕方']);
      expect(schedule.offStaff, ['野添', '村江']);

      // 時刻のあるスタッフが先、時刻順。
      expect(schedule.staff.first.name, '灰塚');
      expect(schedule.staff.last.name, '松縄');

      expect(schedule.jobs.single.staff, ['西村', '松原']);
    });

    test('名簿にある名前は、その日の欄に無くても案件の担当者にする', () {
      final schedule = parseZaikiDaySchedule(
        date: DateTime(2026, 11, 30),
        row: _row({
          ZaikiShiftColumns.transport: 'トラ YESシアター\n搬出19-20　野添',
          ZaikiShiftColumns.attendance: '松縄',
        }),
        roster: const ['松縄', '野添'],
      );
      expect(schedule.jobs.single.staff, ['野添']);
      expect(
        schedule.jobs.single.milestones.single.time,
        const TimeSpan(start: 1140, end: 1200),
      );
    });
  });

  group('buildTimeline', () {
    test('出勤をまとめ、キャンセル案件を除いて時刻順に並べる', () {
      final schedule = parseZaikiDaySchedule(
        date: DateTime(2026, 11, 22),
        row: _row({
          ZaikiShiftColumns.transport:
              'トラ A\n搬入9:00\n搬出17:00\n\nキャンセル B\n搬入8:00',
          ZaikiShiftColumns.field: '灰塚8-\n村江8-\nニコ12-18',
        }),
      );
      final timeline = buildTimeline(schedule);

      expect(timeline.map((e) => '${formatMinutes(e.minutes)} ${e.label}'), [
        '8:00 出勤',
        '9:00 搬入',
        '12:00 出勤',
        '17:00 搬出',
        '18:00 退勤',
      ]);
      expect(timeline.first.title, '灰塚・村江');
    });
  });
}

void vehicleTests() {
  group('findVehicles', () {
    test('車の呼び名を読み取る', () {
      expect(findVehicles('灰塚 村江レジアス申請済み'), [vehicleRegius]);
      expect(findVehicles('ﾊｲ ﾚｼﾞ申請済み'), [vehicleRegius, vehicleHiace]);
      expect(findVehicles('松縄ニコ ハイエース'), [vehicleHiace]);
      expect(findVehicles('松原西村レンタ①'), [vehicleRental1]);
      expect(findVehicles('レンタ①②返却'), [vehicleRental1, vehicleRental2]);
      expect(findVehicles('野崎レンタ'), [vehicleRental]);
    });

    test('車でない言葉を誤認しない', () {
      expect(findVehicles('レジスター ハイツ'), isEmpty);
      expect(findVehicles('バン2台'), isEmpty);
    });
  });
}
