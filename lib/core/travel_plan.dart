/// 1日のスケジュールの「倉庫 → 現場 → 次の現場 → … → 倉庫」の移動を組み立てる。
///
/// シフト表の案件を会場（住所）に結びつける照合と、車ごとの移動区間の計算だけを
/// 置く。移動時間そのもの（Google Maps）は画面側で取得する。
library;

import 'day_schedule.dart';

/// 移動の起点・終点としての倉庫。会場のIDの代わりに使う。
const String depotPlaceId = 'depot';

/// 会場マスタ（`venues`）の1件。
class VenuePlace {
  final String id;
  final String name;
  final String address;

  const VenuePlace({
    required this.id,
    required this.name,
    required this.address,
  });

  bool get hasAddress => address.trim().isNotEmpty;
}

/// 予約（`bookings`）のうち、照合に使う項目。
class BookingRef {
  final String id;

  /// `2026/11/22` の形式。
  final String bookingDate;
  final String customerName;
  final String venueId;
  final String venueName;

  /// 見積から作った予約なら、元の見積案件のID（なければ空）。
  final String estimateJobId;

  const BookingRef({
    required this.id,
    required this.bookingDate,
    required this.customerName,
    required this.venueId,
    required this.venueName,
    this.estimateJobId = '',
  });
}

enum VenueMatchSource {
  /// 画面で選び直したもの。
  manual,

  /// 同じ日の予約のお客様名から。
  booking,

  /// まだ予約になっていない、見積の納品先から。
  estimate,

  /// 会場マスタの会場名から。
  venueName,
}

/// 見積（まだ予約になっていない案件）のうち、照合に使う項目。
class EstimateRef {
  /// 呼び出し側で決める一意なID（会場マスタのIDと重ならないようにする）。
  final String id;
  final String folder;

  /// ISO形式（`2026-12-05` 等）。日付が読めない見積は呼び出し側で除く。
  final String? deliveryDate;

  /// 納品先（会場名として使う）。
  final String? deliveryAddress;

  /// 納品先の詳細住所。
  final String? deliveryAddressDetail;

  const EstimateRef({
    required this.id,
    required this.folder,
    this.deliveryDate,
    this.deliveryAddress,
    this.deliveryAddressDetail,
  });

  DateTime? get parsedDeliveryDate =>
      deliveryDate == null ? null : DateTime.tryParse(deliveryDate!);
}

class VenueMatch {
  final String venueId;
  final String venueName;
  final VenueMatchSource source;

  const VenueMatch({
    required this.venueId,
    required this.venueName,
    required this.source,
  });
}

// ---------------------------------------------------------------------------
// 案件と会場の照合
// ---------------------------------------------------------------------------

/// 照合用に、全角英数をそろえ、空白・区切り記号を除き、英字を小文字にする。
String venueMatchKey(String text) => normalizeScheduleText(
  text,
).toLowerCase().replaceAll(RegExp(r'[\s・、。,.]'), '');

final RegExp _bookingPrefix = RegExp(r'^\s*\d{3,4}(?:\s*-\s*\d{1,4})?\s*');
final RegExp _honorific = RegExp(r'さま|様|さん|殿');
final RegExp _parenthetical = RegExp(r'[（(][^）)]*[）)]');

/// 予約のお客様名から、シフト表に書かれる呼び名を取り出す。
///
/// `1121-22保田さま` → `保田`、`KYOTO案件 中林さま` → `中林`、
/// `1123 なかつかさ様` → `なかつかさ`。
String customerCoreName(String customerName) {
  var s = normalizeScheduleText(customerName).replaceFirst(_bookingPrefix, '');
  s = s.replaceAll(_parenthetical, ' ');
  final honorific = _honorific.firstMatch(s);
  if (honorific != null) s = s.substring(0, honorific.start);
  final words = s.trim().split(RegExp(r'\s+'));
  return words.isEmpty ? '' : words.last;
}

DateTime? _parseBookingDate(String value) {
  final m = RegExp(
    r'^(\d{4})[/-](\d{1,2})[/-](\d{1,2})',
  ).firstMatch(value.trim());
  if (m == null) return null;
  return DateTime(int.parse(m[1]!), int.parse(m[2]!), int.parse(m[3]!));
}

final RegExp _bookingRangePrefix = RegExp(r'^\s*\d{3,4}\s*-\s*(\d{1,4})');

/// 予約がその日にかかっているか。
///
/// 予約日が同じ日か、お客様名の頭が `1121-22` のような日付の範囲で、
/// その範囲に入っている日なら true。
bool bookingCoversDate(BookingRef booking, DateTime date) {
  final start = _parseBookingDate(booking.bookingDate);
  if (start == null) return false;
  final day = DateTime(date.year, date.month, date.day);
  if (start == day) return true;
  if (day.isBefore(start)) return false;

  final range = _bookingRangePrefix.firstMatch(
    normalizeScheduleText(booking.customerName),
  );
  if (range == null) return false;
  final suffix = range[1]!;
  DateTime end;
  if (suffix.length <= 2) {
    final endDay = int.parse(suffix);
    end = DateTime(start.year, start.month, endDay);
    if (endDay < start.day) end = DateTime(start.year, start.month + 1, endDay);
  } else {
    final padded = suffix.padLeft(4, '0');
    final month = int.parse(padded.substring(0, 2));
    final endDay = int.parse(padded.substring(2));
    end = DateTime(start.year, month, endDay);
    if (end.isBefore(start)) end = DateTime(start.year + 1, month, endDay);
  }
  // 誤読で何か月も続く予約にならないよう、1週間までにする。
  if (end.difference(start).inDays > 7) return false;
  return !day.isAfter(end);
}

/// 会場名のうち、シフト表に書かれやすい部分（全体と、空白・括弧の前まで）。
List<String> _venueNameKeys(String name) {
  final keys = <String>{venueMatchKey(name)};
  final head = normalizeScheduleText(name).split(RegExp(r'[\s（(｜|「]')).first;
  keys.add(venueMatchKey(head));
  // 英字だけの短い名前（sasa など）は4文字から、それ以外は3文字から使う。
  return keys
      .where((k) {
        final isAscii = RegExp(r'^[a-z0-9]+$').hasMatch(k);
        return k.length >= (isAscii ? 4 : 3);
      })
      .toList(growable: false);
}

/// 案件に書かれたお客様名から、その日にかかる予約を探す。
///
/// 長い名前ほど、また予約日が当日のものほど確からしいとみなす。
/// [requireVenue] なら会場が決まっている予約だけから探す。
BookingRef? findJobBooking({
  required ScheduleJob job,
  required DateTime date,
  required Iterable<BookingRef> bookings,
  bool requireVenue = false,
}) {
  final text = venueMatchKey([job.title, ...job.details].join(' '));
  if (text.isEmpty) return null;
  BookingRef? best;
  var bestScore = 0;
  for (final b in bookings) {
    if (requireVenue && b.venueId.isEmpty) continue;
    if (!bookingCoversDate(b, date)) continue;
    final core = venueMatchKey(customerCoreName(b.customerName));
    if (core.length < 2 || !text.contains(core)) continue;
    final exactDay =
        _parseBookingDate(b.bookingDate) ==
        DateTime(date.year, date.month, date.day);
    final score = core.length * 2 + (exactDay ? 1 : 0);
    if (score > bestScore) {
      best = b;
      bestScore = score;
    }
  }
  return best;
}

/// 案件に書かれたお客様名から、その日に納品する見積案件を探す
/// （まだ予約になっていない、納品先が書かれているものだけ）。
EstimateRef? findJobEstimate({
  required ScheduleJob job,
  required DateTime date,
  required Iterable<EstimateRef> estimates,
}) {
  final text = venueMatchKey([job.title, ...job.details].join(' '));
  if (text.isEmpty) return null;
  final day = DateTime(date.year, date.month, date.day);
  EstimateRef? best;
  var bestScore = 0;
  for (final e in estimates) {
    if ((e.deliveryAddress ?? '').trim().isEmpty) continue;
    if (e.parsedDeliveryDate != day) continue;
    final core = venueMatchKey(customerCoreName(e.folder));
    if (core.length < 2 || !text.contains(core)) continue;
    final score = core.length;
    if (score > bestScore) {
      best = e;
      bestScore = score;
    }
  }
  return best;
}

/// 案件の現場（会場）を探す。
///
/// 1. その日にかかる予約のお客様名が案件に書かれていれば、その予約の会場。
/// 2. その日に納品する見積のお客様名が案件に書かれていれば、その見積の納品先
///    （会場マスタにまだなければ呼び出し側で用意してもらい、[resolvedEstimateVenueIds]
///    で渡してもらう。用意できるまでは、この案件はいったん見つからない扱いにする）。
/// 3. 会場マスタの会場名が案件に書かれていれば、いちばん長く一致した会場。
VenueMatch? matchJobVenue({
  required ScheduleJob job,
  required DateTime date,
  required Iterable<BookingRef> bookings,
  required Map<String, VenuePlace> venues,
  Iterable<EstimateRef> estimates = const [],
  Map<String, String> resolvedEstimateVenueIds = const {},
}) {
  final text = venueMatchKey([job.title, ...job.details].join(' '));
  if (text.isEmpty) return null;

  final bestBooking = findJobBooking(
    job: job,
    date: date,
    bookings: bookings,
    requireVenue: true,
  );
  if (bestBooking != null) {
    return VenueMatch(
      venueId: bestBooking.venueId,
      venueName: venues[bestBooking.venueId]?.name ?? bestBooking.venueName,
      source: VenueMatchSource.booking,
    );
  }

  final bestEstimate = findJobEstimate(
    job: job,
    date: date,
    estimates: estimates,
  );
  if (bestEstimate != null) {
    final venueId = resolvedEstimateVenueIds[bestEstimate.id];
    if (venueId != null) {
      return VenueMatch(
        venueId: venueId,
        venueName:
            venues[venueId]?.name ?? bestEstimate.deliveryAddress!.trim(),
        source: VenueMatchSource.estimate,
      );
    }
    // 見積は見つかったが、会場マスタの用意がまだ（呼び出し側で進行中）。
    return null;
  }

  VenuePlace? bestVenue;
  var bestLength = 0;
  for (final v in venues.values) {
    for (final key in _venueNameKeys(v.name)) {
      if (key.length > bestLength && text.contains(key)) {
        bestVenue = v;
        bestLength = key.length;
      }
    }
  }
  if (bestVenue != null) {
    return VenueMatch(
      venueId: bestVenue.id,
      venueName: bestVenue.name,
      source: VenueMatchSource.venueName,
    );
  }
  return null;
}

String _dayKey(DateTime date) =>
    '${date.year}${date.month.toString().padLeft(2, '0')}'
    '${date.day.toString().padLeft(2, '0')}';

/// FNV-1a（32bit）を8桁の16進数で。
String _fnv32(String text) {
  var hash = 0x811c9dc5;
  for (final unit in text.codeUnits) {
    hash ^= unit;
    hash = (hash * 0x01000193) & 0xFFFFFFFF;
  }
  return hash.toRadixString(16).padLeft(8, '0');
}

String _jobHash(ScheduleJob job) => job is ExtraStopJob
    ? _fnv32('extra|${job.stop.id}')
    : _fnv32(venueMatchKey('${job.source.name}|${job.title}'));

// ---------------------------------------------------------------------------
// 立ち寄り（シフト表にない、アプリで足した予定）
// ---------------------------------------------------------------------------

/// 立ち寄りの予定のラベル。
const String extraStopLabel = '立寄';

/// 立ち寄りの用件の候補。
const List<String> extraStopPurposeChoices = [
  '給油',
  '昼休憩',
  '資材受取',
  '積み込み',
  '返却',
];

/// 立ち寄りの滞在時間の候補（分）。
const List<int> extraStopStayChoices = [10, 15, 20, 30, 45, 60];

/// 車の一日に足した立ち寄り。
class ExtraStop {
  /// 保存先のドキュメントID。
  final String id;
  final String vehicle;

  /// 用件（給油・昼休憩など）。空でもよい。
  final String purpose;

  /// 会場のID、倉庫（[depotPlaceId]）、または地図で選んだ地点（[extraStopPointId]）。
  final String placeId;
  final String placeName;

  /// 地図で選んだ地点の緯度・経度（会場・倉庫なら null）。
  final double? lat;
  final double? lng;

  /// 着く時刻（0:00 からの分）。
  final int minutes;

  /// 滞在する時間（分）。
  final int stayMinutes;

  const ExtraStop({
    required this.id,
    required this.vehicle,
    required this.purpose,
    required this.placeId,
    required this.placeName,
    required this.minutes,
    required this.stayMinutes,
    this.lat,
    this.lng,
  });

  bool get isMapPoint => lat != null && lng != null;

  String get title =>
      [extraStopLabel, purpose, placeName].where((s) => s.isNotEmpty).join(' ');
}

/// 地図で選んだ立ち寄りの場所ID。移動時間の計算では、その立ち寄りに保存した緯度・経度を使う。
String extraStopPointId(String stopId) => 'xs_$stopId';

/// 立ち寄りを、ほかの案件と同じように並べるための案件。
class ExtraStopJob extends ScheduleJob {
  final ExtraStop stop;

  ExtraStopJob(this.stop)
    : super(
        source: ScheduleJobSource.transport,
        title: stop.title,
        details: const [],
        staff: const [],
        vehicles: [stop.vehicle],
        milestones: [
          ScheduleMilestone(
            label: extraStopLabel,
            time: TimeSpan(
              start: stop.minutes,
              end: stop.minutes + stop.stayMinutes,
            ),
            line: stop.title,
          ),
        ],
      );
}

/// その日の予定に立ち寄りを足す。
DaySchedule withExtraStops(DaySchedule schedule, List<ExtraStop> stops) =>
    stops.isEmpty
    ? schedule
    : DaySchedule(
        date: schedule.date,
        staff: schedule.staff,
        offStaff: schedule.offStaff,
        jobs: [...schedule.jobs, for (final s in stops) ExtraStopJob(s)],
      );

/// 手で選び直した現場を保存するときの、案件のキー（日付＋案件名）。
String scheduleJobKey(DateTime date, ScheduleJob job) =>
    '${_dayKey(date)}_${_jobHash(job)}';

// ---------------------------------------------------------------------------
// 移動区間
// ---------------------------------------------------------------------------

/// 現場に着いていなければならない1点（搬入・搬出などの時刻）。
/// 現場での作業の種類。
enum StopWork {
  /// 搬入・入りのあとの設営。
  setup,

  /// 搬出・バラシのあとの撤収。
  teardown,

  /// 引取・返却など、作業時間を見込まないもの。
  none,
}

/// 予定のラベルから、そのあとにする作業を決める。
StopWork stopWorkOf(String label) => switch (label) {
  '搬入' || '入り' => StopWork.setup,
  '搬出' || 'バラシ' => StopWork.teardown,
  _ => StopWork.none,
};

/// 車が案件のどこに関わるか（案件ごと・車ごとに画面で選ぶ）。
enum VehicleShare {
  /// 設営と撤収。あいだに倉庫へ戻るかは、移動時間から自動で決める。
  both,

  /// 設営から撤収まで、ずっと現場にいる（倉庫に戻らない）。
  stay,

  /// 設営だけ手伝う。
  setupOnly,

  /// 撤収だけ手伝う。
  teardownOnly;

  /// 設営だけ・撤収だけなら、その作業。
  StopWork? get onlyWork => switch (this) {
    setupOnly => StopWork.setup,
    teardownOnly => StopWork.teardown,
    _ => null,
  };

  /// 保存するときの値。
  ///
  /// [both] は、シフト表から「撤収だけ」などと読み取った車を
  /// 画面で「設営と撤収」に戻したときだけ保存する。
  String get storageValue => switch (this) {
    both => 'both',
    stay => 'stay',
    setupOnly => 'setup',
    teardownOnly => 'teardown',
  };

  static VehicleShare? fromStorage(Object? value) => switch (value) {
    'both' => both,
    'stay' => stay,
    String v when v.startsWith('stay:') => stay,
    'setup' => setupOnly,
    'teardown' => teardownOnly,
    _ => null,
  };

  /// 「ずっと現場」で、現場を出る時刻（分）が保存されていればその時刻。
  static int? stayUntilFromStorage(Object? value) {
    if (value is! String || !value.startsWith('stay:')) return null;
    final minutes = int.tryParse(value.substring(5));
    return minutes == null || minutes < 0 || minutes > 48 * 60 ? null : minutes;
  }

  /// シフト表の書き方から読み取った、その車の担当。
  ///
  /// 設営と撤収の両方がある案件で、車が搬出・バラシの行やその下にだけ
  /// 書かれていれば [teardownOnly]、搬入・入りの行やその下にだけ書かれていれば
  /// [setupOnly]。それ以外（タイトルの行に書かれている、両方に書かれているなど）は null。
  static VehicleShare? fromSheet(ScheduleJob job, String vehicle) {
    final labels = job.vehicleLabels[vehicle];
    if (labels == null || labels.isEmpty) return null;
    final works = job.milestones.map((m) => stopWorkOf(m.label)).toSet();
    if (!works.contains(StopWork.setup) || !works.contains(StopWork.teardown)) {
      return null;
    }
    final vehicleWorks = labels.map(stopWorkOf).toSet();
    if (vehicleWorks.length != 1) return null;
    return switch (vehicleWorks.single) {
      StopWork.setup => setupOnly,
      StopWork.teardown => teardownOnly,
      StopWork.none => null,
    };
  }

  /// 「ずっと現場」と、現場を出る時刻を保存するときの値。
  static String stayStorageValue(int? until) =>
      until == null ? 'stay' : 'stay:$until';
}

/// 設営・撤収の時間の既定値（分）。案件ごとに画面で変えられる。
const int defaultSetupMinutes = 60;
const int defaultTeardownMinutes = 60;

/// 画面で選べる設営・撤収の時間（分）。
const List<int> stopWorkMinuteChoices = [30, 45, 60, 75, 90];

class TravelStop {
  final ScheduleJob job;
  final ScheduleMilestone milestone;
  final int minutes;
  final String placeId;

  /// この予定のあと、現場で作業する時間（設営・撤収）。
  final int workMinutes;

  const TravelStop({
    required this.job,
    required this.milestone,
    required this.minutes,
    required this.placeId,
    this.workMinutes = 0,
  });

  StopWork get work => stopWorkOf(milestone.label);

  /// 作業が終わって、現場を出られる時刻。
  int get readyAt => minutes + workMinutes;
}

/// 同じ車の、ある現場の予定から次の現場の予定までのあいだ。
///
/// 直接向かうか、一旦倉庫に戻ってから向かうかを選べる。
class TravelHop {
  final String? vehicle;
  final TravelStop from;
  final TravelStop to;

  const TravelHop({
    required this.vehicle,
    required this.from,
    required this.to,
  });

  bool get samePlace => from.placeId == to.placeId;

  /// 前か次が倉庫（倉庫への立ち寄り）なら、「倉庫に戻る」は選べない。
  bool get touchesDepot =>
      from.placeId == depotPlaceId || to.placeId == depotPlaceId;

  /// 前の現場を出られる時刻（作業のあと）から、次の予定までの時間（分）。
  int get gap => to.minutes - from.readyAt;

  /// 直行の区間（同じ現場なら移動しないので null）。
  TravelLeg? get directLeg => samePlace
      ? null
      : TravelLeg(vehicle: vehicle, from: from, to: to, hop: this);

  /// 倉庫に戻る区間。
  TravelLeg get toDepotLeg =>
      TravelLeg(vehicle: vehicle, from: from, hop: this);

  /// 倉庫から次の現場へ向かう区間。
  TravelLeg get fromDepotLeg => TravelLeg(vehicle: vehicle, to: to, hop: this);
}

/// 現場と現場のあいだの動き方。
enum HopMode {
  /// 次の現場へ直接向かう（同じ現場なら、そのまま待つ）。
  direct,

  /// 一旦倉庫に戻ってから、次の現場へ向かう。
  viaDepot,
}

/// 地図の移動時間に足す時間（分）。駐車・積み込みの段取りなどを見込む。
const int travelBufferMinutes = 3;

/// 地図の移動時間（秒）から、予定に使う移動時間（分）を出す。
///
/// 分に切り上げて [travelBufferMinutes] を足す。同じ場所（0秒）なら0分。
int travelMinutesFromSeconds(int seconds) =>
    seconds <= 0 ? 0 : (seconds / 60).ceil() + travelBufferMinutes;

/// 倉庫に戻ったときの、倉庫での余裕（分）。
///
/// 倉庫に着く時刻（前の予定＋設営・撤収＋戻る時間）から、次の現場へ出なければならない
/// 時刻（次の予定−向かう時間）まで。マイナスなら間に合わない。
int depotSlackMinutes(
  TravelHop hop, {
  required int toDepotMinutes,
  required int fromDepotMinutes,
}) => (hop.to.minutes - fromDepotMinutes) - (hop.from.readyAt + toDepotMinutes);

/// 倉庫に戻っても次の予定に間に合うときの、余裕の目安（分）。
/// 現場での積み下ろしや、倉庫での積み替えの時間を見込む。
const int defaultDepotSlackMinutes = 60;

/// 移動時間から、倉庫に戻るかどうかを決める。
///
/// 現場 → 倉庫 → 次の現場 の移動時間に [slackMinutes] を足しても次の予定に
/// 間に合うなら倉庫経由、そうでなければ直行。移動時間が分からなければ直行。
HopMode autoHopMode(
  TravelHop hop, {
  required int? toDepotMinutes,
  required int? fromDepotMinutes,
  int slackMinutes = defaultDepotSlackMinutes,
}) {
  if (hop.touchesDepot) return HopMode.direct;
  if (toDepotMinutes == null || fromDepotMinutes == null) return HopMode.direct;
  return hop.gap >= toDepotMinutes + fromDepotMinutes + slackMinutes
      ? HopMode.viaDepot
      : HopMode.direct;
}

/// 現場と現場のあいだの選択を保存するときのキー（日付＋車＋前後の予定）。
String scheduleHopKey(DateTime date, TravelHop hop) {
  String stop(TravelStop s) =>
      '${_jobHash(s.job)}:${s.milestone.label}:${s.minutes}';
  return '${_dayKey(date)}_'
      '${_fnv32('${hop.vehicle ?? ''}|${stop(hop.from)}|${stop(hop.to)}')}';
}

/// 1区間の移動。`from` / `to` が null のときは倉庫。
class TravelLeg {
  /// 車。null は車が書かれていない案件（倉庫との往復だけを出す）。
  final String? vehicle;
  final TravelStop? from;
  final TravelStop? to;

  /// 現場と現場のあいだの区間なら、そのあいだ。最初の出発・最後の帰庫は null。
  final TravelHop? hop;

  const TravelLeg({required this.vehicle, this.from, this.to, this.hop});

  String get fromId => from?.placeId ?? depotPlaceId;
  String get toId => to?.placeId ?? depotPlaceId;

  /// 同じ道のりかどうかの判定・キャッシュ用のキー。
  String get routeKey => '$fromId>$toId';

  /// 次の現場に着いていなければならない時刻。倉庫へ戻る区間は null。
  int? get arriveBy => to?.minutes;

  /// 前の現場を出られる時刻（前の現場の予定時刻）。倉庫から出る区間は null。
  int? get earliestDepart => from?.readyAt;

  /// 渋滞予測に使う、だいたいの出発時刻（分）。
  int get approximateDepart => earliestDepart ?? (arriveBy! - 60);

  /// 移動に [minutes] 分かかるときの出発・到着時刻。
  ///
  /// [readyAt] は出発できる最も早い時刻。倉庫経由で、倉庫に戻った時刻を
  /// 渡すと、次の現場に間に合うかを判定できる。
  TravelTiming timing(int minutes, {int? readyAt}) {
    if (to != null) {
      final depart = to!.minutes - minutes;
      final earliest = readyAt ?? from?.readyAt;
      return TravelTiming(
        depart: depart,
        arrive: to!.minutes,
        fits: earliest == null || depart >= earliest,
      );
    }
    final depart = from!.readyAt;
    return TravelTiming(depart: depart, arrive: depart + minutes, fits: true);
  }
}

class TravelTiming {
  final int depart;
  final int arrive;

  /// 前の現場の時刻から出て、次の現場の時刻に間に合うか。
  final bool fits;

  const TravelTiming({
    required this.depart,
    required this.arrive,
    required this.fits,
  });
}

/// 1台の車（または車未記入の1案件）の、その日の現場の予定。
class TravelGroup {
  final String? vehicle;

  /// 時刻順。
  final List<TravelStop> stops;

  TravelGroup({required this.vehicle, required this.stops});

  TravelLeg get departure => TravelLeg(vehicle: vehicle, to: stops.first);
  TravelLeg get finalReturn => TravelLeg(vehicle: vehicle, from: stops.last);

  /// 現場と現場のあいだ。何度読んでも同じものを返す（選択の対応づけに使う）。
  late final List<TravelHop> hops = [
    for (var i = 1; i < stops.length; i++)
      TravelHop(vehicle: vehicle, from: stops[i - 1], to: stops[i]),
  ];
}

/// その日の、車ごとの現場の予定。
class TravelPlan {
  final List<TravelGroup> groups;

  const TravelPlan(this.groups);

  List<TravelHop> get hops => [for (final g in groups) ...g.hops];

  /// 移動時間を調べておく区間（直行・倉庫経由のどちらになっても足りるように）。
  List<TravelLeg> candidateLegs() => [
    for (final g in groups) ...[
      g.departure,
      for (final hop in g.hops) ...[
        ?hop.directLeg,
        if (!hop.touchesDepot) ...[hop.toDepotLeg, hop.fromDepotLeg],
      ],
      g.finalReturn,
    ],
  ];

  /// 現場と現場のあいだの動き方を決めて、実際に走る区間を並べる。
  List<TravelLeg> resolve(HopMode Function(TravelHop hop) modeOf) => [
    for (final g in groups) ...[
      g.departure,
      for (final hop in g.hops)
        ...switch (hop.touchesDepot ? HopMode.direct : modeOf(hop)) {
          HopMode.direct => [?hop.directLeg],
          HopMode.viaDepot => [hop.toDepotLeg, hop.fromDepotLeg],
        },
      g.finalReturn,
    ],
  ];
}

/// 車ごとに、その日の現場の予定を時刻順に並べる。
///
/// - 車が書かれていない案件は、案件ごとに別のグループにする（倉庫との往復）。
/// - キャンセル済み・店頭の案件、現場が分からない案件は含めない。
///
/// [workMinutesOf] は、案件の設営・撤収にかかる時間（分）。省略すると0分。
///
/// [vehicleWorkOf] が設営・撤収のどちらかを返す車は、その案件ではそちらだけに行く
/// （「ハイエースは撤収だけ手伝う」など）。null なら全部の予定に行く。
///
/// [stayUntilOf] が時刻（分）を返す車は、その案件の最後の予定のあと、
/// その時刻まで現場にいてから出る（撤収のない日に「ずっと現場」にするとき）。
TravelPlan planTravel(
  DaySchedule schedule,
  String? Function(ScheduleJob job) placeOf, {
  int Function(ScheduleJob job, StopWork work)? workMinutesOf,
  StopWork? Function(ScheduleJob job, String vehicle)? vehicleWorkOf,
  int? Function(ScheduleJob job, String vehicle)? stayUntilOf,
}) {
  final byVehicle = <String, List<TravelStop>>{};
  final loose = <List<TravelStop>>[];

  for (final job in schedule.jobs) {
    if (job.isCancelled || job.source != ScheduleJobSource.transport) continue;
    final placeId = placeOf(job);
    if (placeId == null) continue;
    final stops = [
      for (final m in job.milestones)
        if (m.time.sortKey != null)
          TravelStop(
            job: job,
            milestone: m,
            minutes: m.time.sortKey!,
            placeId: placeId,
            workMinutes: m.label == extraStopLabel
                // 立ち寄りは、着いてから滞在する時間のあとに出る。
                ? (m.time.end ?? m.time.sortKey!) - m.time.sortKey!
                : switch (stopWorkOf(m.label)) {
                    StopWork.none => 0,
                    final work => workMinutesOf?.call(job, work) ?? 0,
                  },
          ),
    ];
    if (stops.isEmpty) continue;
    if (job.vehicles.isEmpty) {
      loose.add(stops);
    } else {
      for (final v in job.vehicles) {
        final only = vehicleWorkOf?.call(job, v);
        final mine = only == null || only == StopWork.none
            ? stops
            : [
                for (final s in stops)
                  if (stopWorkOf(s.milestone.label) == only) s,
              ];
        // その作業の予定がなければ、決めていないのと同じに全部へ行く。
        final picked = mine.isEmpty ? stops : mine;
        final until = stayUntilOf?.call(job, v);
        byVehicle
            .putIfAbsent(v, () => [])
            .addAll(until == null ? picked : _stayUntil(picked, until));
      }
    }
  }

  TravelGroup group(String? vehicle, List<TravelStop> stops) => TravelGroup(
    vehicle: vehicle,
    stops: stops..sort((a, b) => a.minutes.compareTo(b.minutes)),
  );

  return TravelPlan([
    for (final v in knownVehicles)
      if (byVehicle[v] != null) group(v, byVehicle[v]!),
    for (final stops in loose) group(null, stops),
  ]);
}

/// 最後の予定のあと [until] まで現場にいるよう、作業の時間を延ばす。
List<TravelStop> _stayUntil(List<TravelStop> stops, int until) {
  if (stops.isEmpty) return stops;
  final last = stops.reduce((a, b) => b.minutes >= a.minutes ? b : a);
  if (until <= last.readyAt) return stops;
  return [
    for (final s in stops)
      if (identical(s, last))
        TravelStop(
          job: s.job,
          milestone: s.milestone,
          minutes: s.minutes,
          placeId: s.placeId,
          workMinutes: until - s.minutes,
        )
      else
        s,
  ];
}

/// すべて直行としたときの区間（倉庫 → 現場 → 次の現場 → … → 倉庫）。
List<TravelLeg> planTravelLegs(
  DaySchedule schedule,
  String? Function(ScheduleJob job) placeOf,
) => planTravel(schedule, placeOf).resolve((_) => HopMode.direct);
