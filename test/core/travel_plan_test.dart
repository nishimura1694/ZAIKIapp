import 'package:flutter_test/flutter_test.dart';
import 'package:zaiki_app/core/day_schedule.dart';
import 'package:zaiki_app/core/travel_plan.dart';

List<String> _row(Map<int, String> cells) {
  final row = List<String>.filled(20, '');
  row[0] = '2026年11月22日日曜日';
  cells.forEach((index, value) => row[index] = value);
  return row;
}

BookingRef _booking(String date, String customer, String venueId) => BookingRef(
  id: customer,
  bookingDate: date,
  customerName: customer,
  venueId: venueId,
  venueName: venueId,
);

const _venues = {
  'hattori': VenuePlace(
    id: 'hattori',
    name: '服部緑地陸上競技場',
    address: '大阪府豊中市服部緑地1-1',
  ),
  'conrad': VenuePlace(
    id: 'conrad',
    name: 'コンラッド大阪',
    address: '大阪府大阪市北区中之島3-2-4',
  ),
  'sasa': VenuePlace(id: 'sasa', name: 'sasa　屋内', address: '豊中市服部緑地1-8'),
  'waldorf': VenuePlace(
    id: 'waldorf',
    name: 'ウォルドーフ・アストリア大阪',
    address: '大阪市北区大深町5-54',
  ),
};

ScheduleJob _job(String cell) =>
    parseJobsCell(cell, ScheduleJobSource.transport).single;

void main() {
  group('customerCoreName', () {
    test('予約番号・敬称・括弧書きを除いた呼び名を取り出す', () {
      expect(customerCoreName('1122古川さま'), '古川');
      expect(customerCoreName('1121-22保田さま'), '保田');
      expect(customerCoreName('1123 なかつかさ様'), 'なかつかさ');
      expect(customerCoreName('KYOTO案件 中林さま'), '中林');
      expect(customerCoreName('1121友井さま（都島区民センター　ホール）'), '友井');
    });
  });

  group('bookingCoversDate', () {
    test('予約日と、お客様名の日付の範囲を見る', () {
      final d22 = DateTime(2026, 11, 22);
      expect(
        bookingCoversDate(_booking('2026/11/22', '1122古川さま', 'x'), d22),
        isTrue,
      );
      expect(
        bookingCoversDate(_booking('2026/11/21', '1121-22保田さま', 'x'), d22),
        isTrue,
      );
      expect(
        bookingCoversDate(_booking('2026/11/21', '1121脇田さま', 'x'), d22),
        isFalse,
      );
      expect(
        bookingCoversDate(
          _booking('2026/11/30', '1130-1201森さま', 'x'),
          DateTime(2026, 12, 1),
        ),
        isTrue,
      );
    });
  });

  group('findJobBooking', () {
    final date = DateTime(2026, 11, 22);

    test('会場が未登録の予約も、見積を開くために見つける', () {
      final bookings = [_booking('2026/11/22', '1122古川さま', '')];
      final job = _job('トラ　古川さま\n搬入9：00');
      expect(
        findJobBooking(job: job, date: date, bookings: bookings)?.customerName,
        '1122古川さま',
      );
      expect(
        findJobBooking(
          job: job,
          date: date,
          bookings: bookings,
          requireVenue: true,
        ),
        isNull,
      );
    });

    test('お客様名が書かれていなければ見つけない', () {
      expect(
        findJobBooking(
          job: _job('トラ　服部緑地\n搬入9：00'),
          date: date,
          bookings: [_booking('2026/11/22', '1122古川さま', 'hattori')],
        ),
        isNull,
      );
    });
  });

  group('matchJobVenue', () {
    final date = DateTime(2026, 11, 22);
    final bookings = [
      _booking('2026/11/22', '1122古川さま', 'hattori'),
      _booking('2026/11/21', '1121-22保田さま', 'waldorf'),
      _booking('2026/11/22', '1122竹内さま', 'tsururin'),
    ];

    test('当日にかかる予約のお客様名から会場を決める', () {
      final match = matchJobVenue(
        job: _job('✅📝トラ　古川さま　服部緑地\n搬入9：00'),
        date: date,
        bookings: bookings,
        venues: _venues,
      );
      expect(match?.venueId, 'hattori');
      expect(match?.source, VenueMatchSource.booking);
      expect(match?.venueName, '服部緑地陸上競技場');

      expect(
        matchJobVenue(
          job: _job('トラ　ウォルドーフ　保田さま\n搬出　15：30'),
          date: date,
          bookings: bookings,
          venues: _venues,
        )?.venueId,
        'waldorf',
      );
    });

    test('予約で決まらなければ会場名から探す', () {
      final match = matchJobVenue(
        job: _job('トラ　加輪上さま　コンラッド大阪\n搬入10:00'),
        date: date,
        bookings: bookings,
        venues: _venues,
      );
      expect(match?.venueId, 'conrad');
      expect(match?.source, VenueMatchSource.venueName);

      expect(
        matchJobVenue(
          job: _job('トラ sasa 森野さま\n搬入14:50'),
          date: date,
          bookings: const [],
          venues: _venues,
        )?.venueId,
        'sasa',
      );
    });

    test('手掛かりがなければ決めない', () {
      expect(
        matchJobVenue(
          job: _job('トラ　北区　タケウチさま\n搬入11:00'),
          date: date,
          bookings: bookings,
          venues: _venues,
        ),
        isNull,
      );
    });
  });

  group('scheduleJobKey', () {
    test('同じ日・同じ案件名なら同じキー', () {
      final a = _job('トラ 古川さま\n搬入9:00');
      final b = _job('トラ　古川さま\n搬入10:00');
      final date = DateTime(2026, 11, 22);
      expect(scheduleJobKey(date, a), scheduleJobKey(date, b));
      expect(scheduleJobKey(date, a), startsWith('20261122_'));
      expect(
        scheduleJobKey(DateTime(2026, 11, 23), a),
        isNot(scheduleJobKey(date, a)),
      );
    });
  });

  group('planTravelLegs', () {
    final schedule = parseZaikiDaySchedule(
      date: DateTime(2026, 11, 22),
      row: _row({
        ZaikiShiftColumns.transport:
            'トラ ウォルドーフ 保田さま\nレジアス\n搬出15:30\n\n'
            'トラ 古川さま 服部緑地\nレジアス\n搬入9:00\n搬出17:00\n\n'
            'トラ 北区 タケウチさま\n搬入11:00\n\n'
            'オペ コンラッド\n搬入12:00\n\n'
            'キャン トラ sasa\nレジアス\n搬入10:00',
      }),
    );
    String? placeOf(ScheduleJob job) {
      if (job.title.contains('保田')) return 'waldorf';
      if (job.title.contains('古川')) return 'hattori';
      if (job.title.contains('コンラッド')) return 'conrad';
      if (job.title.contains('sasa')) return 'sasa';
      return null;
    }

    final legs = planTravelLegs(schedule, placeOf);

    test('車ごとに倉庫→現場→次の現場→倉庫とつなぐ', () {
      final regius = legs.where((l) => l.vehicle == vehicleRegius).toList();
      expect(regius.map((l) => l.routeKey), [
        'depot>hattori',
        'hattori>waldorf',
        'waldorf>hattori',
        'hattori>depot',
      ]);
      expect(regius.first.arriveBy, 540);
      expect(regius.last.earliestDepart, 1020);
    });

    test('車のない案件は倉庫との往復、現場不明・キャンセルは含めない', () {
      final loose = legs.where((l) => l.vehicle == null).toList();
      expect(loose.map((l) => l.routeKey), ['depot>conrad', 'conrad>depot']);
      expect(legs.any((l) => l.toId == 'sasa'), isFalse);
    });

    test('移動時間から出発時刻と間に合うかを出す', () {
      final toWaldorf = legs.firstWhere((l) => l.routeKey == 'hattori>waldorf');
      final ok = toWaldorf.timing(30);
      expect(ok.depart, 900);
      expect(ok.fits, isTrue);

      final first = legs.first.timing(45);
      expect(formatMinutes(first.depart), '8:15');

      final back = legs
          .firstWhere((l) => l.routeKey == 'hattori>depot')
          .timing(40);
      expect(back.depart, 1020);
      expect(back.arrive, 1060);

      // 9:00 に服部緑地 → 15:30 にウォルドーフ。7時間かかるなら間に合わない。
      expect(toWaldorf.timing(420).fits, isFalse);
    });
  });

  group('compareTimelineEntries', () {
    test('同じ時刻なら出発→案件→帰庫の順', () {
      TimelineEntry entry(TimelineEntryKind kind) =>
          TimelineEntry(minutes: 600, label: '', title: kind.name, kind: kind);
      final sorted = [
        entry(TimelineEntryKind.travelReturn),
        entry(TimelineEntryKind.job),
        entry(TimelineEntryKind.travel),
      ]..sort(compareTimelineEntries);
      expect(sorted.map((e) => e.title), ['travel', 'job', 'travelReturn']);
    });
  });

  group('倉庫経由', () {
    final schedule = parseZaikiDaySchedule(
      date: DateTime(2026, 11, 22),
      row: _row({
        ZaikiShiftColumns.transport:
            'トラ 古川さま 服部緑地\nレジアス\n搬入9:00\n搬出17:00\n\n'
            'トラ ウォルドーフ 保田さま\nレジアス\n搬出11:00',
      }),
    );
    String? placeOf(ScheduleJob job) =>
        job.title.contains('古川') ? 'hattori' : 'waldorf';
    final plan = planTravel(schedule, placeOf);
    final hops = plan.hops;

    test('現場と現場のあいだを、直行と倉庫経由の両方で調べる', () {
      // 服部9:00 → ウォルドーフ11:00 → 服部17:00
      expect(hops.map((h) => '${h.from.placeId}>${h.to.placeId}'), [
        'hattori>waldorf',
        'waldorf>hattori',
      ]);
      expect(plan.candidateLegs().map((l) => l.routeKey), [
        'depot>hattori',
        'hattori>waldorf',
        'hattori>depot',
        'depot>waldorf',
        'waldorf>hattori',
        'waldorf>depot',
        'depot>hattori',
        'hattori>depot',
      ]);
    });

    test('時間に余裕があれば倉庫経由、なければ直行', () {
      // 9:00 → 11:00（2時間）。30分＋30分＋余裕60分＝ちょうど間に合う。
      expect(
        autoHopMode(hops[0], toDepotMinutes: 30, fromDepotMinutes: 30),
        HopMode.viaDepot,
      );
      expect(
        autoHopMode(hops[0], toDepotMinutes: 31, fromDepotMinutes: 30),
        HopMode.direct,
      );
      expect(
        autoHopMode(hops[0], toDepotMinutes: null, fromDepotMinutes: 30),
        HopMode.direct,
      );
    });

    test('選んだ動き方で区間を並べる', () {
      final legs = plan.resolve(
        (hop) =>
            hop.to.placeId == 'waldorf' ? HopMode.direct : HopMode.viaDepot,
      );
      expect(legs.map((l) => l.routeKey), [
        'depot>hattori',
        'hattori>waldorf',
        'waldorf>depot',
        'depot>hattori',
        'hattori>depot',
      ]);
    });

    test('同じ現場の搬入と搬出のあいだも倉庫に戻れる', () {
      final sameSite = planTravel(
        parseZaikiDaySchedule(
          date: DateTime(2026, 11, 22),
          row: _row({
            ZaikiShiftColumns.transport: 'トラ 古川さま 服部緑地\nレジアス\n搬入9:00\n搬出17:00',
          }),
        ),
        (_) => 'hattori',
      );
      expect(sameSite.hops.single.samePlace, isTrue);
      expect(sameSite.resolve((_) => HopMode.direct).map((l) => l.routeKey), [
        'depot>hattori',
        'hattori>depot',
      ]);
      expect(sameSite.resolve((_) => HopMode.viaDepot).map((l) => l.routeKey), [
        'depot>hattori',
        'hattori>depot',
        'depot>hattori',
        'hattori>depot',
      ]);
    });

    test('倉庫に戻った時刻から、次の現場に間に合うかを判定する', () {
      final leg = hops[0].fromDepotLeg; // 倉庫 → ウォルドーフ（11:00着）
      // 9:00発で倉庫に30分 → 9:30着。そこから40分 → 10:20発で間に合う。
      expect(leg.timing(40, readyAt: 9 * 60 + 30).fits, isTrue);
      expect(leg.timing(100, readyAt: 9 * 60 + 30).fits, isFalse);
    });

    test('選択を保存するキーは日付・車・前後の予定で決まる', () {
      final date = DateTime(2026, 11, 22);
      expect(scheduleHopKey(date, hops[0]), startsWith('20261122_'));
      expect(
        scheduleHopKey(date, hops[0]),
        isNot(scheduleHopKey(date, hops[1])),
      );
      expect(scheduleHopKey(date, hops[0]), scheduleHopKey(date, plan.hops[0]));
    });
  });

  group('移動時間の扱い', () {
    test('地図の時間を分に切り上げて3分足す', () {
      expect(travelMinutesFromSeconds(1089), 22); // 18分9秒 → 19分 + 3分
      expect(travelMinutesFromSeconds(1200), 23); // ちょうど20分 + 3分
      expect(travelMinutesFromSeconds(0), 0); // 同じ場所
    });

    test('倉庫に戻ったときの余裕を出す', () {
      final plan = planTravel(
        parseZaikiDaySchedule(
          date: DateTime(2026, 11, 22),
          row: _row({
            ZaikiShiftColumns.transport: 'トラ 古川さま 服部緑地\nレジアス\n搬入9:00\n搬出15:30',
          }),
        ),
        (_) => 'hattori',
      );
      final hop = plan.hops.single;
      // 9:00 + 50分 → 9:50 倉庫着。15:30 - 45分 → 14:45 倉庫発。余裕 4時間55分。
      expect(
        depotSlackMinutes(hop, toDepotMinutes: 50, fromDepotMinutes: 45),
        295,
      );
      expect(
        depotSlackMinutes(hop, toDepotMinutes: 200, fromDepotMinutes: 200),
        isNegative,
      );
    });
  });

  group('設営・撤収', () {
    final schedule = parseZaikiDaySchedule(
      date: DateTime(2026, 11, 22),
      row: _row({
        ZaikiShiftColumns.transport:
            'トラ 古川さま 服部緑地\nレジアス\n搬入9:00\n搬出17:00\n\n'
            'トラ ウォルドーフ 保田さま\nレジアス\n引取12:00',
      }),
    );
    String? placeOf(ScheduleJob job) =>
        job.title.contains('古川') ? 'hattori' : 'waldorf';
    final plan = planTravel(
      schedule,
      placeOf,
      workMinutesOf: (job, work) => work == StopWork.setup ? 90 : 45,
    );
    final stops = plan.groups.single.stops;

    test('搬入のあとは設営、搬出のあとは撤収、ほかは作業なし', () {
      expect(stopWorkOf('搬入'), StopWork.setup);
      expect(stopWorkOf('バラシ'), StopWork.teardown);
      expect(stopWorkOf('引取'), StopWork.none);
      expect(stops.map((s) => '${s.milestone.label}${s.workMinutes}'), [
        '搬入90',
        '引取0',
        '搬出45',
      ]);
      expect(formatMinutes(stops.first.readyAt), '10:30');
    });

    test('作業が終わってから次へ向かう', () {
      final hop = plan.hops.first; // 搬入9:00（設営90分）→ 引取12:00
      expect(hop.gap, 90); // 10:30 → 12:00
      final direct = hop.directLeg!;
      expect(direct.earliestDepart, 630);
      expect(direct.timing(60).fits, isTrue); // 11:00発
      expect(direct.timing(91).fits, isFalse); // 10:29発は設営中

      // 最後は撤収のあとに倉庫へ。
      final back = plan.groups.single.finalReturn.timing(40);
      expect(formatMinutes(back.depart), '17:45');
      expect(formatMinutes(back.arrive), '18:25');
    });

    test('倉庫での余裕も作業のあとから数える', () {
      final hop = plan.hops.first;
      // 10:30 + 20分 → 10:50 倉庫着。12:00 - 20分 → 11:40 倉庫発。
      expect(
        depotSlackMinutes(hop, toDepotMinutes: 20, fromDepotMinutes: 20),
        50,
      );
      expect(
        autoHopMode(hop, toDepotMinutes: 20, fromDepotMinutes: 20),
        HopMode.direct, // 20+20+60 > 90
      );
    });
  });

  group('車ごとの担当（設営だけ・撤収だけ）', () {
    final schedule = parseZaikiDaySchedule(
      date: DateTime(2026, 11, 28),
      row: _row({
        ZaikiShiftColumns.transport:
            'トラ 古川さま 服部緑地\nレジアス ハイエース\n搬入9:00\n搬出17:00',
      }),
    );
    String? placeOf(ScheduleJob job) => 'hattori';

    List<String> labelsOf(TravelPlan plan, String vehicle) => [
      for (final s in plan.groups.firstWhere((g) => g.vehicle == vehicle).stops)
        s.milestone.label,
    ];

    test('撤収だけの車は、撤収の予定にだけ行く', () {
      final plan = planTravel(
        schedule,
        placeOf,
        vehicleWorkOf: (_, v) => v == vehicleHiace ? StopWork.teardown : null,
      );
      expect(labelsOf(plan, vehicleRegius), ['搬入', '搬出']);
      expect(labelsOf(plan, vehicleHiace), ['搬出']);
    });

    test('撤収のない日に「ずっと現場」なら、決めた時刻まで現場にいて帰庫する', () {
      final day1 = parseZaikiDaySchedule(
        date: DateTime(2026, 11, 27),
        row: _row({ZaikiShiftColumns.transport: 'トラ 古川さま 服部緑地\nハイエース\n搬入9:00'}),
      );
      final plan = planTravel(
        day1,
        placeOf,
        workMinutesOf: (_, _) => 60,
        stayUntilOf: (_, v) => v == vehicleHiace ? 18 * 60 : null,
      );
      final stop = plan.groups.single.stops.single;
      expect(formatMinutes(stop.readyAt), '18:00');
      final back = plan.groups.single.finalReturn;
      expect(formatMinutes(back.timing(30).depart), '18:00');
      // 決めなければ設営のあとすぐ帰庫する。
      final normal = planTravel(day1, placeOf, workMinutesOf: (_, _) => 60);
      expect(formatMinutes(normal.groups.single.stops.single.readyAt), '10:00');
    });

    test('現場を出る時刻が設営の終わりより前なら、設営の終わりに出る', () {
      final day1 = parseZaikiDaySchedule(
        date: DateTime(2026, 11, 27),
        row: _row({ZaikiShiftColumns.transport: 'トラ 古川さま 服部緑地\nハイエース\n搬入9:00'}),
      );
      final plan = planTravel(
        day1,
        placeOf,
        workMinutesOf: (_, _) => 60,
        stayUntilOf: (_, _) => 9 * 60 + 30,
      );
      expect(formatMinutes(plan.groups.single.stops.single.readyAt), '10:00');
    });

    test('車の動きの設定は保存した値から読み戻せる', () {
      for (final share in VehicleShare.values) {
        if (share == VehicleShare.both) continue;
        expect(VehicleShare.fromStorage(share.storageValue), share);
      }
      expect(VehicleShare.fromStorage('unknown'), isNull);
      expect(VehicleShare.fromStorage('stay:1080'), VehicleShare.stay);
      expect(VehicleShare.stayUntilFromStorage('stay:1080'), 1080);
      expect(VehicleShare.stayUntilFromStorage('stay'), isNull);
      expect(VehicleShare.stayStorageValue(1080), 'stay:1080');
      expect(VehicleShare.stay.onlyWork, isNull);
      expect(VehicleShare.teardownOnly.onlyWork, StopWork.teardown);
    });

    test('設営だけの車は、設営の予定にだけ行く', () {
      final plan = planTravel(
        schedule,
        placeOf,
        vehicleWorkOf: (_, v) => v == vehicleHiace ? StopWork.setup : null,
      );
      expect(labelsOf(plan, vehicleHiace), ['搬入']);
    });
  });

  group('立ち寄り', () {
    final base = parseZaikiDaySchedule(
      date: DateTime(2026, 11, 22),
      row: _row({
        ZaikiShiftColumns.transport: 'トラ 古川さま 服部緑地\nレジアス\n搬入9:00\n搬出17:00',
      }),
    );
    const fuel = ExtraStop(
      id: 'abc',
      vehicle: vehicleRegius,
      purpose: '給油',
      placeId: 'gs',
      placeName: 'ENEOS',
      minutes: 13 * 60,
      stayMinutes: 15,
    );
    final schedule = withExtraStops(base, [fuel]);
    String? placeOf(ScheduleJob job) =>
        job is ExtraStopJob ? job.stop.placeId : 'hattori';
    final plan = planTravel(schedule, placeOf, workMinutesOf: (_, _) => 60);

    test('立ち寄りは車の予定に時刻順で入り、滞在のあとに出る', () {
      expect(schedule.jobs, hasLength(2));
      final stops = plan.groups.single.stops;
      expect(stops.map((s) => s.milestone.label), ['搬入', extraStopLabel, '搬出']);
      final stop = stops[1];
      expect(stop.placeId, 'gs');
      expect(stop.workMinutes, 15);
      expect(formatMinutes(stop.readyAt), '13:15');
      expect(plan.hops.map((h) => h.gap), [13 * 60 - 10 * 60, 17 * 60 - 795]);
    });

    test('立ち寄りのキーは保存先のIDで決まる', () {
      final job = schedule.jobs.whereType<ExtraStopJob>().single;
      final again = ExtraStopJob(fuel);
      expect(scheduleJobKey(base.date, job), scheduleJobKey(base.date, again));
      final other = ExtraStopJob(
        const ExtraStop(
          id: 'xyz',
          vehicle: vehicleRegius,
          purpose: '給油',
          placeId: 'gs',
          placeName: 'ENEOS',
          minutes: 13 * 60,
          stayMinutes: 15,
        ),
      );
      expect(
        scheduleJobKey(base.date, other),
        isNot(scheduleJobKey(base.date, job)),
      );
      expect(job.title, '立寄 給油 ENEOS');
    });

    test('倉庫への立ち寄りの前後は直行だけ（倉庫→倉庫を調べない）', () {
      const depotStop = ExtraStop(
        id: 'd',
        vehicle: vehicleRegius,
        purpose: '積み込み',
        placeId: depotPlaceId,
        placeName: '倉庫',
        minutes: 13 * 60,
        stayMinutes: 30,
      );
      final p = planTravel(
        withExtraStops(base, [depotStop]),
        (job) => job is ExtraStopJob ? job.stop.placeId : 'hattori',
      );
      expect(p.hops.every((h) => h.touchesDepot), isTrue);
      expect(
        autoHopMode(p.hops.first, toDepotMinutes: 1, fromDepotMinutes: 1),
        HopMode.direct,
      );
      expect(p.candidateLegs().map((l) => l.routeKey), [
        'depot>hattori',
        'hattori>depot',
        'depot>hattori',
        'hattori>depot',
      ]);
      expect(
        p.resolve((_) => HopMode.viaDepot).map((l) => l.routeKey),
        p.candidateLegs().map((l) => l.routeKey),
      );
    });

    test('立ち寄りがなければ元の予定のまま', () {
      expect(identical(withExtraStops(base, const []), base), isTrue);
    });
  });

  group('VehicleShare.fromSheet', () {
    // 2026/12/13 のシフト表（K列）の書き方そのまま。
    final jobs = parseJobsCell(
      [
        '✅オペ本番日　徳原さん',
        'バン2～3台',
        '野添西村ﾊｲｴｰｽ',
        '入り9：00',
        'バラシ18：00　＋2台',
        '灰塚ﾚｼﾞｱｽ　松原ﾚﾝﾀ②+町',
        '灰塚楽器積んだら立命館へ',
        '',
        '✅🚙📝トラ　茶屋町　宮崎様',
        '2P CC支払',
        '搬入7:30　松原ニコ　ﾚﾝﾀ②',
        '搬出14:45　松原ニコ　ﾚﾝﾀ②',
        '',
        '🚙📝車上　本町　牟田さま',
        '１P',
        '搬入15：15　灰塚ﾚｼﾞｱｽ',
        '搬出20：00　野崎ﾚﾝﾀ①',
        '',
        '✅車上　立命館大学びわこ　森本様',
        '1P',
        '搬出　21：00　灰塚ﾚｼﾞｱｽ',
      ].join('\n'),
      ScheduleJobSource.transport,
    );
    ScheduleJob job(String name) =>
        jobs.firstWhere((j) => j.title.contains(name));

    test('バラシの下に書かれた車は撤収だけ', () {
      expect(
        VehicleShare.fromSheet(job('徳原'), vehicleRegius),
        VehicleShare.teardownOnly,
      );
      expect(
        VehicleShare.fromSheet(job('徳原'), vehicleRental2),
        VehicleShare.teardownOnly,
      );
    });

    test('項目より前に書かれた車は決めない（設営と撤収）', () {
      expect(VehicleShare.fromSheet(job('徳原'), vehicleHiace), isNull);
    });

    test('搬入・搬出の行にそれぞれ書かれた車は、その作業だけ', () {
      expect(
        VehicleShare.fromSheet(job('牟田'), vehicleRegius),
        VehicleShare.setupOnly,
      );
      expect(
        VehicleShare.fromSheet(job('牟田'), vehicleRental1),
        VehicleShare.teardownOnly,
      );
    });

    test('搬入と搬出の両方に書かれた車は決めない', () {
      expect(VehicleShare.fromSheet(job('宮崎'), vehicleRental2), isNull);
    });

    test('撤収しかない案件では決めない', () {
      expect(VehicleShare.fromSheet(job('森本'), vehicleRegius), isNull);
    });

    test('「設営と撤収」は保存して読み戻せる', () {
      expect(
        VehicleShare.fromStorage(VehicleShare.both.storageValue),
        VehicleShare.both,
      );
    });
  });
}
