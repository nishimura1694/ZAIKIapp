part of '../main.dart';

// --- 1日のスケジュール：各現場への移動時間 ---
//
// 案件を会場マスタの住所に結びつけ（予約・会場名から自動、画面で選び直し可）、
// 車ごとに「倉庫 → 現場 → 次の現場 → 倉庫」の移動時間を Cloud Functions
// （computeTravelTimes → Google Maps Routes API）で求める。

const String _scheduleSettingsDoc = 'scheduleSettings/zaiki';
const String _scheduleVenueLinksCollection = 'scheduleVenueLinks';
const String _scheduleRouteChoicesCollection = 'scheduleRouteChoices';
const String _scheduleJobSettingsCollection = 'scheduleJobSettings';
const String _scheduleExtraStopsCollection = 'scheduleExtraStops';

/// 1回の呼び出しで計算する区間数の上限（Cloud Functions 側と合わせる）。
const int _travelLegsPerCall = 40;

Future<Map<String, VenuePlace>>? _scheduleVenuesFuture;

/// 会場マスタを読む。画面を開いている間は使い回す。
Future<Map<String, VenuePlace>> _loadScheduleVenues({bool refresh = false}) {
  if (refresh || _scheduleVenuesFuture == null) {
    _scheduleVenuesFuture = FirebaseFirestore.instance
        .collection('venues')
        .get()
        .then(
          (snapshot) => {
            for (final doc in snapshot.docs)
              doc.id: VenuePlace(
                id: doc.id,
                name: (doc.data()['name'] ?? '').toString().trim(),
                address: (doc.data()['address'] ?? '').toString().trim(),
              ),
          },
        );
    _scheduleVenuesFuture!.catchError((_) {
      _scheduleVenuesFuture = null;
      return <String, VenuePlace>{};
    });
  }
  return _scheduleVenuesFuture!;
}

Future<List<EstimateRef>>? _scheduleEstimatesFuture;

/// まだ予約になっていない見積案件を読む。画面を開いている間は使い回す。
Future<List<EstimateRef>> _loadScheduleEstimates({bool refresh = false}) {
  if (refresh || _scheduleEstimatesFuture == null) {
    _scheduleEstimatesFuture = _loadBundledEstimateJobsFromIndex().then(
      (jobs) => [
        for (final job in jobs)
          if ((job.deliveryAddress ?? '').trim().isNotEmpty)
            EstimateRef(
              id: 'estimate:${_estimateJobId(job)}',
              folder: job.folder,
              deliveryDate: job.deliveryDate,
              deliveryAddress: job.deliveryAddress,
              deliveryAddressDetail: job.deliveryAddressDetail,
            ),
      ],
    );
    _scheduleEstimatesFuture!.catchError((_) {
      _scheduleEstimatesFuture = null;
      return <EstimateRef>[];
    });
  }
  return _scheduleEstimatesFuture!;
}

String _bookingDateKey(DateTime date) => DateFormat('yyyy/MM/dd').format(date);

String _scheduleDayKey(DateTime date) => DateFormat('yyyyMMdd').format(date);

/// 保存した `vehicleWork`（車 → 'setup' / 'teardown' / 'stay'）を読む。
Map<String, VehicleShare> _vehicleWorkFrom(Object? raw) => {
  if (raw is Map)
    for (final e in raw.entries)
      if (e.key is String) e.key as String: ?VehicleShare.fromStorage(e.value),
};

/// 同じ案件の予定どうしのあいだで、その車が「ずっと現場にいる」設定か。
bool _hopStaysAtSite(
  TravelHop hop,
  VehicleShare Function(ScheduleJob job, String vehicle) shareOf,
) {
  final vehicle = hop.vehicle;
  return vehicle != null &&
      hop.from.job == hop.to.job &&
      shareOf(hop.from.job, vehicle) == VehicleShare.stay;
}

/// 保存した `vehicleWork` から、「ずっと現場」で現場を出る時刻を読む。
Map<String, int> _stayUntilFrom(Object? raw) => {
  if (raw is Map)
    for (final e in raw.entries)
      if (e.key is String)
        e.key as String: ?VehicleShare.stayUntilFromStorage(e.value),
};

/// その日にかかりうる予約（1週間前から当日まで）。
Future<List<BookingRef>> _loadBookingsAround(DateTime date) async {
  final snapshot = await FirebaseFirestore.instance
      .collection('bookings')
      .where(
        'bookingDate',
        isGreaterThanOrEqualTo: _bookingDateKey(
          DateTime(date.year, date.month, date.day - 7),
        ),
      )
      .where('bookingDate', isLessThanOrEqualTo: _bookingDateKey(date))
      .get();
  return [
    for (final doc in snapshot.docs)
      BookingRef(
        id: doc.id,
        bookingDate: (doc.data()['bookingDate'] ?? '').toString(),
        customerName: (doc.data()['customerName'] ?? '').toString(),
        venueId: (doc.data()['venueId'] ?? '').toString(),
        venueName: (doc.data()['venueName'] ?? '').toString(),
        estimateJobId: (doc.data()['estimateJobId'] ?? '').toString().trim(),
      ),
  ];
}

String _departIso(DateTime date, int minutes) {
  final time = DateTime(
    date.year,
    date.month,
    date.day,
  ).add(Duration(minutes: minutes));
  return "${DateFormat("yyyy-MM-dd'T'HH:mm:00").format(time)}+09:00";
}

/// 1区間の計算結果。
class _TravelLegResult {
  final int? durationSeconds;
  final int? distanceMeters;
  final bool trafficAware;
  final String? error;

  /// 住所がなくて計算できなかった場所のID。
  final List<String> missing;

  const _TravelLegResult({
    this.durationSeconds,
    this.distanceMeters,
    this.trafficAware = false,
    this.error,
    this.missing = const [],
  });

  /// 予定に使う移動時間（地図の時間＋3分）。
  int? get minutes => durationSeconds == null
      ? null
      : travelMinutesFromSeconds(durationSeconds!);

  /// 地図（Google Maps）の移動時間そのもの（分に切り上げ）。
  int? get mapMinutes =>
      durationSeconds == null ? null : (durationSeconds! / 60).ceil();

  factory _TravelLegResult.fromJson(Map<dynamic, dynamic> json) =>
      _TravelLegResult(
        durationSeconds: (json['durationSeconds'] as num?)?.toInt(),
        distanceMeters: (json['distanceMeters'] as num?)?.toInt(),
        trafficAware: json['trafficAware'] == true,
        error: json['error'] as String?,
        missing: [
          for (final id in (json['missing'] as List?) ?? const []) '$id',
        ],
      );
}

enum _TravelStatus {
  /// 会場・予約・設定を読み込み中。
  loading,

  /// 倉庫の住所が未設定。
  noDepot,

  /// 移動時間を計算できる（一部は計算中のこともある）。
  ready,

  /// 移動時間の機能が使えない（未公開・APIキー未設定など）。
  unavailable,
}

/// 画面に出すための、その日の移動の情報。
class _DayTravelPlan {
  final DateTime date;

  /// シフト表の予定に、アプリで足した立ち寄りを加えたもの。
  final DaySchedule schedule;

  /// 車ごとの、その日の現場の予定。
  final List<TravelGroup> groups;
  final _TravelStatus status;
  final String? message;
  final String depotName;
  final Map<String, VenuePlace> venues;
  final Map<ScheduleJob, VenueMatch> matches;
  final List<TravelLeg> legs;
  final Map<TravelLeg, _TravelLegResult> results;

  /// 現場と現場のあいだと、その動き方（直行・倉庫経由）。
  final List<TravelHop> hops;
  final Map<TravelHop, HopMode> hopModes;

  /// 手で選んだ（自動ではない）あいだ。
  final Set<TravelHop> manualHops;

  /// 案件のキー → 案件。詳細シートを開いたあとに画面が作り直されても、
  /// 同じ案件を引けるようにする。
  final Map<String, ScheduleJob> jobsByKey;

  final Future<void> Function(BuildContext context, ScheduleJob job)
  changeVenue;

  /// あいだの動き方を手で決める。null なら自動に戻す。
  final Future<void> Function(TravelHop hop, HopMode? mode) setHopMode;

  /// 案件の設営・撤収の時間（分）。保存した値がなければ既定値。
  final int Function(ScheduleJob job, StopWork work) workMinutesOf;

  /// 設営・撤収の時間を保存する。null なら既定値に戻す。
  final Future<void> Function(ScheduleJob job, StopWork work, int? minutes)
  setWorkMinutes;

  /// 車が案件のどこに関わるか（設営と撤収・ずっと現場・設営だけ・撤収だけ）。
  final VehicleShare Function(ScheduleJob job, String vehicle) vehicleShareOf;

  /// 「ずっと現場」で、現場を出る時刻（撤収のない日）。決めていなければ null。
  final int? Function(ScheduleJob job, String vehicle) stayUntilOf;

  final Future<void> Function(
    ScheduleJob job,
    String vehicle,
    VehicleShare share, {
    int? stayUntil,
  })
  setVehicleShare;

  /// 立ち寄りを保存する（id が空なら新しく足す）・消す。
  final Future<void> Function(ExtraStop stop) saveExtraStop;
  final Future<void> Function(ExtraStop stop) deleteExtraStop;

  /// 最新の情報（開いたままの詳細シートを更新するため）。
  final ValueListenable<_DayTravelPlan?> updates;

  /// その日にかかりうる予約（見積を開くときに使う）。
  final List<BookingRef> bookings;

  const _DayTravelPlan({
    required this.date,
    required this.schedule,
    required this.groups,
    required this.saveExtraStop,
    required this.deleteExtraStop,
    required this.status,
    required this.depotName,
    required this.venues,
    required this.matches,
    required this.legs,
    required this.results,
    required this.hops,
    required this.hopModes,
    required this.manualHops,
    required this.jobsByKey,
    required this.changeVenue,
    required this.setHopMode,
    required this.workMinutesOf,
    required this.setWorkMinutes,
    required this.vehicleShareOf,
    required this.stayUntilOf,
    required this.setVehicleShare,
    required this.updates,
    this.bookings = const [],
    this.message,
  });

  /// 案件のお客様名から見つけた予約。見つからなければ null。
  BookingRef? bookingOf(ScheduleJob job) =>
      findJobBooking(job: job, date: date, bookings: bookings);

  /// 同じ案件の設営と撤収のあいだで、車が「ずっと現場にいる」設定か。
  bool staysAtSite(TravelHop hop) => _hopStaysAtSite(hop, vehicleShareOf);

  /// [job] と同じ案件（日付と案件名が同じもの）を、この情報の中から探す。
  ScheduleJob jobFor(ScheduleJob job) =>
      jobsByKey[scheduleJobKey(date, job)] ?? job;

  /// [vehicle] の、その日の現場の予定。現場が分かる予定がなければ null。
  TravelGroup? groupFor(String vehicle) =>
      groups.where((g) => g.vehicle == vehicle).firstOrNull;

  String placeName(String id) {
    if (id == depotPlaceId) return depotName.isEmpty ? '倉庫' : depotName;
    if (venues[id] case final venue?) return venue.name;
    for (final job in schedule.jobs) {
      if (job is ExtraStopJob && extraStopPointId(job.stop.id) == id) {
        return job.stop.placeName.isEmpty ? '地図の地点' : job.stop.placeName;
      }
    }
    return '現場';
  }

  /// 移動時間が分かっていれば、出発・到着の時刻。
  TravelTiming? timingOf(TravelLeg leg) {
    final minutes = results[leg]?.minutes;
    if (minutes == null) return null;
    final hop = leg.hop;
    if (hop != null && leg.from == null) {
      // 倉庫経由で次の現場へ：倉庫に戻った時刻から出られるか。
      final back = legs.where((l) => l.hop == hop && l.to == null).firstOrNull;
      final backMinutes = back == null ? null : results[back]?.minutes;
      if (backMinutes != null) {
        return leg.timing(minutes, readyAt: hop.from.readyAt + backMinutes);
      }
    }
    return leg.timing(minutes);
  }

  /// 倉庫に戻るあいだなら、倉庫での余裕（分）と、倉庫に着く・出る時刻。
  ({int slack, int arrive, int depart})? depotWait(TravelHop hop) {
    if (hopModes[hop] != HopMode.viaDepot) return null;
    final back = legs.where((l) => l.hop == hop && l.to == null).firstOrNull;
    final go = legs.where((l) => l.hop == hop && l.from == null).firstOrNull;
    final backMinutes = back == null ? null : results[back]?.minutes;
    final goMinutes = go == null ? null : results[go]?.minutes;
    if (backMinutes == null || goMinutes == null) return null;
    return (
      slack: depotSlackMinutes(
        hop,
        toDepotMinutes: backMinutes,
        fromDepotMinutes: goMinutes,
      ),
      arrive: hop.from.readyAt + backMinutes,
      depart: hop.to.minutes - goMinutes,
    );
  }

  /// [job] にかかわる、現場と現場のあいだ。
  List<TravelHop> hopsForJob(ScheduleJob job) => [
    for (final hop in hops)
      if (hop.from.job == job || hop.to.job == job) hop,
  ];

  /// 案件の行に出す区間（その案件へ向かう区間と、その案件から倉庫へ戻る区間）。
  /// 2台で行く案件でも同じ区間は1つにまとめる。
  List<TravelLeg> legsForJob(ScheduleJob job) {
    final seen = <String>{};
    return [
      for (final leg in legs)
        if ((leg.to?.job == job || (leg.to == null && leg.from?.job == job)) &&
            seen.add('${leg.routeKey}@${leg.to?.minutes}@${leg.from?.minutes}'))
          leg,
    ];
  }

  List<TravelLeg> legsForVehicle(String vehicle) =>
      legs.where((l) => l.vehicle == vehicle).toList(growable: false);

  /// [vehicle] が現場にいる時間帯（分）。着いてから出るまでと、
  /// 同じ現場の予定どうしのあいだ（倉庫に戻らないとき）。
  List<({int from, int to, ScheduleJob job})> siteStays(String vehicle) {
    final group = groupFor(vehicle);
    if (group == null) return const [];
    final stays = <({int from, int to, ScheduleJob job})>[];
    for (final stop in group.stops) {
      if (stop.readyAt > stop.minutes) {
        stays.add((from: stop.minutes, to: stop.readyAt, job: stop.job));
      }
    }
    for (final hop in group.hops) {
      if (hop.samePlace &&
          hopModes[hop] != HopMode.viaDepot &&
          hop.to.minutes > hop.from.readyAt) {
        stays.add((
          from: hop.from.readyAt,
          to: hop.to.minutes,
          job: hop.from.job,
        ));
      }
    }
    return stays;
  }

  /// [vehicle] が倉庫にいる時間帯（分）。出発前・倉庫経由の待ち・帰庫後。
  /// 移動時間が分からない区間の前後は、いつまでいるか分からないので含めない。
  List<({int from, int to})> depotStays(String vehicle) {
    final timed =
        [
          for (final leg in legsForVehicle(vehicle))
            (leg: leg, timing: timingOf(leg)),
        ]..sort(
          (a, b) => a.leg.approximateDepart.compareTo(b.leg.approximateDepart),
        );
    final stays = <({int from, int to})>[];
    int? since = 0;
    for (final t in timed) {
      if (t.leg.from == null) {
        if (since != null && t.timing != null && t.timing!.depart > since) {
          stays.add((from: since, to: t.timing!.depart));
        }
        since = null;
      }
      if (t.leg.to == null) since = t.timing?.arrive;
    }
    if (since != null && timed.isNotEmpty) {
      stays.add((from: since, to: 48 * 60));
    }
    return stays;
  }

  /// 時系列リストに足す「出発」「帰庫」の行。車ごとのカードに分けるので、車ごとに1行ずつ。
  List<_TravelTimelineEntry> timelineEntries() {
    final entries = <_TravelTimelineEntry>[];
    final seen = <String>{};
    for (final leg in legs) {
      final timing = timingOf(leg);
      if (timing == null) continue;
      final job = leg.to?.job ?? leg.from!.job;
      if (!seen.add('${leg.vehicle}|${leg.routeKey}@${timing.depart}')) {
        continue;
      }
      entries.add(
        _TravelTimelineEntry(
          leg: leg,
          timing: timing,
          result: results[leg]!,
          title: '${placeName(leg.fromId)} → ${placeName(leg.toId)}',
          job: job,
          // 倉庫に戻る行には、次に出るまでの倉庫での余裕を添える。
          depotSlack: leg.hop != null && leg.to == null
              ? depotWait(leg.hop!)?.slack
              : null,
        ),
      );
    }
    return entries;
  }
}

class _TravelTimelineEntry extends TimelineEntry {
  final TravelLeg leg;
  final TravelTiming timing;
  final _TravelLegResult result;

  /// 倉庫に戻ったあと、次の現場へ出るまでの余裕（分）。
  final int? depotSlack;

  _TravelTimelineEntry({
    required this.leg,
    required this.timing,
    required this.result,
    required super.title,
    required ScheduleJob super.job,
    this.depotSlack,
  }) : super(
         minutes: timing.depart,
         label: leg.to == null ? '帰庫' : '出発',
         kind: leg.to == null
             ? TimelineEntryKind.travelReturn
             : TimelineEntryKind.travel,
       );
}

/// 分を「1時間5分」「45分」の形にする。
String _formatDurationMinutes(int minutes) => minutes >= 60
    ? '${minutes ~/ 60}時間${minutes % 60 == 0 ? '' : '${minutes % 60}分'}'
    : '$minutes分';

/// 倉庫での余裕の表記。足りなければ「◯分足りません」。
String _formatDepotSlack(int slack) => slack >= 0
    ? '倉庫で${_formatDurationMinutes(slack)}の余裕'
    : '倉庫に戻ると${_formatDurationMinutes(-slack)}足りません';

String _formatTravelDuration(_TravelLegResult result) {
  final time = _formatDurationMinutes(result.minutes ?? 0);
  final distance = result.distanceMeters == null || result.distanceMeters == 0
      ? ''
      : '・${(result.distanceMeters! / 1000).toStringAsFixed(1)}km';
  return '$time$distance';
}

/// 子のウィジェットから移動の情報を取り出す。
class _TravelScope extends InheritedWidget {
  final _DayTravelPlan plan;

  const _TravelScope({required this.plan, required super.child});

  static _DayTravelPlan? maybeOf(BuildContext context) =>
      context.dependOnInheritedWidgetOfExactType<_TravelScope>()?.plan;

  @override
  bool updateShouldNotify(_TravelScope oldWidget) => oldWidget.plan != plan;
}

/// その日の会場・予約・倉庫の設定を読み、移動時間を求めて子に渡す。
class _DayScheduleTravelHost extends StatefulWidget {
  final DaySchedule schedule;
  final Widget Function(BuildContext context, _DayTravelPlan plan) builder;

  const _DayScheduleTravelHost({required this.schedule, required this.builder});

  @override
  State<_DayScheduleTravelHost> createState() => _DayScheduleTravelHostState();
}

class _DayScheduleTravelHostState extends State<_DayScheduleTravelHost> {
  final _db = FirebaseFirestore.instance;

  Map<String, VenuePlace>? _venues;
  List<BookingRef>? _bookings;
  List<EstimateRef>? _estimates;
  Map<String, VenueMatch> _links = const {};
  bool _linksLoaded = false;

  /// 見積案件ID → 用意した会場マスタのID（まだ予約になっていない案件の現場）。
  final Map<String, String> _estimateVenueIds = {};
  final Set<String> _estimateVenueResolving = {};

  /// あいだのキー → 手で選んだ動き方。
  Map<String, HopMode> _hopChoices = const {};
  bool _hopChoicesLoaded = false;

  /// 案件のキー → 保存した設営・撤収の時間（分）。
  Map<
    String,
    ({
      int? setup,
      int? teardown,
      Map<String, VehicleShare> vehicles,
      Map<String, int> stayUntil,
    })
  >
  _jobWork = const {};
  bool _jobWorkLoaded = false;

  /// アプリで足した立ち寄りと、それを加えたその日の予定。
  List<ExtraStop> _extraStops = const [];
  bool _extraStopsLoaded = false;
  late DaySchedule _schedule = widget.schedule;
  final _planNotifier = ValueNotifier<_DayTravelPlan?>(null);
  String? _depotName;
  String? _depotAddress;
  bool _settingsLoaded = false;
  String? _loadError;

  /// `routeKey@出発時刻` → 結果。
  final Map<String, _TravelLegResult> _results = {};
  final Set<String> _inFlight = {};
  String? _unavailableMessage;

  StreamSubscription<DocumentSnapshot<Map<String, dynamic>>>? _settingsSub;
  StreamSubscription<QuerySnapshot<Map<String, dynamic>>>? _linksSub;
  StreamSubscription<QuerySnapshot<Map<String, dynamic>>>? _hopChoicesSub;
  StreamSubscription<QuerySnapshot<Map<String, dynamic>>>? _jobWorkSub;
  StreamSubscription<QuerySnapshot<Map<String, dynamic>>>? _extraStopsSub;

  DateTime get _date => widget.schedule.date;

  @override
  void initState() {
    super.initState();
    _load();
  }

  @override
  void didUpdateWidget(covariant _DayScheduleTravelHost oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.schedule.date != _date) {
      _cancelSubscriptions();
      setState(() {
        _bookings = null;
        _links = const {};
        _linksLoaded = false;
        _hopChoices = const {};
        _hopChoicesLoaded = false;
        _jobWork = const {};
        _jobWorkLoaded = false;
        _extraStops = const [];
        _extraStopsLoaded = false;
        _schedule = widget.schedule;
      });
      _load();
    } else if (oldWidget.schedule != widget.schedule) {
      setState(() => _schedule = withExtraStops(widget.schedule, _extraStops));
      _scheduleRouteRequests();
    }
  }

  @override
  void dispose() {
    _cancelSubscriptions();
    _planNotifier.dispose();
    super.dispose();
  }

  void _cancelSubscriptions() {
    _settingsSub?.cancel();
    _linksSub?.cancel();
    _hopChoicesSub?.cancel();
    _jobWorkSub?.cancel();
    _jobWorkSub = null;
    _extraStopsSub?.cancel();
    _extraStopsSub = null;
    _settingsSub = null;
    _linksSub = null;
    _hopChoicesSub = null;
  }

  void _load() {
    final date = _date;
    _settingsSub = _db.doc(_scheduleSettingsDoc).snapshots().listen((doc) {
      final data = doc.data() ?? const {};
      setState(() {
        _depotName = (data['depotName'] ?? '').toString().trim();
        _depotAddress = (data['depotAddress'] ?? '').toString().trim();
        _settingsLoaded = true;
      });
      _scheduleRouteRequests();
    }, onError: _onLoadError);
    _linksSub = _db
        .collection(_scheduleVenueLinksCollection)
        .where('date', isEqualTo: _scheduleDayKey(date))
        .snapshots()
        .listen((snapshot) {
          setState(() {
            _links = {
              for (final doc in snapshot.docs)
                doc.id: VenueMatch(
                  venueId: (doc.data()['venueId'] ?? '').toString(),
                  venueName: (doc.data()['venueName'] ?? '').toString(),
                  source: VenueMatchSource.manual,
                ),
            };
            _linksLoaded = true;
          });
          _scheduleRouteRequests();
        }, onError: _onLoadError);
    _hopChoicesSub = _db
        .collection(_scheduleRouteChoicesCollection)
        .where('date', isEqualTo: _scheduleDayKey(date))
        .snapshots()
        .listen((snapshot) {
          setState(() {
            _hopChoices = {
              for (final doc in snapshot.docs)
                doc.id: doc.data()['mode'] == 'depot'
                    ? HopMode.viaDepot
                    : HopMode.direct,
            };
            _hopChoicesLoaded = true;
          });
        }, onError: _onLoadError);
    _jobWorkSub = _db
        .collection(_scheduleJobSettingsCollection)
        .where('date', isEqualTo: _scheduleDayKey(date))
        .snapshots()
        .listen((snapshot) {
          setState(() {
            _jobWork = {
              for (final doc in snapshot.docs)
                doc.id: (
                  setup: (doc.data()['setupMinutes'] as num?)?.toInt(),
                  teardown: (doc.data()['teardownMinutes'] as num?)?.toInt(),
                  vehicles: _vehicleWorkFrom(doc.data()['vehicleWork']),
                  stayUntil: _stayUntilFrom(doc.data()['vehicleWork']),
                ),
            };
            _jobWorkLoaded = true;
          });
          _scheduleRouteRequests();
        }, onError: _onLoadError);
    _extraStopsSub = _db
        .collection(_scheduleExtraStopsCollection)
        .where('date', isEqualTo: _scheduleDayKey(date))
        .snapshots()
        .listen(
          (snapshot) {
            final stops = [
              for (final doc in snapshot.docs)
                ?_extraStopFrom(doc.id, doc.data()),
            ]..sort((a, b) => a.minutes.compareTo(b.minutes));
            setState(() {
              // 地図の地点は場所IDが同じまま位置だけ変わることがあるので、調べ直す
              // （サーバー側のキャッシュは位置で引くので、API はむだに呼ばない）。
              _results.removeWhere((key, _) => key.contains('xs_'));
              _extraStops = stops;
              _extraStopsLoaded = true;
              _schedule = withExtraStops(widget.schedule, stops);
            });
            _scheduleRouteRequests();
          },
          onError: (Object error) {
            // 立ち寄りが読めなくても、シフト表の予定の移動時間は出す。
            debugPrint('extra stops load error: $error');
            if (!mounted) return;
            setState(() => _extraStopsLoaded = true);
            _scheduleRouteRequests();
          },
        );
    _loadScheduleVenues().then((venues) {
      if (!mounted) return;
      setState(() => _venues = venues);
      _scheduleRouteRequests();
    }, onError: _onLoadError);
    _loadBookingsAround(date).then((bookings) {
      if (!mounted || date != _date) return;
      setState(() => _bookings = bookings);
      _scheduleRouteRequests();
    }, onError: _onLoadError);
    _loadScheduleEstimates().then((estimates) {
      if (!mounted) return;
      setState(() => _estimates = estimates);
      _scheduleRouteRequests();
    }, onError: _onLoadError);
  }

  void _onLoadError(Object error) {
    debugPrint('day schedule travel load error: $error');
    if (!mounted) return;
    setState(() => _loadError = '会場・予約の読み込みに失敗しました');
  }

  bool get _baseReady =>
      _venues != null &&
      _bookings != null &&
      _estimates != null &&
      _linksLoaded &&
      _hopChoicesLoaded &&
      _jobWorkLoaded &&
      _extraStopsLoaded &&
      _settingsLoaded;

  Map<ScheduleJob, VenueMatch> _matchJobs() {
    final venues = _venues ?? const <String, VenuePlace>{};
    final estimates = _estimates ?? const <EstimateRef>[];
    final matches = <ScheduleJob, VenueMatch>{};
    for (final job in _schedule.jobs) {
      if (job.source != ScheduleJobSource.transport) continue;
      // 「仮」の案件はまだ確定していないので、現場の照合・移動時間の
      // 計算からは外す（見積から会場を新規登録することもしない）。
      if (job.isTentative) continue;
      if (job is ExtraStopJob) {
        matches[job] = VenueMatch(
          venueId: job.stop.placeId,
          venueName: job.stop.placeName,
          source: VenueMatchSource.manual,
        );
        continue;
      }
      final manual = _links[scheduleJobKey(_date, job)];
      final match =
          (manual != null && manual.venueId.isNotEmpty ? manual : null) ??
          matchJobVenue(
            job: job,
            date: _date,
            bookings: _bookings ?? const [],
            venues: venues,
            estimates: estimates,
            resolvedEstimateVenueIds: _estimateVenueIds,
          );
      if (match != null) {
        matches[job] = match;
      } else if (manual == null) {
        // 予約・会場名で見つからなければ、見積からも探す。まだ会場マスタに
        // 用意できていなければ、ここで用意を始める（できたら再描画される）。
        final estimate = findJobEstimate(
          job: job,
          date: _date,
          estimates: estimates,
        );
        if (estimate != null) _ensureEstimateVenueResolved(estimate);
      }
    }
    return matches;
  }

  /// 見積の納品先を、会場マスタの会場に結びつける（なければ用意する）。
  ///
  /// [_findOrCreateVenueByName] は同名の会場があればそれを使い、なければ
  /// 名前と住所だけ入れて新規登録する（会場タブの見積一覧と同じ仕組み）。
  Future<void> _ensureEstimateVenueResolved(EstimateRef estimate) async {
    if (_estimateVenueIds.containsKey(estimate.id)) return;
    if (!_estimateVenueResolving.add(estimate.id)) return;
    try {
      final venueName = (estimate.deliveryAddress ?? '').trim();
      if (venueName.isEmpty) return;
      final venueId = await _findOrCreateVenueByName(
        venueName,
        address: estimate.deliveryAddressDetail,
      );
      if (venueId == null || !mounted) return;
      setState(() => _estimateVenueIds[estimate.id] = venueId);
      final venues = await _loadScheduleVenues(refresh: true);
      if (!mounted) return;
      setState(() => _venues = venues);
      _scheduleRouteRequests();
    } catch (e) {
      debugPrint('estimate venue resolve failed: $e');
    } finally {
      _estimateVenueResolving.remove(estimate.id);
    }
  }

  String _requestKey(TravelLeg leg) =>
      '${leg.routeKey}@${_departIso(_date, leg.approximateDepart)}';

  TravelPlan _travelPlan(Map<ScheduleJob, VenueMatch> matches) => planTravel(
    _schedule,
    (job) => matches[job]?.venueId,
    workMinutesOf: _workMinutesOf,
    vehicleWorkOf: (job, vehicle) => _vehicleShareOf(job, vehicle).onlyWork,
    stayUntilOf: _stayUntilOf,
  );

  /// 「ずっと現場」で、現場を出る時刻を決めていればその時刻（撤収のない日）。
  int? _stayUntilOf(ScheduleJob job, String vehicle) =>
      _vehicleShareOf(job, vehicle) == VehicleShare.stay
      ? _jobWork[scheduleJobKey(_date, job)]?.stayUntil[vehicle]
      : null;

  /// 画面で選んだ担当。選んでいなければ、シフト表の書き方から読み取った担当。
  VehicleShare _vehicleShareOf(ScheduleJob job, String vehicle) =>
      _jobWork[scheduleJobKey(_date, job)]?.vehicles[vehicle] ??
      VehicleShare.fromSheet(job, vehicle) ??
      VehicleShare.both;

  Future<void> _setVehicleShare(
    ScheduleJob job,
    String vehicle,
    VehicleShare share, {
    int? stayUntil,
  }) {
    final saved = _jobWork[scheduleJobKey(_date, job)];
    final vehicles = {...?saved?.vehicles};
    final until = {...?saved?.stayUntil}..remove(vehicle);
    final fromSheet = VehicleShare.fromSheet(job, vehicle) ?? VehicleShare.both;
    if (share == fromSheet && share != VehicleShare.stay) {
      // シフト表から読み取れる担当と同じなら、保存しない。
      vehicles.remove(vehicle);
    } else {
      vehicles[vehicle] = share;
      if (share == VehicleShare.stay && stayUntil != null) {
        until[vehicle] = stayUntil;
      }
    }
    return _writeJobSettings(
      job,
      setup: saved?.setup,
      teardown: saved?.teardown,
      vehicles: vehicles,
      stayUntil: until,
    );
  }

  int _workMinutesOf(ScheduleJob job, StopWork work) {
    final saved = _jobWork[scheduleJobKey(_date, job)];
    return switch (work) {
      StopWork.setup => saved?.setup ?? defaultSetupMinutes,
      StopWork.teardown => saved?.teardown ?? defaultTeardownMinutes,
      StopWork.none => 0,
    };
  }

  Future<void> _setWorkMinutes(
    ScheduleJob job,
    StopWork work,
    int? minutes,
  ) async {
    if (work == StopWork.none) return;
    final saved = _jobWork[scheduleJobKey(_date, job)];
    await _writeJobSettings(
      job,
      setup: work == StopWork.setup ? minutes : saved?.setup,
      teardown: work == StopWork.teardown ? minutes : saved?.teardown,
      vehicles: saved?.vehicles ?? const {},
      stayUntil: saved?.stayUntil ?? const {},
    );
  }

  /// 案件の設定（設営・撤収の時間、車ごとの担当）をまとめて保存する。
  Future<void> _writeJobSettings(
    ScheduleJob job, {
    required int? setup,
    required int? teardown,
    required Map<String, VehicleShare> vehicles,
    required Map<String, int> stayUntil,
  }) async {
    final key = scheduleJobKey(_date, job);
    final ref = _db.collection(_scheduleJobSettingsCollection).doc(key);
    try {
      if (setup == null && teardown == null && vehicles.isEmpty) {
        await ref.delete();
      } else {
        await ref.set({
          'setupMinutes': ?setup,
          'teardownMinutes': ?teardown,
          if (vehicles.isNotEmpty)
            'vehicleWork': {
              for (final e in vehicles.entries)
                e.key: e.value == VehicleShare.stay
                    ? VehicleShare.stayStorageValue(stayUntil[e.key])
                    : e.value.storageValue,
            },
          'jobTitle': job.title,
          'date': _scheduleDayKey(_date),
          'updatedAt': FieldValue.serverTimestamp(),
        });
      }
    } catch (e) {
      debugPrint('job settings save failed: $e');
      if (!mounted) return;
      ScaffoldMessenger.of(
        context,
      ).showSnackBar(SnackBar(content: Text('保存できませんでした: $e')));
    }
  }

  /// 「ずっと現場にいる」ならそのまま、手で選んだ動き方があればそれ、
  /// なければ移動時間から自動で決める。
  HopMode _modeOf(TravelHop hop) =>
      hop.touchesDepot || _hopStaysAtSite(hop, _vehicleShareOf)
      ? HopMode.direct
      : _hopChoices[scheduleHopKey(_date, hop)] ??
            autoHopMode(
              hop,
              toDepotMinutes: _results[_requestKey(hop.toDepotLeg)]?.minutes,
              fromDepotMinutes:
                  _results[_requestKey(hop.fromDepotLeg)]?.minutes,
            );

  void _scheduleRouteRequests() {
    // build 中の setState を避けるため、フレームの後で呼ぶ。
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (mounted) _requestMissingRoutes();
    });
  }

  Future<void> _requestMissingRoutes() async {
    if (!_baseReady || (_depotAddress ?? '').isEmpty) return;
    if (_unavailableMessage != null) return;
    // 直行・倉庫経由のどちらになってもよいよう、両方の区間を調べる。
    final legs = _travelPlan(_matchJobs()).candidateLegs();
    final pending = <String, TravelLeg>{};
    final samePlace = <String>[];
    for (final leg in legs) {
      final key = _requestKey(leg);
      if (_results.containsKey(key) || _inFlight.contains(key)) continue;
      // 同じ場所どうし（倉庫に立ち寄ってから倉庫に戻る など）は調べない。
      if (leg.fromId == leg.toId) {
        samePlace.add(key);
        continue;
      }
      pending[key] = leg;
    }
    if (samePlace.isNotEmpty) {
      setState(() {
        for (final key in samePlace) {
          _results[key] = const _TravelLegResult(
            durationSeconds: 0,
            distanceMeters: 0,
          );
        }
      });
    }
    if (pending.isEmpty) return;
    setState(() => _inFlight.addAll(pending.keys));

    final entries = pending.entries.toList(growable: false);
    final callable = FirebaseFunctions.instance.httpsCallable(
      'computeTravelTimes',
    );
    try {
      for (var i = 0; i < entries.length; i += _travelLegsPerCall) {
        final chunk = entries.skip(i).take(_travelLegsPerCall).toList();
        final response = await callable.call<Map<String, dynamic>>({
          'legs': [
            for (final e in chunk)
              {
                'from': e.value.fromId,
                'to': e.value.toId,
                'departAt': _departIso(_date, e.value.approximateDepart),
              },
          ],
        });
        final results = (response.data['results'] as List?) ?? const [];
        if (!mounted) return;
        setState(() {
          for (var j = 0; j < chunk.length && j < results.length; j++) {
            final result = _TravelLegResult.fromJson(results[j] as Map);
            _results[chunk[j].key] = result;
            if (result.error == 'api-denied') {
              _unavailableMessage =
                  'Google Maps（Routes API）が使えませんでした。APIの有効化とキーを確認してください';
            }
          }
        });
      }
    } on FirebaseFunctionsException catch (e) {
      debugPrint('computeTravelTimes failed: ${e.code} ${e.message}');
      if (!mounted) return;
      setState(() {
        _unavailableMessage = switch (e.code) {
          'not-found' => '移動時間の計算機能がまだ公開されていません',
          'failed-precondition' => 'Google Maps（Routes API）のキーが設定されていません',
          _ => '移動時間を取得できませんでした',
        };
      });
    } catch (e) {
      debugPrint('computeTravelTimes failed: $e');
      if (!mounted) return;
      setState(() => _unavailableMessage = '移動時間を取得できませんでした');
    } finally {
      if (mounted) {
        setState(() => _inFlight.removeAll(pending.keys));
      }
    }
  }

  Future<void> _retry() async {
    setState(() {
      _unavailableMessage = null;
      _loadError = null;
      _results.removeWhere((_, r) => r.error != null);
    });
    if (_venues == null) {
      _loadScheduleVenues(refresh: true).then((v) {
        if (mounted) setState(() => _venues = v);
        _scheduleRouteRequests();
      }, onError: _onLoadError);
    }
    if (_bookings == null) {
      _loadBookingsAround(_date).then((b) {
        if (mounted) setState(() => _bookings = b);
        _scheduleRouteRequests();
      }, onError: _onLoadError);
    }
    if (_estimates == null) {
      _loadScheduleEstimates(refresh: true).then((e) {
        if (mounted) setState(() => _estimates = e);
        _scheduleRouteRequests();
      }, onError: _onLoadError);
    }
    _scheduleRouteRequests();
  }

  Future<void> _changeVenue(BuildContext context, ScheduleJob job) async {
    final venues = _venues ?? await _loadScheduleVenues();
    if (!context.mounted) return;
    final key = scheduleJobKey(_date, job);
    final hasManual = _links.containsKey(key);
    final picked = await _showVenuePicker(
      context,
      venues: venues,
      initialQuery: job.title,
      canReset: hasManual,
    );
    if (picked == null) return;
    final ref = _db.collection(_scheduleVenueLinksCollection).doc(key);
    try {
      if (picked.id.isEmpty) {
        await ref.delete();
      } else {
        await ref.set({
          'venueId': picked.id,
          'venueName': picked.name,
          'jobTitle': job.title,
          'date': _scheduleDayKey(_date),
          'updatedAt': FieldValue.serverTimestamp(),
        });
      }
    } catch (e) {
      if (!context.mounted) return;
      ScaffoldMessenger.of(
        context,
      ).showSnackBar(SnackBar(content: Text('現場を保存できませんでした: $e')));
    }
  }

  Future<void> _setHopMode(TravelHop hop, HopMode? mode) async {
    final ref = _db
        .collection(_scheduleRouteChoicesCollection)
        .doc(scheduleHopKey(_date, hop));
    try {
      if (mode == null) {
        await ref.delete();
      } else {
        await ref.set({
          'mode': mode == HopMode.viaDepot ? 'depot' : 'direct',
          'date': _scheduleDayKey(_date),
          'updatedAt': FieldValue.serverTimestamp(),
        });
      }
    } catch (e) {
      debugPrint('route choice save failed: $e');
      if (!mounted) return;
      ScaffoldMessenger.of(
        context,
      ).showSnackBar(SnackBar(content: Text('保存できませんでした: $e')));
    }
  }

  ExtraStop? _extraStopFrom(String id, Map<String, dynamic> data) {
    final vehicle = (data['vehicle'] ?? '').toString();
    final placeId = (data['placeId'] ?? '').toString();
    final minutes = (data['minutes'] as num?)?.toInt();
    if (vehicle.isEmpty || placeId.isEmpty || minutes == null) return null;
    return ExtraStop(
      id: id,
      vehicle: vehicle,
      purpose: (data['purpose'] ?? '').toString(),
      placeId: placeId,
      placeName: (data['placeName'] ?? '').toString(),
      minutes: minutes,
      stayMinutes: (data['stayMinutes'] as num?)?.toInt() ?? 0,
      lat: (data['lat'] as num?)?.toDouble(),
      lng: (data['lng'] as num?)?.toDouble(),
    );
  }

  Future<void> _saveExtraStop(ExtraStop stop) async {
    final collection = _db.collection(_scheduleExtraStopsCollection);
    final ref = stop.id.isEmpty ? collection.doc() : collection.doc(stop.id);
    try {
      await ref.set({
        'date': _scheduleDayKey(_date),
        'vehicle': stop.vehicle,
        'purpose': stop.purpose,
        // 地図で選んだ地点は、この立ち寄り自身を場所として指す。
        'placeId': stop.isMapPoint ? extraStopPointId(ref.id) : stop.placeId,
        'placeName': stop.placeName,
        'minutes': stop.minutes,
        'stayMinutes': stop.stayMinutes,
        if (stop.isMapPoint) ...{'lat': stop.lat, 'lng': stop.lng},
        'updatedAt': FieldValue.serverTimestamp(),
      });
    } catch (e) {
      debugPrint('extra stop save failed: $e');
      if (!mounted) return;
      ScaffoldMessenger.of(
        context,
      ).showSnackBar(SnackBar(content: Text('立ち寄りを保存できませんでした: $e')));
    }
  }

  Future<void> _deleteExtraStop(ExtraStop stop) async {
    try {
      await _db.collection(_scheduleExtraStopsCollection).doc(stop.id).delete();
    } catch (e) {
      debugPrint('extra stop delete failed: $e');
      if (!mounted) return;
      ScaffoldMessenger.of(
        context,
      ).showSnackBar(SnackBar(content: Text('立ち寄りを消せませんでした: $e')));
    }
  }

  @override
  Widget build(BuildContext context) {
    final matches = _baseReady ? _matchJobs() : <ScheduleJob, VenueMatch>{};
    final travelPlan = _baseReady ? _travelPlan(matches) : const TravelPlan([]);
    final hops = travelPlan.hops;
    final hopModes = {for (final hop in hops) hop: _modeOf(hop)};
    final legs = travelPlan.resolve((hop) => hopModes[hop]!);
    final results = <TravelLeg, _TravelLegResult>{
      for (final leg in legs) leg: ?_results[_requestKey(leg)],
    };
    final _TravelStatus status;
    if (_loadError != null || _unavailableMessage != null) {
      status = _TravelStatus.unavailable;
    } else if (!_baseReady) {
      status = _TravelStatus.loading;
    } else if ((_depotAddress ?? '').isEmpty) {
      status = _TravelStatus.noDepot;
    } else {
      status = _TravelStatus.ready;
    }
    final plan = _DayTravelPlan(
      date: _date,
      status: status,
      message: _loadError ?? _unavailableMessage,
      depotName: _depotName ?? '',
      venues: _venues ?? const {},
      matches: matches,
      legs: legs,
      results: results,
      hops: hops,
      hopModes: hopModes,
      manualHops: {
        for (final hop in hops)
          if (_hopChoices.containsKey(scheduleHopKey(_date, hop))) hop,
      },
      jobsByKey: {
        for (final job in _schedule.jobs) scheduleJobKey(_date, job): job,
      },
      schedule: _schedule,
      groups: travelPlan.groups,
      saveExtraStop: _saveExtraStop,
      deleteExtraStop: _deleteExtraStop,
      changeVenue: _changeVenue,
      setHopMode: _setHopMode,
      workMinutesOf: _workMinutesOf,
      setWorkMinutes: _setWorkMinutes,
      vehicleShareOf: _vehicleShareOf,
      stayUntilOf: _stayUntilOf,
      setVehicleShare: _setVehicleShare,
      updates: _planNotifier,
      bookings: _bookings ?? const [],
    );
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (mounted) _planNotifier.value = plan;
    });

    Widget? banner;
    if (status == _TravelStatus.noDepot) {
      // 倉庫の住所は固定（アプリからは編集しない）。
      banner = const _TravelBanner(
        icon: Icons.warehouse_outlined,
        message: '倉庫の住所が登録されていないため、移動時間を出せません',
      );
    } else if (status == _TravelStatus.unavailable) {
      banner = _TravelBanner(
        icon: Icons.error_outline,
        message: plan.message ?? '移動時間を取得できませんでした',
        actionLabel: '再試行',
        onAction: _retry,
        isError: true,
      );
    }

    return _TravelScope(
      plan: plan,
      child: Column(
        children: [
          ?banner,
          Expanded(child: widget.builder(context, plan)),
        ],
      ),
    );
  }
}

class _TravelBanner extends StatelessWidget {
  final IconData icon;
  final String message;
  final String? actionLabel;
  final VoidCallback? onAction;
  final bool isError;

  const _TravelBanner({
    required this.icon,
    required this.message,
    this.actionLabel,
    this.onAction,
    this.isError = false,
  });

  @override
  Widget build(BuildContext context) {
    final color = isError ? AppColors.danger : AppColors.textSecondary;
    return Container(
      width: double.infinity,
      padding: const EdgeInsets.fromLTRB(12, 4, 4, 4),
      color: isError ? AppColors.dangerBackground : AppColors.subtleFill,
      child: Row(
        children: [
          Icon(icon, size: 18, color: color),
          const SizedBox(width: 8),
          Expanded(
            child: Text(message, style: TextStyle(fontSize: 12, color: color)),
          ),
          if (actionLabel != null)
            TextButton(onPressed: onAction, child: Text(actionLabel!)),
        ],
      ),
    );
  }
}

/// 会場マスタから現場を選ぶ。「自動に戻す」を選ぶと id が空の VenuePlace を返す。
Future<VenuePlace?> _showVenuePicker(
  BuildContext context, {
  required Map<String, VenuePlace> venues,
  required String initialQuery,
  required bool canReset,
}) {
  final all = venues.values.where((v) => v.name.isNotEmpty).toList()
    ..sort((a, b) => a.name.compareTo(b.name));
  return showAppBottomSheet<VenuePlace>(
    context: context,
    builder: (context) {
      var query = '';
      return StatefulBuilder(
        builder: (context, setSheetState) {
          final key = venueMatchKey(query);
          final hits = key.isEmpty
              ? all
              : all
                    .where(
                      (v) =>
                          venueMatchKey(v.name).contains(key) ||
                          venueMatchKey(v.address).contains(key),
                    )
                    .toList(growable: false);
          return SafeArea(
            child: SizedBox(
              height: MediaQuery.sizeOf(context).height * 0.75,
              child: Column(
                children: [
                  Padding(
                    padding: const EdgeInsets.fromLTRB(16, 16, 16, 4),
                    child: Text(
                      '現場を選ぶ：$initialQuery',
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                      style: const TextStyle(
                        fontSize: 16,
                        fontWeight: FontWeight.w700,
                      ),
                    ),
                  ),
                  Padding(
                    padding: const EdgeInsets.symmetric(horizontal: 16),
                    child: TextField(
                      autofocus: true,
                      decoration: const InputDecoration(
                        prefixIcon: Icon(Icons.search),
                        hintText: '会場名・住所で検索',
                      ),
                      onChanged: (v) => setSheetState(() => query = v),
                    ),
                  ),
                  if (canReset)
                    ListTile(
                      leading: const Icon(Icons.auto_fix_high_outlined),
                      title: const Text('自動で探す（選び直しを取り消す）'),
                      onTap: () => Navigator.pop(
                        context,
                        const VenuePlace(id: '', name: '', address: ''),
                      ),
                    ),
                  Expanded(
                    child: hits.isEmpty
                        ? const Center(
                            child: Text(
                              '見つかりません。会場タブで登録してください',
                              style: TextStyle(color: AppColors.textSecondary),
                            ),
                          )
                        : ListView.builder(
                            itemCount: math.min(hits.length, 100),
                            itemBuilder: (context, i) {
                              final v = hits[i];
                              return ListTile(
                                dense: true,
                                title: Text(v.name),
                                subtitle: Text(
                                  v.hasAddress ? v.address : '住所未登録',
                                  maxLines: 1,
                                  overflow: TextOverflow.ellipsis,
                                  style: TextStyle(
                                    color: v.hasAddress
                                        ? AppColors.textSecondary
                                        : AppColors.danger,
                                  ),
                                ),
                                onTap: () => Navigator.pop(context, v),
                              );
                            },
                          ),
                  ),
                ],
              ),
            ),
          );
        },
      );
    },
  );
}

/// 詳細シートの「現場・移動」欄。開いたまま直行・倉庫経由を切り替えられるよう、
/// 最新の情報で描き直す。
class _JobTravelSection extends StatelessWidget {
  final ScheduleJob job;
  final _DayTravelPlan plan;

  const _JobTravelSection({required this.job, required this.plan});

  @override
  Widget build(BuildContext context) {
    return ValueListenableBuilder<_DayTravelPlan?>(
      valueListenable: plan.updates,
      builder: (context, latest, _) {
        final current = latest ?? plan;
        return _JobTravelSectionBody(job: current.jobFor(job), plan: current);
      },
    );
  }
}

class _JobTravelSectionBody extends StatelessWidget with _TravelSectionParts {
  final ScheduleJob job;
  @override
  final _DayTravelPlan plan;

  const _JobTravelSectionBody({required this.job, required this.plan});

  @override
  Widget build(BuildContext context) {
    final match = plan.matches[job];
    final venue = match == null ? null : plan.venues[match.venueId];
    // 車ごとの一日の流れ。案件に書かれた車の順で、車未記入ならこの案件だけの予定。
    final flows = <({String? vehicle, TravelGroup? group})>[
      for (final v in job.vehicles) (vehicle: v, group: plan.groupFor(v)),
      for (final g in plan.groups)
        if (g.vehicle == null && g.stops.any((s) => s.job == job))
          (vehicle: null, group: g),
    ];
    // 流れの中に出ていれば、設営・撤収はそちらで選ぶ。
    final inFlow = flows.any(
      (f) => f.group?.stops.any((s) => s.job == job) ?? false,
    );
    final extra = job is ExtraStopJob ? (job as ExtraStopJob).stop : null;
    final sourceLabel = switch (match?.source) {
      _ when extra != null => 'アプリで足した立ち寄り',
      VenueMatchSource.manual => '手で選択',
      VenueMatchSource.booking => '予約から自動',
      VenueMatchSource.estimate => '見積から自動',
      VenueMatchSource.venueName => '会場名から自動',
      null => '',
    };

    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        if (flows.isNotEmpty) ...[
          // 流れに出ているときは、シートの上部に見出しと閉じるボタンがある。
          if (!inFlow)
            const Text(
              '車ごとの動き',
              style: TextStyle(fontSize: 12, color: AppColors.textSecondary),
            ),
          for (final f in flows) _vehicleCard(f.vehicle, f.group),
        ],
        // 流れに出ていない（現場が分からない・車がない）ときだけ、現場を選べるようにする。
        if (!inFlow) ...[
          const Text(
            '現場',
            style: TextStyle(fontSize: 12, color: AppColors.textSecondary),
          ),
          const SizedBox(height: 4),
          Container(
            width: double.infinity,
            padding: const EdgeInsets.all(10),
            decoration: BoxDecoration(
              border: Border.all(color: AppColors.dividerGrey),
              borderRadius: BorderRadius.circular(8),
            ),
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Row(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    const Icon(Icons.place_outlined, size: 18),
                    const SizedBox(width: 6),
                    Expanded(
                      child: Column(
                        crossAxisAlignment: CrossAxisAlignment.start,
                        children: [
                          Text(
                            match?.venueName ?? '現場が分かりません',
                            style: TextStyle(
                              fontWeight: FontWeight.w700,
                              color: match == null
                                  ? AppColors.textSecondary
                                  : null,
                            ),
                          ),
                          if (venue != null)
                            Text(
                              venue.hasAddress
                                  ? venue.address
                                  : '住所未登録（会場タブで登録）',
                              style: TextStyle(
                                fontSize: 12,
                                color: venue.hasAddress
                                    ? AppColors.textSecondary
                                    : AppColors.danger,
                              ),
                            ),
                          if (sourceLabel.isNotEmpty)
                            Text(
                              sourceLabel,
                              style: const TextStyle(
                                fontSize: 11,
                                color: AppColors.textSecondary,
                              ),
                            ),
                        ],
                      ),
                    ),
                  ],
                ),
                if (!inFlow)
                  for (final work in [StopWork.setup, StopWork.teardown])
                    if (job.milestones.any((m) => stopWorkOf(m.label) == work))
                      _workChooser(context, job, work),
                if (!inFlow && match != null && job.hasTime) ...[
                  const SizedBox(height: 8),
                  Text(
                    plan.status == _TravelStatus.noDepot
                        ? '倉庫の住所が未設定のため、移動時間は出せません'
                        : '移動の区間がありません',
                    style: const TextStyle(
                      fontSize: 12,
                      color: AppColors.textSecondary,
                    ),
                  ),
                ],
                const SizedBox(height: 4),
                Wrap(
                  spacing: 4,
                  children: [
                    if (extra != null) ...[
                      TextButton.icon(
                        onPressed: () => _showExtraStopEditor(
                          context,
                          plan,
                          existing: extra,
                        ),
                        icon: const Icon(Icons.edit_outlined, size: 18),
                        label: const Text('立ち寄りを編集'),
                      ),
                      TextButton.icon(
                        onPressed: () async {
                          if (await _confirmDeleteExtraStop(context, extra) &&
                              context.mounted) {
                            Navigator.of(context).pop();
                            await plan.deleteExtraStop(extra);
                          }
                        },
                        icon: const Icon(Icons.delete_outline, size: 18),
                        label: const Text('削除'),
                      ),
                    ] else
                      TextButton.icon(
                        onPressed: () async {
                          Navigator.of(context).pop();
                          await plan.changeVenue(context, job);
                        },
                        icon: const Icon(
                          Icons.edit_location_alt_outlined,
                          size: 18,
                        ),
                        label: Text(match == null ? '現場を選ぶ' : '現場を変更'),
                      ),
                    if (venue != null && venue.hasAddress)
                      TextButton.icon(
                        onPressed: () => launchUrl(
                          Uri.https('www.google.com', '/maps/dir/', {
                            'api': '1',
                            'destination': venue.address,
                            'travelmode': 'driving',
                          }),
                          mode: LaunchMode.externalApplication,
                        ),
                        icon: const Icon(Icons.map_outlined, size: 18),
                        label: const Text('地図で開く'),
                      ),
                  ],
                ),
              ],
            ),
          ),
        ],
      ],
    );
  }

  /// 車1台ぶんのカード：その車の一日の流れ（この案件を目立たせる）。
  Widget _vehicleCard(String? vehicle, TravelGroup? group) {
    final color = vehicle == null
        ? _noVehicleColor
        : (_vehicleColorMap[vehicle] ?? _noVehicleColor);
    return _StripedCard(
      color: color,
      margin: const EdgeInsets.only(top: 6),
      padding: const EdgeInsets.fromLTRB(10, 8, 10, 8),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Row(
            children: [
              Icon(Icons.local_shipping_outlined, size: 18, color: color),
              const SizedBox(width: 6),
              Text(
                vehicle == null ? '車なし' : '$vehicleの一日',
                style: TextStyle(fontWeight: FontWeight.w700, color: color),
              ),
            ],
          ),
          _VehicleDayFlow(plan: plan, vehicle: vehicle, group: group),
        ],
      ),
    );
  }
}

/// 設営・撤収の時間を分で入力する（0〜600分）。やめたら null。
Future<int?> _askWorkMinutes(
  BuildContext context, {
  required String title,
  required int initial,
}) => showDialog<int>(
  context: context,
  builder: (context) => _WorkMinutesDialog(title: title, initial: initial),
);

class _WorkMinutesDialog extends StatefulWidget {
  final String title;
  final int initial;

  const _WorkMinutesDialog({required this.title, required this.initial});

  @override
  State<_WorkMinutesDialog> createState() => _WorkMinutesDialogState();
}

class _WorkMinutesDialogState extends State<_WorkMinutesDialog> {
  late final _controller = TextEditingController(text: '${widget.initial}');

  /// Firestore のルールと同じ上限。
  static const _max = 600;

  int? get _value {
    final v = int.tryParse(_controller.text.trim());
    return v == null || v < 0 || v > _max ? null : v;
  }

  @override
  void dispose() {
    _controller.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final value = _value;
    return AlertDialog(
      title: Text(widget.title),
      content: TextField(
        controller: _controller,
        autofocus: true,
        keyboardType: TextInputType.number,
        inputFormatters: [FilteringTextInputFormatter.digitsOnly],
        decoration: InputDecoration(
          suffixText: '分',
          helperText: value == null
              ? '0〜$_max分で入力してください'
              : _formatDurationMinutes(value),
        ),
        onChanged: (_) => setState(() {}),
        onSubmitted: (_) {
          if (_value != null) Navigator.pop(context, _value);
        },
      ),
      actions: [
        TextButton(
          onPressed: () => Navigator.pop(context),
          child: const Text('やめる'),
        ),
        TextButton(
          onPressed: value == null ? null : () => Navigator.pop(context, value),
          child: const Text('決める'),
        ),
      ],
    );
  }
}

/// 詳細シートと車の一日のシートで使う、設営・撤収・あいだ・区間の表示。
mixin _TravelSectionParts {
  _DayTravelPlan get plan;

  /// 設営・撤収の時間を選ぶ。
  Widget _workChooser(BuildContext context, ScheduleJob job, StopWork work) {
    final minutes = plan.workMinutesOf(job, work);
    final isSetup = work == StopWork.setup;
    final milestone = job.milestones
        .where((m) => stopWorkOf(m.label) == work && m.time.sortKey != null)
        .firstOrNull;
    final until = milestone == null
        ? ''
        : '（${formatMinutes(milestone.time.sortKey!)}〜'
              '${formatMinutes(milestone.time.sortKey! + minutes)}）';
    return Padding(
      padding: const EdgeInsets.only(top: 6),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Text(
            '${isSetup ? '設営' : '撤収'} '
            '${_formatDurationMinutes(minutes)}$until',
            style: const TextStyle(fontSize: 12, fontWeight: FontWeight.w600),
          ),
          const SizedBox(height: 2),
          Wrap(
            spacing: 4,
            runSpacing: 4,
            children: [
              for (final choice in {
                ...stopWorkMinuteChoices,
                minutes,
              }.toList()..sort())
                ChoiceChip(
                  label: Text(_formatDurationMinutes(choice)),
                  selected: choice == minutes,
                  visualDensity: VisualDensity.compact,
                  labelStyle: const TextStyle(fontSize: 12),
                  onSelected: (_) => plan.setWorkMinutes(
                    job,
                    work,
                    choice ==
                            (isSetup
                                ? defaultSetupMinutes
                                : defaultTeardownMinutes)
                        ? null
                        : choice,
                  ),
                ),
              // 30分より短い・1時間30分より長いときは、分を入力して決める。
              ActionChip(
                avatar: const Icon(Icons.edit_outlined, size: 16),
                label: const Text('自由入力'),
                visualDensity: VisualDensity.compact,
                labelStyle: const TextStyle(fontSize: 12),
                onPressed: () async {
                  final picked = await _askWorkMinutes(
                    context,
                    title: isSetup ? '設営の時間' : '撤収の時間',
                    initial: minutes,
                  );
                  if (picked == null) return;
                  await plan.setWorkMinutes(
                    job,
                    work,
                    picked ==
                            (isSetup
                                ? defaultSetupMinutes
                                : defaultTeardownMinutes)
                        ? null
                        : picked,
                  );
                },
              ),
            ],
          ),
        ],
      ),
    );
  }

  /// 現場と現場のあいだ：直行・倉庫経由の切り替えと、その区間。
  Widget _hopBlock(BuildContext context, TravelHop hop) {
    final mode = plan.hopModes[hop] ?? HopMode.direct;
    final isManual = plan.manualHops.contains(hop);
    final legs = [
      for (final leg in plan.legs)
        if (leg.hop == hop) leg,
    ];
    String stop(TravelStop s) =>
        '${s.milestone.label.isEmpty ? '' : s.milestone.label}'
        '${formatMinutes(s.minutes)} ${plan.placeName(s.placeId)}';

    return Container(
      margin: const EdgeInsets.only(bottom: 6),
      padding: const EdgeInsets.fromLTRB(8, 6, 8, 4),
      decoration: BoxDecoration(
        color: AppColors.subtleFill,
        borderRadius: BorderRadius.circular(8),
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Text(
            '${stop(hop.from)} → ${stop(hop.to)}',
            style: const TextStyle(fontSize: 12),
          ),
          const SizedBox(height: 4),
          if (plan.staysAtSite(hop))
            const Text(
              'ずっと現場にいる（案件カードで設定）',
              style: TextStyle(fontSize: 12, fontWeight: FontWeight.w600),
            )
          else if (!hop.touchesDepot)
            Wrap(
              spacing: 6,
              crossAxisAlignment: WrapCrossAlignment.center,
              children: [
                ChoiceChip(
                  label: Text(hop.samePlace ? '現場で待機' : '直行'),
                  selected: mode == HopMode.direct,
                  visualDensity: VisualDensity.compact,
                  onSelected: (_) => plan.setHopMode(hop, HopMode.direct),
                ),
                ChoiceChip(
                  label: const Text('倉庫に戻る'),
                  selected: mode == HopMode.viaDepot,
                  visualDensity: VisualDensity.compact,
                  onSelected: (_) => plan.setHopMode(hop, HopMode.viaDepot),
                ),
                if (isManual)
                  TextButton(
                    onPressed: () => plan.setHopMode(hop, null),
                    child: const Text('自動に戻す'),
                  )
                else
                  const Text(
                    '自動',
                    style: TextStyle(
                      fontSize: 11,
                      color: AppColors.textSecondary,
                    ),
                  ),
              ],
            ),
          if (legs.isEmpty)
            const Padding(
              padding: EdgeInsets.only(top: 4, bottom: 2),
              child: Text(
                '移動なし（そのまま現場にいる）',
                style: TextStyle(fontSize: 12, color: AppColors.textSecondary),
              ),
            )
          else
            for (final leg in legs) ...[
              _legLine(leg),
              // 倉庫に戻る区間と、倉庫から出る区間のあいだに、倉庫での余裕を挟む。
              if (leg.to == null) ?_depotWaitLine(hop),
            ],
        ],
      ),
    );
  }

  /// 倉庫での余裕の行（倉庫に戻るあいだで、移動時間が分かっているときだけ）。
  Widget? _depotWaitLine(TravelHop hop) {
    final wait = plan.depotWait(hop);
    if (wait == null) return null;
    final color = wait.slack >= 0
        ? AppColors.brandOrangeDark
        : AppColors.danger;
    return Padding(
      padding: const EdgeInsets.only(bottom: 4),
      child: Row(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Icon(Icons.warehouse_outlined, size: 16, color: color),
          const SizedBox(width: 6),
          Expanded(
            child: Text(
              '${_formatDepotSlack(wait.slack)}'
              '（${formatMinutes(wait.arrive)}着 → ${formatMinutes(wait.depart)}発）',
              style: TextStyle(
                fontSize: 12,
                fontWeight: FontWeight.w700,
                color: color,
              ),
            ),
          ),
        ],
      ),
    );
  }

  Widget _legLine(TravelLeg leg) {
    final result = plan.results[leg];
    final timing = plan.timingOf(leg);
    final route = '${plan.placeName(leg.fromId)} → ${plan.placeName(leg.toId)}';
    final String detail;
    var warn = false;
    if (result == null) {
      detail = plan.status == _TravelStatus.ready ? '計算中…' : '—';
    } else if (result.error == 'no-address') {
      detail = '住所が未登録のため計算できません';
      warn = true;
    } else if (result.error == 'daily-limit') {
      // 無料枠に収めるための、1日の計算回数の上限（Cloud Functions 側）。
      detail = '今日の計算回数の上限に達しました（明日以降に計算します）';
    } else if (timing == null) {
      detail = '計算できませんでした';
      warn = true;
    } else {
      // 予定は「地図の時間＋3分」で考える。内訳も出しておく。
      final duration =
          '${_formatTravelDuration(result)}'
          '${result.mapMinutes != null && result.mapMinutes! > 0 ? '・地図${result.mapMinutes}分＋$travelBufferMinutes分' : ''}';
      if (leg.to == null) {
        detail =
            '$duration（${formatMinutes(timing.depart)}発 → ${formatMinutes(timing.arrive)}着）';
      } else {
        detail = '$duration（${formatMinutes(timing.depart)}までに出発）';
        warn = !timing.fits;
      }
    }
    return Padding(
      padding: const EdgeInsets.only(bottom: 4),
      child: Row(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Icon(
            warn ? Icons.warning_amber_rounded : Icons.local_shipping_outlined,
            size: 16,
            color: warn ? AppColors.danger : AppColors.textSecondary,
          ),
          const SizedBox(width: 6),
          Expanded(
            child: Text.rich(
              TextSpan(
                children: [
                  TextSpan(text: '$route\n'),
                  TextSpan(
                    text: warn && timing != null && !timing.fits
                        ? '$detail  前の予定から間に合いません'
                        : detail,
                    style: TextStyle(
                      fontSize: 12,
                      color: warn ? AppColors.danger : AppColors.textSecondary,
                    ),
                  ),
                ],
              ),
              style: const TextStyle(fontSize: 13),
            ),
          ),
        ],
      ),
    );
  }
}
