part of '../main.dart';

// --- シフト表から組み上げる ZAIKI の1日のスケジュール ---

/// シフト表CSVを日付ごとの行に分けたもの。
class _ShiftSheetData {
  final Map<DateTime, List<String>> rowsByDate;
  final List<String> roster;

  const _ShiftSheetData({required this.rowsByDate, required this.roster});
}

/// シフト表の ZAIKI 列だけを使うので、それより右の列は正規化しない。
const int _dayScheduleColumnCount = ZaikiShiftColumns.off + 1;

Future<_ShiftSheetData> _fetchShiftSheetForSchedule() async {
  final response = await http.get(Uri.parse(_dateExtractCsvUrl));
  if (response.statusCode != 200) {
    throw Exception('シフトCSVの取得に失敗しました (status: ${response.statusCode})');
  }
  final records = _parseCsvRecords(_decodeCsvBytes(response.bodyBytes));
  final rowsByDate = indexShiftRowsByDate(records).map(
    (date, row) => MapEntry(
      date,
      row
          .take(_dayScheduleColumnCount)
          .map(_normalizeCsvDisplayText)
          .toList(growable: false),
    ),
  );
  return _ShiftSheetData(
    rowsByDate: rowsByDate,
    roster: collectStaffRoster(rowsByDate.values),
  );
}

class DayScheduleScreen extends StatefulWidget {
  final DateTime? initialDate;

  /// 最初に開くタブ（0: 時系列、1: 車両別）。
  final int initialTab;

  const DayScheduleScreen({super.key, this.initialDate, this.initialTab = 0});

  @override
  State<DayScheduleScreen> createState() => _DayScheduleScreenState();
}

class _DayScheduleScreenState extends State<DayScheduleScreen> {
  late Future<_ShiftSheetData> _sheetFuture;
  late DateTime _date;

  /// 隠した案件のキー（日付ごとに別物として扱われるので、日をまたいでも
  /// 他の日の案件には影響しない）。
  final Set<String> _hiddenJobKeys = {};

  @override
  void initState() {
    super.initState();
    final base = widget.initialDate ?? DateTime.now();
    _date = DateTime(base.year, base.month, base.day);
    _sheetFuture = _fetchShiftSheetForSchedule();
  }

  Future<void> _reload() async {
    setState(() => _sheetFuture = _fetchShiftSheetForSchedule());
    _loadScheduleVenues(refresh: true);
    await _sheetFuture;
  }

  /// スケジュールを遡って見られるのはここまで（今日から3日前まで）。
  DateTime get _minDate {
    final today = DateTime.now();
    return DateTime(
      today.year,
      today.month,
      today.day,
    ).subtract(const Duration(days: 3));
  }

  void _moveDay(int delta) {
    final next = DateTime(_date.year, _date.month, _date.day + delta);
    if (next.isBefore(_minDate)) return;
    setState(() => _date = next);
  }

  Future<void> _pickDate() async {
    final picked = await showDatePicker(
      context: context,
      initialDate: _date,
      firstDate: _minDate,
      lastDate: DateTime(_date.year + 2),
      locale: const Locale('ja'),
    );
    if (picked != null) {
      setState(() => _date = DateTime(picked.year, picked.month, picked.day));
    }
  }

  void _hideJob(ScheduleJob job) {
    setState(() => _hiddenJobKeys.add(scheduleJobKey(_date, job)));
  }

  /// タブを再選択した際に今日の日付表示に戻す。
  void resetToInitialState() {
    final today = DateTime.now();
    setState(() => _date = DateTime(today.year, today.month, today.day));
  }

  Future<void> _showHiddenJobsDialog(
    BuildContext context,
    List<ScheduleJob> hiddenJobs,
  ) {
    return showDialog<void>(
      context: context,
      builder: (ctx) => StatefulBuilder(
        builder: (ctx, setDialogState) {
          final remaining = hiddenJobs
              .where((j) => _hiddenJobKeys.contains(scheduleJobKey(_date, j)))
              .toList(growable: false);
          if (remaining.isEmpty) {
            Future.microtask(() {
              if (ctx.mounted) Navigator.of(ctx).maybePop();
            });
          }
          return AlertDialog(
            backgroundColor: AppColors.surface,
            surfaceTintColor: Colors.transparent,
            title: const Text('隠した案件'),
            content: SizedBox(
              width: 360,
              child: Column(
                mainAxisSize: MainAxisSize.min,
                children: [
                  for (final job in remaining)
                    ListTile(
                      contentPadding: EdgeInsets.zero,
                      dense: true,
                      title: Text(
                        '${job.isTentative ? '[仮] ' : ''}${job.title}',
                        style: const TextStyle(fontSize: 13),
                      ),
                      trailing: TextButton(
                        onPressed: () {
                          setState(
                            () => _hiddenJobKeys.remove(
                              scheduleJobKey(_date, job),
                            ),
                          );
                          setDialogState(() {});
                        },
                        child: const Text('表示する'),
                      ),
                    ),
                ],
              ),
            ),
            actions: [
              if (remaining.length > 1)
                TextButton(
                  onPressed: () {
                    setState(() {
                      for (final job in remaining) {
                        _hiddenJobKeys.remove(scheduleJobKey(_date, job));
                      }
                    });
                    Navigator.pop(ctx);
                  },
                  child: const Text('すべて表示する'),
                ),
              TextButton(
                onPressed: () => Navigator.pop(ctx),
                child: const Text('閉じる'),
              ),
            ],
          );
        },
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    final today = DateTime.now();
    final isToday =
        _date.year == today.year &&
        _date.month == today.month &&
        _date.day == today.day;

    return DefaultTabController(
      length: 2,
      initialIndex: widget.initialTab,
      child: Scaffold(
        appBar: AppBar(
          title: const Text('1日のスケジュール'),
          actions: [
            IconButton(
              tooltip: 'シフト表',
              icon: const Icon(Icons.table_chart_outlined),
              onPressed: () => Navigator.of(context).push(
                MaterialPageRoute<void>(
                  builder: (_) => const ShiftSplitScreen(),
                ),
              ),
            ),
            IconButton(
              tooltip: '再読み込み',
              icon: const Icon(Icons.refresh),
              onPressed: _reload,
            ),
          ],
          bottom: PreferredSize(
            preferredSize: const Size.fromHeight(96),
            child: Column(
              children: [
                Row(
                  mainAxisAlignment: MainAxisAlignment.center,
                  children: [
                    IconButton(
                      tooltip: '前の日',
                      icon: const Icon(Icons.chevron_left),
                      onPressed: _date.isAfter(_minDate)
                          ? () => _moveDay(-1)
                          : null,
                    ),
                    TextButton.icon(
                      onPressed: _pickDate,
                      icon: const Icon(Icons.calendar_today, size: 18),
                      label: Text(
                        DateFormat('M月d日(E)', 'ja').format(_date) +
                            (isToday ? '  今日' : ''),
                        style: const TextStyle(
                          fontSize: 16,
                          fontWeight: FontWeight.w600,
                        ),
                      ),
                    ),
                    IconButton(
                      tooltip: '次の日',
                      icon: const Icon(Icons.chevron_right),
                      onPressed: () => _moveDay(1),
                    ),
                  ],
                ),
                const TabBar(
                  tabs: [
                    Tab(text: '時系列'),
                    Tab(text: '車両別'),
                  ],
                ),
              ],
            ),
          ),
        ),
        body: FutureBuilder<_ShiftSheetData>(
          future: _sheetFuture,
          builder: (context, snapshot) {
            if (snapshot.connectionState != ConnectionState.done) {
              return const LoadingView();
            }
            if (snapshot.hasError || snapshot.data == null) {
              return ErrorRetryView(
                message: 'シフト表の読み込みに失敗しました',
                onRetry: _reload,
              );
            }
            final sheet = snapshot.data!;
            final row = sheet.rowsByDate[_date];
            if (row == null) {
              return const EmptyStateView(
                message: 'この日のシフトはまだシフト表にありません',
                icon: Icons.event_busy_outlined,
              );
            }
            final parsed = parseZaikiDaySchedule(
              date: _date,
              row: row,
              roster: sheet.roster,
            );
            final hiddenForDate = parsed.jobs
                .where((j) => _hiddenJobKeys.contains(scheduleJobKey(_date, j)))
                .toList(growable: false);
            final schedule = hiddenForDate.isEmpty
                ? parsed
                : DaySchedule(
                    date: parsed.date,
                    staff: parsed.staff,
                    offStaff: parsed.offStaff,
                    jobs: parsed.jobs
                        .where(
                          (j) => !_hiddenJobKeys.contains(
                            scheduleJobKey(_date, j),
                          ),
                        )
                        .toList(growable: false),
                  );
            if (schedule.isEmpty) {
              return const EmptyStateView(
                message: 'この日のZAIKIの予定はありません',
                icon: Icons.event_available_outlined,
              );
            }
            const colors = _ScheduleColors();
            return Column(
              children: [
                if (hiddenForDate.isNotEmpty)
                  Material(
                    color: AppColors.subtleFill,
                    child: InkWell(
                      onTap: () =>
                          _showHiddenJobsDialog(context, hiddenForDate),
                      child: Padding(
                        padding: const EdgeInsets.symmetric(
                          horizontal: 16,
                          vertical: 8,
                        ),
                        child: Row(
                          children: [
                            const Icon(
                              Icons.visibility_off_outlined,
                              size: 16,
                              color: AppColors.textSecondary,
                            ),
                            const SizedBox(width: 6),
                            Text(
                              '隠した案件 ${hiddenForDate.length}件',
                              style: const TextStyle(
                                fontSize: 12,
                                color: AppColors.textSecondary,
                              ),
                            ),
                            const Spacer(),
                            const Text(
                              '表示する',
                              style: TextStyle(
                                fontSize: 12,
                                fontWeight: FontWeight.w600,
                                color: AppColors.brandOrangeDark,
                              ),
                            ),
                          ],
                        ),
                      ),
                    ),
                  ),
                Expanded(
                  child: _DayScheduleTravelHost(
                    schedule: schedule,
                    // 立ち寄りを足した予定（travel.schedule）を表示する。
                    builder: (context, travel) => TabBarView(
                      children: [
                        _DayScheduleTimelineView(
                          schedule: travel.schedule,
                          colors: colors,
                          travel: travel,
                          onRefresh: _reload,
                        ),
                        _DayScheduleGanttView(
                          schedule: travel.schedule,
                          isToday: isToday,
                          colors: colors,
                          travel: travel,
                          onHideJob: _hideJob,
                        ),
                      ],
                    ),
                  ),
                ),
              ],
            );
          },
        ),
      ),
    );
  }
}

// ---------------------------------------------------------------------------
// 共通の見た目
// ---------------------------------------------------------------------------

const Color _storeJobColor = Color(0xFF5E8C6A);

Color _jobColor(ScheduleJob job) => job.source == ScheduleJobSource.transport
    ? AppColors.brandOrange
    : _storeJobColor;

String _jobSourceLabel(ScheduleJob job) =>
    job.source == ScheduleJobSource.transport ? 'トラポ' : '店頭';

/// 車ごとの色。どの日に表示しても同じ車は同じ色になる。
const Map<String, Color> _vehicleColorMap = {
  vehicleRegius: Color(0xFF3E6FB0), // ブルー
  vehicleHiace: Color(0xFF8E5BA6), // パープル
  vehicleRental1: Color(0xFF2A9D8F), // ティール
  vehicleRental2: Color(0xFFD08A1E), // アンバー
  vehicleRental: Color(0xFF5E8C3A), // グリーン（ﾚﾝﾀ①②のどちらか不明）
};

/// 車が書かれていない案件の色。
const Color _noVehicleColor = Color(0xFFB8B2A6);

/// 車両ごとの色分け。案件のバー・スタッフの行・車の行を、その案件で使う車の色で塗る。
/// 車が複数の案件は縞になる。
class _ScheduleColors {
  const _ScheduleColors();

  Color vehicle(String name) => _vehicleColorMap[name] ?? _noVehicleColor;

  /// 案件の代表色（車が複数なら最初の車）。
  Color of(ScheduleJob job) =>
      job.vehicles.isEmpty ? _noVehicleColor : vehicle(job.vehicles.first);

  List<Color> forJob(ScheduleJob job) => job.vehicles.isEmpty
      ? const [_noVehicleColor]
      : job.vehicles.map(vehicle).toList(growable: false);
}

/// 複数の色を上から順に縞にしたグラデーション（色の境目はぼかさない）。
Gradient _stripes(List<Color> colors, {double opacity = 1}) {
  final faded = colors
      .map((c) => c.withValues(alpha: c.a * opacity))
      .toList(growable: false);
  if (faded.length == 1) {
    return LinearGradient(colors: [faded.first, faded.first]);
  }
  final stops = <double>[];
  final expanded = <Color>[];
  for (var i = 0; i < faded.length; i++) {
    stops
      ..add(i / faded.length)
      ..add((i + 1) / faded.length);
    expanded
      ..add(faded[i])
      ..add(faded[i]);
  }
  return LinearGradient(
    begin: Alignment.topCenter,
    end: Alignment.bottomCenter,
    colors: expanded,
    stops: stops,
  );
}

/// 担当者・車のタグを並べる。
class _StaffVehicleTags extends StatelessWidget {
  final ScheduleJob job;
  final _ScheduleColors colors;

  const _StaffVehicleTags({required this.job, required this.colors});

  @override
  Widget build(BuildContext context) {
    if (job.staff.isEmpty && job.vehicles.isEmpty) {
      return const SizedBox.shrink();
    }
    return Wrap(
      spacing: 4,
      runSpacing: 4,
      children: [
        for (final s in job.staff) _SmallTag(s),
        for (final v in job.vehicles)
          _SmallTag('🚐 $v', color: colors.vehicle(v)),
      ],
    );
  }
}

String _formatSpan(TimeSpan span) {
  final start = span.start == null ? '' : formatMinutes(span.start!);
  final end = span.end == null ? '' : formatMinutes(span.end!);
  if (span.start != null && span.end != null && span.start == span.end) {
    return start;
  }
  if (span.start != null && span.end == null) return '$start〜';
  if (span.start == null) return '〜$end';
  return '$start〜$end';
}

class _SmallTag extends StatelessWidget {
  final String text;
  final Color color;

  const _SmallTag(this.text, {this.color = AppColors.textSecondary});

  @override
  Widget build(BuildContext context) {
    return Container(
      padding: const EdgeInsets.symmetric(horizontal: 6, vertical: 2),
      decoration: BoxDecoration(
        color: color.withValues(alpha: 0.12),
        borderRadius: BorderRadius.circular(6),
        border: Border.all(color: color.withValues(alpha: 0.4)),
      ),
      child: Text(
        text,
        style: TextStyle(
          fontSize: 11,
          color: color,
          fontWeight: FontWeight.w600,
        ),
      ),
    );
  }
}

void _showJobDetailSheet(
  BuildContext context,
  ScheduleJob job,
  _ScheduleColors colors,
) {
  // シートは別のルートに出るので、移動の情報は開く前に取り出しておく。
  final travel = _TravelScope.maybeOf(context);
  final showTravel =
      travel != null &&
      !job.isCancelled &&
      job.source == ScheduleJobSource.transport;
  // 車の一日の流れに出る案件は、車ごとの動きだけを出す。
  // 流れに出ない（現場が分からない・店頭など）ときは、案件の情報も出す。
  final onlyFlow =
      showTravel &&
      travel.groups.any((g) => g.stops.any((s) => s.job == travel.jobFor(job)));
  showAppBottomSheet<void>(
    context: context,
    builder: (context) => SafeArea(
      child: Padding(
        padding: const EdgeInsets.fromLTRB(20, 16, 20, 24),
        child: SingleChildScrollView(
          child: SelectionArea(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              mainAxisSize: MainAxisSize.min,
              children: [
                if (onlyFlow)
                  Row(
                    children: [
                      const Expanded(
                        child: Text(
                          '車ごとの動き',
                          style: TextStyle(
                            fontSize: 17,
                            fontWeight: FontWeight.w700,
                          ),
                        ),
                      ),
                      IconButton(
                        tooltip: '閉じる',
                        icon: const Icon(Icons.close),
                        onPressed: () => Navigator.of(context).pop(),
                      ),
                    ],
                  ),
                if (!onlyFlow) ...[
                  Wrap(
                    spacing: 6,
                    runSpacing: 6,
                    children: [
                      _SmallTag(_jobSourceLabel(job), color: _jobColor(job)),
                      if (job.section != null) _SmallTag(job.section!),
                      if (job.isTentative)
                        const _SmallTag('仮', color: AppColors.brandOrangeDark),
                      if (job.isCancelled)
                        const _SmallTag('キャンセル', color: AppColors.danger),
                      for (final p in job.progress) _SmallTag(p),
                    ],
                  ),
                  const SizedBox(height: 10),
                  Text(
                    job.title,
                    style: const TextStyle(
                      fontSize: 18,
                      fontWeight: FontWeight.w700,
                    ),
                  ),
                  if (job.milestones.isNotEmpty) ...[
                    const SizedBox(height: 12),
                    for (final m in job.milestones)
                      Padding(
                        padding: const EdgeInsets.only(bottom: 4),
                        child: Row(
                          children: [
                            SizedBox(
                              width: 96,
                              child: Text(
                                _formatSpan(m.time),
                                style: const TextStyle(
                                  fontWeight: FontWeight.w700,
                                  fontFeatures: [FontFeature.tabularFigures()],
                                ),
                              ),
                            ),
                            Text(m.label.isEmpty ? '時刻' : m.label),
                          ],
                        ),
                      ),
                  ],
                  if (job.staff.isNotEmpty || job.vehicles.isNotEmpty) ...[
                    const SizedBox(height: 12),
                    _StaffVehicleTags(job: job, colors: colors),
                  ],
                ],
                if (showTravel) ...[
                  if (!onlyFlow) const SizedBox(height: 12),
                  _JobTravelSection(job: job, plan: travel),
                ],
                if (!onlyFlow && job.details.isNotEmpty) ...[
                  const SizedBox(height: 12),
                  const Text(
                    'シフト表の記載',
                    style: TextStyle(
                      fontSize: 12,
                      color: AppColors.textSecondary,
                    ),
                  ),
                  const SizedBox(height: 4),
                  Container(
                    width: double.infinity,
                    padding: const EdgeInsets.all(10),
                    decoration: BoxDecoration(
                      color: AppColors.subtleFill,
                      borderRadius: BorderRadius.circular(8),
                    ),
                    child: Text(job.details.join('\n')),
                  ),
                ],
              ],
            ),
          ),
        ),
      ),
    ),
  );
}

// ---------------------------------------------------------------------------
// スタッフ別（ガント）
// ---------------------------------------------------------------------------

class _DayScheduleGanttView extends StatelessWidget {
  final DaySchedule schedule;
  final bool isToday;
  final _ScheduleColors colors;
  final _DayTravelPlan? travel;
  final void Function(ScheduleJob job)? onHideJob;

  const _DayScheduleGanttView({
    required this.schedule,
    required this.isToday,
    required this.colors,
    this.travel,
    this.onHideJob,
  });

  static const double _labelWidth = 112;
  static const double _hourWidth = 96;
  static const double _rowHeight = 56;
  static const double _headerHeight = 28;
  static const double _sectionHeight = 28;

  /// 行の上下の余白。移動・設営撤収の帯も、この余白を除いて
  /// 案件のバーとまったく同じ高さ・文字サイズで描く。
  static const double _infoStripHeight = 14;

  /// 移動・設営撤収の帯の最小幅。短い時間でも文字が隠れないように、
  /// 実際の時間の幅より横に伸びることを許す。
  static const double _infoStripMinWidth = 44;

  /// 終わりが書かれていない出勤を、どこまで描くか（営業終了の目安）。
  static const int _defaultShiftEnd = 19 * 60;

  @override
  Widget build(BuildContext context) {
    final jobs =
        schedule.jobs.where((j) => !j.isCancelled && j.span != null).toList()
          ..sort((a, b) => a.span!.start!.compareTo(b.span!.start!));

    // 表示する時間の範囲（7時〜22時を基本に、はみ出す予定があれば広げる）。
    final travelTimings = [
      for (final leg in travel?.legs ?? const <TravelLeg>[])
        ?travel!.timingOf(leg),
    ];
    final points = <int>[
      for (final s in schedule.staff) ...[?s.time.start, ?s.time.end],
      for (final j in jobs) ...[j.span!.start!, j.span!.end!],
      for (final t in travelTimings) ...[t.depart, t.arrive],
    ];
    var startHour = 7;
    var endHour = 22;
    for (final p in points) {
      startHour = math.min(startHour, p ~/ 60);
      endHour = math.max(endHour, (p + 59) ~/ 60);
    }
    startHour = startHour.clamp(0, 23);
    endHour = endHour.clamp(startHour + 1, 32);
    final rangeStart = startHour * 60;
    final rangeEnd = endHour * 60;
    final gridWidth = (endHour - startHour) * _hourWidth;

    double x(int minutes) =>
        (minutes.clamp(rangeStart, rangeEnd) - rangeStart) / 60 * _hourWidth;

    final now = DateTime.now();
    final nowMinutes = now.hour * 60 + now.minute;
    final showNow =
        isToday && nowMinutes >= rangeStart && nowMinutes <= rangeEnd;

    // 左の名前欄と右の時間軸を、同じ高さの行で組み立てる。
    final labelCells = <Widget>[];
    final gridCells = <Widget>[];

    void addSection(String title) {
      labelCells.add(
        Container(
          height: _sectionHeight,
          alignment: Alignment.centerLeft,
          padding: const EdgeInsets.only(left: 12),
          color: AppColors.subtleFill,
          child: Text(
            title,
            style: const TextStyle(
              fontSize: 12,
              fontWeight: FontWeight.w700,
              color: AppColors.textSecondary,
            ),
          ),
        ),
      );
      gridCells.add(
        Container(height: _sectionHeight, color: AppColors.subtleFill),
      );
    }

    // 車ごとの行。その車を使う案件を並べ、同じ車の予定が重なっていないかを見られるようにする。
    {
      final vehicles = [
        for (final v in knownVehicles)
          if (jobs.any((j) => j.vehicles.contains(v))) v,
      ];
      if (vehicles.isNotEmpty) {
        addSection('車 (${vehicles.length})');
        for (final vehicle in vehicles) {
          labelCells.add(
            _GanttVehicleLabel(
              vehicle: vehicle,
              color: colors.vehicle(vehicle),
              height: _rowHeight,
            ),
          );
          gridCells.add(
            SizedBox(
              height: _rowHeight,
              width: gridWidth,
              child: Stack(
                clipBehavior: Clip.none,
                children: [
                  // 現場にいるあいだ（着いてから出るまで）を車の色で塗る。
                  for (final stay
                      in travel?.siteStays(vehicle) ??
                          const <({int from, int to, ScheduleJob job})>[])
                    ?_buildSiteStay(
                      context,
                      stay,
                      x,
                      color: colors.vehicle(vehicle),
                    ),
                  for (final job in jobs.where(
                    (j) => j.vehicles.contains(vehicle),
                  ))
                    _buildJobBar(
                      context,
                      job,
                      x,
                      fill: [colors.vehicle(vehicle)],
                      captionOverride: job.title,
                    ),
                  // 倉庫にいるあいだは、案件のバーの上をグレーにする。
                  for (final job in jobs.where(
                    (j) => j.vehicles.contains(vehicle),
                  ))
                    for (final stay
                        in travel?.depotStays(vehicle) ??
                            const <({int from, int to})>[])
                      ?_buildDepotShade(job, stay, x),
                  for (final job in jobs.where(
                    (j) => j.vehicles.contains(vehicle),
                  ))
                    ..._buildWorkStrips(job, x, color: colors.vehicle(vehicle)),
                  for (final leg
                      in travel?.legsForVehicle(vehicle) ?? const <TravelLeg>[])
                    ?_buildTravelSegment(
                      leg,
                      x,
                      color: colors.vehicle(vehicle),
                    ),
                  for (final hop in travel?.hops ?? const <TravelHop>[])
                    if (hop.vehicle == vehicle) ?_buildDepotWait(hop, x),
                ],
              ),
            ),
          );
        }
      }
    }

    if (jobs.isNotEmpty) {
      addSection('案件・予約 (${jobs.length})');
      for (final job in jobs) {
        labelCells.add(
          _GanttJobLabel(
            job: job,
            height: _rowHeight,
            colors: colors,
            onHide: onHideJob == null ? null : () => onHideJob!(job),
          ),
        );
        gridCells.add(
          SizedBox(
            height: _rowHeight,
            width: gridWidth,
            child: Stack(
              clipBehavior: Clip.none,
              children: [
                _buildJobBar(context, job, x),
                ..._buildWorkStrips(job, x, color: colors.of(job)),
                // 移動は行の下端の帯に、案件のバーより手前に描く
                // （現場にいるあいだに倉庫へ戻る移動もバーに隠れないように）。
                for (final leg
                    in travel?.legsForJob(job) ?? const <TravelLeg>[])
                  ?_buildTravelSegment(leg, x, color: colors.of(job)),
              ],
            ),
          ),
        );
      }
    }

    // 「スタッフ欄へ」ボタンで飛ぶ位置（ここまでの行の高さ。時刻の見出しは固定表示なので含めない）。
    final sectionCount = labelCells.whereType<Container>().length;
    final staffSectionTop =
        sectionCount * _sectionHeight +
        (labelCells.length - sectionCount) * _rowHeight;
    addSection('スタッフ (${schedule.staff.length})');
    for (final staff in schedule.staff) {
      final staffJobs = jobs
          .where((j) => j.staff.contains(staff.name))
          .toList(growable: false);
      labelCells.add(_GanttStaffLabel(staff: staff, height: _rowHeight));
      gridCells.add(
        SizedBox(
          height: _rowHeight,
          width: gridWidth,
          child: Stack(
            clipBehavior: Clip.none,
            children: [
              ..._buildShiftBar(staff, x, rangeStart, rangeEnd),
              for (final u in staff.unavailable)
                _buildUnavailable(u, x, rangeStart, rangeEnd),
              for (final job in staffJobs)
                _buildStaffJobSegment(context, job, x),
            ],
          ),
        ),
      );
    }

    // 時刻の見出し（横スクロールは本体と連動させつつ、縦スクロールでは流れないようにする）。
    final header = SizedBox(
      width: gridWidth,
      height: _headerHeight,
      child: Stack(
        children: [
          for (var h = startHour; h <= endHour; h++)
            Positioned(
              left: (h - startHour) * _hourWidth + 4,
              top: 6,
              child: Text(
                '$h',
                style: const TextStyle(
                  fontSize: 11,
                  color: AppColors.textSecondary,
                ),
              ),
            ),
        ],
      ),
    );

    final grid = SizedBox(
      width: gridWidth,
      child: Stack(
        children: [
          // 1時間ごとの縦線。
          Positioned.fill(
            child: CustomPaint(
              painter: _HourGridPainter(
                hours: endHour - startHour,
                hourWidth: _hourWidth,
                top: 0,
              ),
            ),
          ),
          Column(crossAxisAlignment: CrossAxisAlignment.start, children: gridCells),
          if (showNow)
            Positioned(
              left: x(nowMinutes) - 1,
              top: 0,
              bottom: 0,
              child: Container(width: 2, color: AppColors.danger),
            ),
        ],
      ),
    );

    // 今日なら現在時刻あたり、それ以外は最初の出勤・案件あたりから表示する。
    final firstPoint = points.isEmpty ? rangeStart : points.reduce(math.min);
    final focus = showNow ? nowMinutes - 120 : firstPoint - 30;
    final initialOffset = math.max(0.0, x(focus));

    return Column(
      children: [
        _GanttLegend(
          schedule: schedule,
          colors: colors,
          hasTravel: travelTimings.isNotEmpty,
        ),
        Expanded(
          child: _GanttTimelinePanel(
            key: ValueKey(schedule.date),
            labelWidth: _labelWidth,
            headerHeight: _headerHeight,
            staffSectionTop: staffSectionTop,
            initialOffset: initialOffset,
            header: header,
            labelCells: labelCells,
            grid: grid,
          ),
        ),
      ],
    );
  }

  /// 移動の区間（出発から到着まで）。移動時間が分かっていなければ null。
  Widget? _buildTravelSegment(
    TravelLeg leg,
    double Function(int) x, {
    required Color color,
  }) {
    final plan = travel;
    final timing = plan?.timingOf(leg);
    final result = plan?.results[leg];
    if (plan == null || timing == null || result == null) return null;
    final left = x(timing.depart);
    final width = math.max(x(timing.arrive) - left, _infoStripMinWidth);
    final warn = !timing.fits;
    final lineColor = warn ? AppColors.danger : color;
    return Positioned(
      left: left,
      width: width,
      top: _infoStripHeight,
      bottom: _infoStripHeight,
      child: Tooltip(
        message:
            '${plan.placeName(leg.fromId)} → ${plan.placeName(leg.toId)}\n'
            '${_formatTravelDuration(result)}'
            '（${formatMinutes(timing.depart)}発 ${formatMinutes(timing.arrive)}着）'
            '${warn ? '\n前の予定から間に合いません' : ''}',
        child: Container(
          alignment: Alignment.center,
          decoration: BoxDecoration(
            // バーの上に重なるので、透けない色にする。
            color: Color.alphaBlend(
              lineColor.withValues(alpha: warn ? 0.18 : 0.14),
              AppColors.surface,
            ),
            borderRadius: BorderRadius.circular(6),
            border: Border.all(
              color: lineColor.withValues(alpha: warn ? 0.9 : 0.55),
              width: warn ? 1.5 : 1,
            ),
          ),
          child: Text(
            '${warn ? '⚠' : '→'}${result.minutes}分',
            maxLines: 1,
            softWrap: false,
            overflow: TextOverflow.clip,
            style: TextStyle(
              fontSize: 11,
              height: 1,
              fontWeight: FontWeight.w700,
              color: Color.lerp(lineColor, AppColors.textPrimary, 0.2),
            ),
          ),
        ),
      ),
    );
  }

  /// 設営・撤収の時間の帯（行の上端）。
  /// 設営・撤収の帯が実際に描かれる範囲（案件のバーの左端からの相対位置、
  /// ピクセル）。帯には最低幅があるので、時刻だけでなく[_buildWorkStrips]
  /// と同じ最低幅込みで計算し、重なり・隣接するものはひとつにまとめる。
  List<(double, double)> _workStripPixelRanges(
    ScheduleJob job,
    double Function(int) x,
    double barLeft,
  ) {
    final plan = travel;
    if (plan == null || job.isCancelled) return const [];
    final ranges = <(double, double)>[];
    for (final m in job.milestones) {
      final work = stopWorkOf(m.label);
      if (m.time.sortKey == null || work == StopWork.none) continue;
      final start = m.time.sortKey!;
      final minutes = plan.workMinutesOf(job, work);
      final segLeft = x(start) - barLeft;
      final segWidth = math.max(
        x(start + minutes) - x(start),
        _infoStripMinWidth,
      );
      ranges.add((segLeft, segLeft + segWidth));
    }
    ranges.sort((a, b) => a.$1.compareTo(b.$1));
    final merged = <(double, double)>[];
    for (final r in ranges) {
      if (merged.isNotEmpty && r.$1 <= merged.last.$2) {
        merged[merged.length - 1] = (
          merged.last.$1,
          math.max(merged.last.$2, r.$2),
        );
      } else {
        merged.add(r);
      }
    }
    return merged;
  }

  List<Widget> _buildWorkStrips(
    ScheduleJob job,
    double Function(int) x, {
    required Color color,
  }) {
    final plan = travel;
    if (plan == null ||
        job.isCancelled ||
        job.source != ScheduleJobSource.transport) {
      return const [];
    }
    return [
      for (final m in job.milestones)
        if (m.time.sortKey != null && stopWorkOf(m.label) != StopWork.none)
          () {
            final work = stopWorkOf(m.label);
            final minutes = plan.workMinutesOf(job, work);
            final start = m.time.sortKey!;
            final left = x(start);
            final width = math.max(
              x(start + minutes) - left,
              _infoStripMinWidth,
            );
            final label = '${work == StopWork.setup ? '設営' : '撤収'}$minutes分';
            return Positioned(
              left: left,
              width: width,
              top: _infoStripHeight,
              bottom: _infoStripHeight,
              child: Tooltip(
                message:
                    '$label（${formatMinutes(start)}〜${formatMinutes(start + minutes)}）',
                child: Container(
                  alignment: Alignment.center,
                  decoration: BoxDecoration(
                    color: Color.alphaBlend(
                      color.withValues(alpha: 0.25),
                      AppColors.surface,
                    ),
                    borderRadius: BorderRadius.circular(6),
                  ),
                  child: Text(
                    label,
                    maxLines: 1,
                    softWrap: false,
                    overflow: TextOverflow.clip,
                    style: TextStyle(
                      fontSize: 11,
                      height: 1,
                      fontWeight: FontWeight.w600,
                      color: Color.lerp(color, AppColors.textPrimary, 0.3),
                    ),
                  ),
                ),
              ),
            );
          }(),
    ];
  }

  /// 車が現場にいる時間の帯。押すと案件の詳細を開く。
  Widget? _buildSiteStay(
    BuildContext context,
    ({int from, int to, ScheduleJob job}) stay,
    double Function(int) x, {
    required Color color,
  }) {
    final left = x(stay.from);
    final width = x(stay.to) - left;
    if (width <= 0) return null;
    return Positioned(
      left: left,
      width: width,
      top: _infoStripHeight,
      bottom: _infoStripHeight,
      child: GestureDetector(
        onTap: () => _showJobDetailSheet(context, stay.job, colors),
        child: Tooltip(
          message:
              '現場にいる ${formatMinutes(stay.from)}〜${formatMinutes(stay.to)}',
          child: Container(
            decoration: BoxDecoration(
              color: color.withValues(alpha: 0.45),
              borderRadius: BorderRadius.circular(6),
            ),
          ),
        ),
      ),
    );
  }

  /// 案件のバーのうち、車が倉庫にいる時間の部分をグレーで覆う。
  Widget? _buildDepotShade(
    ScheduleJob job,
    ({int from, int to}) stay,
    double Function(int) x,
  ) {
    final span = job.span;
    if (span == null || span.start == null || span.end == null) return null;
    final from = math.max(stay.from, span.start!);
    final to = math.min(stay.to, span.end!);
    if (to <= from) return null;
    final left = x(from);
    final width = x(to) - left;
    if (width <= 0) return null;
    return Positioned(
      left: left,
      width: width,
      top: _infoStripHeight,
      bottom: _infoStripHeight,
      // 下のバーを押せるよう、タップは通す。
      child: IgnorePointer(
        child: Container(
          alignment: Alignment.center,
          decoration: BoxDecoration(
            color: Color.alphaBlend(
              AppColors.textSecondary.withValues(alpha: 0.35),
              AppColors.surface,
            ),
            borderRadius: BorderRadius.circular(6),
          ),
          child: Text(
            width >= 40 ? '倉庫' : '',
            maxLines: 1,
            softWrap: false,
            overflow: TextOverflow.clip,
            style: const TextStyle(
              fontSize: 11,
              height: 1,
              color: Colors.white,
              fontWeight: FontWeight.w700,
            ),
          ),
        ),
      ),
    );
  }

  /// 倉庫に戻っているあいだ（倉庫に着いてから次へ出るまで）の帯。
  Widget? _buildDepotWait(TravelHop hop, double Function(int) x) {
    final plan = travel;
    final wait = plan?.depotWait(hop);
    if (plan == null || wait == null || wait.slack <= 0) return null;
    final left = x(wait.arrive);
    final width = math.max(x(wait.depart) - left, _infoStripMinWidth * 1.5);
    final label =
        '${plan.placeName(depotPlaceId)} ${_formatDurationMinutes(wait.slack)}';
    return Positioned(
      left: left,
      width: width,
      top: _infoStripHeight,
      bottom: _infoStripHeight,
      child: Tooltip(
        message:
            '${_formatDepotSlack(wait.slack)}\n'
            '${formatMinutes(wait.arrive)}着 → ${formatMinutes(wait.depart)}発',
        child: Container(
          alignment: Alignment.center,
          decoration: BoxDecoration(
            color: AppColors.subtleFill,
            borderRadius: BorderRadius.circular(6),
            border: Border.all(color: AppColors.dividerGrey),
          ),
          child: Text(
            label,
            maxLines: 1,
            softWrap: false,
            overflow: TextOverflow.clip,
            style: const TextStyle(
              fontSize: 11,
              height: 1,
              fontWeight: FontWeight.w600,
              color: AppColors.textSecondary,
            ),
          ),
        ),
      ),
    );
  }

  Widget _buildJobBar(
    BuildContext context,
    ScheduleJob job,
    double Function(int) x, {
    List<Color>? fill,
    String? captionOverride,
  }) {
    final span = job.span!;
    final barColors = fill ?? colors.forJob(job);
    final opacity = job.isTentative ? 0.45 : 1.0;
    final left = x(span.start!);
    final isPoint = span.start == span.end;
    final width = isPoint ? 0.0 : x(span.end!) - left;
    final caption =
        captionOverride ??
        job.milestones
            // 設営・撤収のある予定は、その帯（同じ高さで重ねて描く）に
            // 任せて、ここでは重複させない。
            .where((m) => stopWorkOf(m.label) == StopWork.none)
            .map(
              (m) => '${m.label.isEmpty ? '' : m.label}${_formatSpan(m.time)}',
            )
            .join(' → ');

    if (isPoint) {
      return Positioned(
        left: left - 7,
        top: 0,
        bottom: 0,
        child: GestureDetector(
          onTap: () => _showJobDetailSheet(context, job, colors),
          child: Row(
            children: [
              Container(
                width: 14,
                height: 14,
                decoration: BoxDecoration(
                  gradient: _stripes(barColors, opacity: opacity),
                  shape: BoxShape.circle,
                  border: Border.all(color: Colors.white, width: 2),
                ),
              ),
              const SizedBox(width: 4),
              // 車の行などでバーと重なっても読めるよう、下地を敷く。
              Container(
                padding: const EdgeInsets.symmetric(horizontal: 4),
                decoration: BoxDecoration(
                  color: AppColors.surface.withValues(alpha: 0.9),
                  borderRadius: BorderRadius.circular(4),
                ),
                child: Text(
                  caption,
                  style: TextStyle(
                    fontSize: 11,
                    color: Color.lerp(
                      barColors.first,
                      AppColors.textPrimary,
                      0.25,
                    )!.withValues(alpha: opacity),
                  ),
                ),
              ),
            ],
          ),
        ),
      );
    }

    // 設営・撤収の帯（同じ高さで重ねて描く）と文字が重ならないよう、
    // 先頭・末尾にかかる帯の分だけ、文字はその内側に寄せる。帯には
    // 最低幅があるので、時刻ではなく実際に描かれるピクセルの範囲で見る。
    final barWidth = math.max(width, 6.0);
    final stripRanges = _workStripPixelRanges(job, x, left);
    var textLeft = 0.0;
    var textRight = barWidth;
    for (final r in stripRanges) {
      if (r.$1 <= textLeft) textLeft = math.max(textLeft, r.$2);
      if (r.$2 >= textRight) textRight = math.min(textRight, r.$1);
    }
    if (textRight < textLeft) {
      textLeft = 0.0;
      textRight = barWidth;
    }
    final textWidth = textRight - textLeft;

    return Positioned(
      left: left,
      top: _infoStripHeight,
      bottom: _infoStripHeight,
      width: barWidth,
      child: GestureDetector(
        onTap: () => _showJobDetailSheet(context, job, colors),
        child: Stack(
          children: [
            Positioned.fill(
              child: DecoratedBox(
                decoration: BoxDecoration(
                  gradient: _stripes(barColors, opacity: 0.85 * opacity),
                  borderRadius: BorderRadius.circular(6),
                ),
              ),
            ),
            Positioned(
              left: textLeft,
              width: textWidth,
              top: 0,
              bottom: 0,
              child: Padding(
                padding: const EdgeInsets.symmetric(horizontal: 6),
                child: Align(
                  alignment: Alignment.centerLeft,
                  child: Text(
                    caption,
                    maxLines: 1,
                    overflow: TextOverflow.clip,
                    softWrap: false,
                    style: const TextStyle(
                      fontSize: 11,
                      color: Colors.white,
                      fontWeight: FontWeight.w600,
                      shadows: [
                        Shadow(color: Color(0x66000000), blurRadius: 2),
                      ],
                    ),
                  ),
                ),
              ),
            ),
          ],
        ),
      ),
    );
  }

  List<Widget> _buildShiftBar(
    StaffShift staff,
    double Function(int) x,
    int rangeStart,
    int rangeEnd,
  ) {
    const fill = Color(0xFFF5E3DA);
    const border = AppColors.brandOrange;
    final start = staff.time.start;
    final end = staff.time.end;

    if (start == null && end == null) {
      // 出勤だけ決まっていて時間が書かれていない。
      return [
        Positioned(
          left: 4,
          right: 4,
          top: 10,
          bottom: 10,
          child: Container(
            decoration: BoxDecoration(
              color: AppColors.subtleFill,
              borderRadius: BorderRadius.circular(6),
              border: Border.all(color: AppColors.dividerGrey),
            ),
          ),
        ),
      ];
    }

    final from = start ?? rangeStart;
    final to = end ?? math.max(_defaultShiftEnd, from + 120);
    final left = x(from);
    final width = math.max(x(to) - left, 8.0);
    // 終わり（始まり）が書かれていない側は、フェードさせて未定であることを示す。
    final gradient = LinearGradient(
      colors: [
        start == null ? fill.withValues(alpha: 0) : fill,
        end == null ? fill.withValues(alpha: 0) : fill,
      ],
      stops: [start == null ? 0.0 : 0.6, end == null ? 1.0 : 0.6],
    );
    return [
      Positioned(
        left: left,
        width: width,
        top: 6,
        bottom: 6,
        child: Container(
          decoration: BoxDecoration(
            gradient: gradient,
            borderRadius: BorderRadius.circular(6),
            border: Border(
              left: start == null
                  ? BorderSide.none
                  : const BorderSide(color: border, width: 3),
              right: end == null
                  ? BorderSide.none
                  : const BorderSide(color: border, width: 3),
            ),
          ),
          padding: const EdgeInsets.only(left: 6, top: 2),
          alignment: Alignment.topLeft,
          child: Text(
            _formatSpan(staff.time),
            style: const TextStyle(
              fontSize: 10,
              color: AppColors.brandOrangeDark,
              fontWeight: FontWeight.w600,
            ),
          ),
        ),
      ),
    ];
  }

  Widget _buildUnavailable(
    TimeSpan span,
    double Function(int) x,
    int rangeStart,
    int rangeEnd,
  ) {
    final left = x(span.start ?? rangeStart);
    final right = x(span.end ?? rangeEnd);
    return Positioned(
      left: left,
      width: math.max(right - left, 8),
      top: 6,
      bottom: 6,
      child: Container(
        alignment: Alignment.center,
        decoration: BoxDecoration(
          color: AppColors.dangerBackground.withValues(alpha: 0.9),
          borderRadius: BorderRadius.circular(6),
          border: Border.all(color: AppColors.danger.withValues(alpha: 0.5)),
        ),
        child: const Text(
          '×',
          style: TextStyle(
            color: AppColors.danger,
            fontWeight: FontWeight.w700,
          ),
        ),
      ),
    );
  }

  Widget _buildStaffJobSegment(
    BuildContext context,
    ScheduleJob job,
    double Function(int) x,
  ) {
    final span = job.span!;
    final segmentColors = colors.forJob(job);
    final left = x(span.start!);
    final isPoint = span.start == span.end;
    return Positioned(
      left: isPoint ? left - 5 : left,
      width: isPoint ? 10 : math.max(x(span.end!) - left, 6),
      bottom: 6,
      height: isPoint ? 10 : 14,
      child: GestureDetector(
        onTap: () => _showJobDetailSheet(context, job, colors),
        child: Container(
          padding: const EdgeInsets.symmetric(horizontal: 4),
          decoration: BoxDecoration(
            gradient: _stripes(
              segmentColors,
              opacity: job.isTentative ? 0.45 : 1,
            ),
            borderRadius: BorderRadius.circular(isPoint ? 5 : 4),
            // 点の予定がバーと重なっても見分けられるよう縁取りする。
            border: isPoint
                ? Border.all(color: Colors.white, width: 1.5)
                : null,
          ),
          child: isPoint
              ? null
              : Text(
                  job.title,
                  maxLines: 1,
                  softWrap: false,
                  overflow: TextOverflow.clip,
                  style: const TextStyle(fontSize: 9, color: Colors.white),
                ),
        ),
      ),
    );
  }
}

/// ガント全体のスクロール管理。
/// 時刻の見出し（[header]）は横スクロールだけ本体（[grid]）と連動させ、
/// 縦スクロールでは流れずに常に上に固定表示する。
/// また、スタッフ欄が見えていないときは「スタッフ欄へ」ボタンを出す。
class _GanttTimelinePanel extends StatefulWidget {
  final double labelWidth;
  final double headerHeight;
  final double staffSectionTop;
  final double initialOffset;
  final Widget header;
  final List<Widget> labelCells;
  final Widget grid;

  const _GanttTimelinePanel({
    super.key,
    required this.labelWidth,
    required this.headerHeight,
    required this.staffSectionTop,
    required this.initialOffset,
    required this.header,
    required this.labelCells,
    required this.grid,
  });

  @override
  State<_GanttTimelinePanel> createState() => _GanttTimelinePanelState();
}

class _GanttTimelinePanelState extends State<_GanttTimelinePanel> {
  final ScrollController _vController = ScrollController();
  late final ScrollController _hHeaderController = ScrollController(
    initialScrollOffset: widget.initialOffset,
  );
  late final ScrollController _hBodyController = ScrollController(
    initialScrollOffset: widget.initialOffset,
  );
  bool _staffVisible = true;

  @override
  void initState() {
    super.initState();
    _vController.addListener(_update);
    _hBodyController.addListener(_syncHeader);
    WidgetsBinding.instance.addPostFrameCallback((_) => _update());
  }

  @override
  void didUpdateWidget(covariant _GanttTimelinePanel oldWidget) {
    super.didUpdateWidget(oldWidget);
    WidgetsBinding.instance.addPostFrameCallback((_) => _update());
  }

  @override
  void dispose() {
    _vController.dispose();
    _hHeaderController.dispose();
    _hBodyController.dispose();
    super.dispose();
  }

  void _syncHeader() {
    if (!_hHeaderController.hasClients || !_hBodyController.hasClients) {
      return;
    }
    final offset = _hBodyController.offset;
    if (_hHeaderController.offset != offset) {
      _hHeaderController.jumpTo(offset);
    }
  }

  void _update() {
    if (!mounted || !_vController.hasClients) return;
    final position = _vController.position;
    final top = widget.staffSectionTop;
    // スタッフ欄の見出しが画面の中に見えていれば、ボタンはいらない。
    final visible =
        top >= position.pixels &&
        top + _DayScheduleGanttView._sectionHeight <=
            position.pixels + position.viewportDimension;
    if (visible != _staffVisible) setState(() => _staffVisible = visible);
  }

  void _jumpToStaff() {
    if (!_vController.hasClients) return;
    final target = math.min(
      widget.staffSectionTop,
      _vController.position.maxScrollExtent,
    );
    _vController.animateTo(
      target,
      duration: const Duration(milliseconds: 300),
      curve: Curves.easeOut,
    );
  }

  @override
  Widget build(BuildContext context) {
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        SizedBox(
          height: widget.headerHeight,
          child: Row(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              SizedBox(width: widget.labelWidth),
              const VerticalDivider(width: 1),
              Expanded(
                child: ClipRect(
                  child: SingleChildScrollView(
                    scrollDirection: Axis.horizontal,
                    controller: _hHeaderController,
                    physics: const NeverScrollableScrollPhysics(),
                    child: widget.header,
                  ),
                ),
              ),
            ],
          ),
        ),
        Expanded(
          child: NotificationListener<ScrollMetricsNotification>(
            onNotification: (_) {
              _update();
              return false;
            },
            child: Stack(
              children: [
                SingleChildScrollView(
                  controller: _vController,
                  child: Row(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      SizedBox(
                        width: widget.labelWidth,
                        child: Column(children: widget.labelCells),
                      ),
                      const VerticalDivider(width: 1),
                      Expanded(
                        child: SingleChildScrollView(
                          scrollDirection: Axis.horizontal,
                          controller: _hBodyController,
                          child: widget.grid,
                        ),
                      ),
                    ],
                  ),
                ),
                if (!_staffVisible)
                  Positioned(
                    right: 16,
                    bottom: 16,
                    child: FloatingActionButton.extended(
                      heroTag: null,
                      onPressed: _jumpToStaff,
                      icon: const Icon(Icons.people_alt_outlined),
                      label: const Text('スタッフ欄へ'),
                    ),
                  ),
              ],
            ),
          ),
        ),
      ],
    );
  }
}

class _GanttJobLabel extends StatelessWidget {
  final ScheduleJob job;
  final double height;
  final _ScheduleColors colors;
  final VoidCallback? onHide;

  const _GanttJobLabel({
    required this.job,
    required this.height,
    required this.colors,
    this.onHide,
  });

  @override
  Widget build(BuildContext context) {
    // 案件名だけを出す（担当者・車は下のスタッフ・車の行で見る）。
    return InkWell(
      onTap: () => _showJobDetailSheet(context, job, colors),
      child: Container(
        height: height,
        padding: const EdgeInsets.only(left: 8),
        decoration: const BoxDecoration(
          border: Border(
            bottom: BorderSide(color: AppColors.dividerGrey, width: 0.5),
          ),
        ),
        child: Row(
          children: [
            Expanded(
              child: Text(
                '${job.isTentative ? '[仮] ' : ''}${job.title}',
                maxLines: 2,
                overflow: TextOverflow.ellipsis,
                style: const TextStyle(fontSize: 11, height: 1.2),
              ),
            ),
            if (onHide != null)
              IconButton(
                tooltip: 'この案件を隠す',
                visualDensity: VisualDensity.compact,
                padding: EdgeInsets.zero,
                constraints: const BoxConstraints(minWidth: 28, minHeight: 28),
                icon: const Icon(Icons.visibility_off_outlined, size: 14),
                onPressed: onHide,
              ),
          ],
        ),
      ),
    );
  }
}

class _GanttVehicleLabel extends StatelessWidget {
  final String vehicle;
  final Color color;
  final double height;

  const _GanttVehicleLabel({
    required this.vehicle,
    required this.color,
    required this.height,
  });

  @override
  Widget build(BuildContext context) {
    final plan = _TravelScope.maybeOf(context);
    return InkWell(
      // 押すと、その車の一日（倉庫→現場→…→倉庫）を開く。
      onTap: plan == null
          ? null
          : () => _showVehicleDaySheet(context, plan, vehicle),
      child: Container(
        height: height,
        padding: const EdgeInsets.symmetric(horizontal: 12),
        alignment: Alignment.centerLeft,
        decoration: const BoxDecoration(
          border: Border(
            bottom: BorderSide(color: AppColors.dividerGrey, width: 0.5),
          ),
        ),
        child: Row(
          children: [
            Icon(Icons.local_shipping_outlined, size: 16, color: color),
            const SizedBox(width: 6),
            Expanded(
              child: Column(
                mainAxisAlignment: MainAxisAlignment.center,
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Text(
                    vehicle,
                    overflow: TextOverflow.ellipsis,
                    style: TextStyle(
                      fontSize: 13,
                      fontWeight: FontWeight.w700,
                      color: color,
                    ),
                  ),
                  if (plan != null)
                    const Text(
                      '一日を編集 ›',
                      maxLines: 1,
                      style: TextStyle(
                        fontSize: 9,
                        color: AppColors.textSecondary,
                      ),
                    ),
                ],
              ),
            ),
          ],
        ),
      ),
    );
  }
}

class _GanttStaffLabel extends StatelessWidget {
  final StaffShift staff;
  final double height;

  const _GanttStaffLabel({required this.staff, required this.height});

  @override
  Widget build(BuildContext context) {
    final sub = [
      if (staff.time.isEmpty) '時間未記入',
      ...staff.roles,
      ...staff.notes,
    ].join(' ');
    return Container(
      height: height,
      padding: const EdgeInsets.symmetric(horizontal: 12),
      alignment: Alignment.centerLeft,
      decoration: const BoxDecoration(
        border: Border(
          bottom: BorderSide(color: AppColors.dividerGrey, width: 0.5),
        ),
      ),
      child: Column(
        mainAxisAlignment: MainAxisAlignment.center,
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Text(
            staff.name,
            style: const TextStyle(fontSize: 14, fontWeight: FontWeight.w700),
          ),
          if (sub.isNotEmpty)
            Text(
              sub,
              maxLines: 1,
              overflow: TextOverflow.ellipsis,
              style: const TextStyle(
                fontSize: 10,
                color: AppColors.textSecondary,
              ),
            ),
        ],
      ),
    );
  }
}

class _GanttLegend extends StatelessWidget {
  final DaySchedule schedule;
  final _ScheduleColors colors;
  final bool hasTravel;

  const _GanttLegend({
    required this.schedule,
    required this.colors,
    this.hasTravel = false,
  });

  @override
  Widget build(BuildContext context) {
    final offStaff = schedule.offStaff;
    final vehicles = [
      for (final v in knownVehicles)
        if (schedule.jobs.any((j) => !j.isCancelled && j.vehicles.contains(v)))
          v,
    ];

    Widget swatch(Color color, String label) => Row(
      mainAxisSize: MainAxisSize.min,
      children: [
        Container(
          width: 12,
          height: 12,
          decoration: BoxDecoration(
            color: color,
            borderRadius: BorderRadius.circular(3),
          ),
        ),
        const SizedBox(width: 4),
        Text(label, style: const TextStyle(fontSize: 11)),
      ],
    );

    return Container(
      width: double.infinity,
      padding: const EdgeInsets.fromLTRB(12, 8, 12, 8),
      decoration: const BoxDecoration(
        border: Border(bottom: BorderSide(color: AppColors.dividerGrey)),
      ),
      child: Wrap(
        spacing: 12,
        runSpacing: 4,
        crossAxisAlignment: WrapCrossAlignment.center,
        children: [
          for (final v in vehicles) swatch(colors.vehicle(v), v),
          swatch(_noVehicleColor, '車未記入'),
          if (hasTravel)
            Row(
              mainAxisSize: MainAxisSize.min,
              children: [
                Container(
                  width: 18,
                  height: 10,
                  decoration: BoxDecoration(
                    color: AppColors.textSecondary.withValues(alpha: 0.14),
                    borderRadius: BorderRadius.circular(3),
                    border: Border.all(
                      color: AppColors.textSecondary.withValues(alpha: 0.55),
                    ),
                  ),
                ),
                const SizedBox(width: 4),
                const Text('移動', style: TextStyle(fontSize: 11)),
              ],
            ),
          swatch(const Color(0xFFF5E3DA), '出勤'),
          swatch(AppColors.dangerBackground, '不可(×)'),
          if (offStaff.isNotEmpty)
            Text(
              '休み: ${offStaff.join('・')}',
              style: const TextStyle(
                fontSize: 11,
                color: AppColors.textSecondary,
              ),
            ),
        ],
      ),
    );
  }
}

class _HourGridPainter extends CustomPainter {
  final int hours;
  final double hourWidth;
  final double top;

  const _HourGridPainter({
    required this.hours,
    required this.hourWidth,
    required this.top,
  });

  @override
  void paint(Canvas canvas, Size size) {
    final hourPaint = Paint()
      ..color = AppColors.dividerGrey
      ..strokeWidth = 1;
    final halfPaint = Paint()
      ..color = AppColors.dividerGrey.withValues(alpha: 0.45)
      ..strokeWidth = 1;
    for (var i = 0; i <= hours; i++) {
      final dx = i * hourWidth;
      canvas.drawLine(Offset(dx, 0), Offset(dx, size.height), hourPaint);
      if (i < hours) {
        final half = dx + hourWidth / 2;
        canvas.drawLine(
          Offset(half, top),
          Offset(half, size.height),
          halfPaint,
        );
      }
    }
  }

  @override
  bool shouldRepaint(covariant _HourGridPainter oldDelegate) =>
      oldDelegate.hours != hours ||
      oldDelegate.hourWidth != hourWidth ||
      oldDelegate.top != top;
}

// ---------------------------------------------------------------------------
// 時系列リスト
// ---------------------------------------------------------------------------

class _DayScheduleTimelineView extends StatefulWidget {
  final DaySchedule schedule;
  final _ScheduleColors colors;
  final _DayTravelPlan? travel;
  final Future<void> Function() onRefresh;

  const _DayScheduleTimelineView({
    required this.schedule,
    required this.colors,
    required this.onRefresh,
    this.travel,
  });

  @override
  State<_DayScheduleTimelineView> createState() =>
      _DayScheduleTimelineViewState();
}

class _DayScheduleTimelineViewState extends State<_DayScheduleTimelineView> {
  /// 「今」の線。開いたときにここまで送る。
  final _nowKey = GlobalKey();
  Timer? _clock;

  @override
  void initState() {
    super.initState();
    // 今の線を1分ごとに動かす。
    _clock = Timer.periodic(const Duration(minutes: 1), (_) {
      if (mounted) setState(() {});
    });
    _scrollToNow();
  }

  /// 移動の行は後から読み込まれて「今」の線がずれるので、
  /// 自分でスクロールするまでは、更新のたびに送り直す。
  bool _userScrolled = false;

  @override
  void didUpdateWidget(covariant _DayScheduleTimelineView oldWidget) {
    super.didUpdateWidget(oldWidget);
    _scrollToNow();
  }

  void _scrollToNow() {
    if (_userScrolled) return;
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (_userScrolled) return;
      final target = _nowKey.currentContext;
      if (target != null && target.mounted) {
        Scrollable.ensureVisible(target, alignment: 0.3);
      }
    });
  }

  @override
  void dispose() {
    _clock?.cancel();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final schedule = widget.schedule;
    final colors = widget.colors;
    final travel = widget.travel;
    final onRefresh = widget.onRefresh;
    final now = DateTime.now();
    final isToday = DateUtils.isSameDay(now, schedule.date);
    final nowMinutes = now.hour * 60 + now.minute;
    final entries = [...buildTimeline(schedule), ...?travel?.timelineEntries()]
      ..sort(compareTimelineEntries);
    final untimedJobs = schedule.jobs
        .where((j) => !j.isCancelled && !j.hasTime)
        .toList(growable: false);
    final cancelledJobs = schedule.jobs
        .where((j) => j.isCancelled)
        .toList(growable: false);
    final untimedStaff = schedule.staff
        .where((s) => s.time.isEmpty)
        .map((s) => s.name)
        .toList(growable: false);

    return RefreshIndicator(
      onRefresh: onRefresh,
      // 「今」の線まで送れるよう、全部の行を一度に作る（行数は多くない）。
      child: NotificationListener<ScrollStartNotification>(
        onNotification: (n) {
          // 指やマウスで動かしたら、もう勝手に送らない。
          if (n.dragDetails != null) _userScrolled = true;
          return false;
        },
        child: SingleChildScrollView(
          physics: const AlwaysScrollableScrollPhysics(),
          padding: const EdgeInsets.fromLTRB(12, 12, 12, 32),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              if (entries.isEmpty)
                const Padding(
                  padding: EdgeInsets.symmetric(vertical: 24),
                  child: Center(
                    child: Text(
                      '時刻の入った予定はありません',
                      style: TextStyle(color: AppColors.textSecondary),
                    ),
                  ),
                ),
              for (var i = 0; i < entries.length; i++) ...[
                // 今日なら、今より後の最初の予定の前に「今」の線を引く。
                if (isToday &&
                    entries[i].minutes > nowMinutes &&
                    (i == 0 || entries[i - 1].minutes <= nowMinutes))
                  _TimelineNowLine(key: _nowKey, minutes: nowMinutes),
                Opacity(
                  // 過ぎた予定は薄くする。
                  opacity: isToday && entries[i].minutes <= nowMinutes
                      ? 0.55
                      : 1,
                  child: _TimelineRow(
                    entry: entries[i],
                    colors: colors,
                    showTime:
                        i == 0 || entries[i - 1].minutes != entries[i].minutes,
                  ),
                ),
              ],
              if (isToday &&
                  entries.isNotEmpty &&
                  entries.last.minutes <= nowMinutes)
                _TimelineNowLine(key: _nowKey, minutes: nowMinutes),
              if (untimedStaff.isNotEmpty)
                _TimelineNoteSection(
                  title: '出勤（時間未記入）',
                  child: Text(untimedStaff.join('・')),
                ),
              if (schedule.offStaff.isNotEmpty)
                _TimelineNoteSection(
                  title: '休み・終日×',
                  child: Text(schedule.offStaff.join('・')),
                ),
              if (untimedJobs.isNotEmpty)
                _TimelineNoteSection(
                  title: '時刻未定の案件・メモ',
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      for (final job in untimedJobs)
                        _UntimedJobTile(job: job, colors: colors),
                    ],
                  ),
                ),
              if (cancelledJobs.isNotEmpty)
                _TimelineNoteSection(
                  title: 'キャンセル',
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      for (final job in cancelledJobs)
                        _UntimedJobTile(job: job, colors: colors),
                    ],
                  ),
                ),
            ],
          ),
        ),
      ),
    );
  }
}

/// 時系列リストの「今」の線。
class _TimelineNowLine extends StatelessWidget {
  final int minutes;

  const _TimelineNowLine({super.key, required this.minutes});

  @override
  Widget build(BuildContext context) => Padding(
    padding: const EdgeInsets.symmetric(vertical: 6),
    child: Row(
      children: [
        Container(
          padding: const EdgeInsets.symmetric(horizontal: 6, vertical: 2),
          decoration: BoxDecoration(
            color: AppColors.danger,
            borderRadius: BorderRadius.circular(4),
          ),
          child: Text(
            '今 ${formatMinutes(minutes)}',
            style: const TextStyle(
              color: Colors.white,
              fontSize: 12,
              fontWeight: FontWeight.w700,
            ),
          ),
        ),
        Expanded(child: Container(height: 2, color: AppColors.danger)),
      ],
    ),
  );
}

/// 搬入・搬出の行に添える「設営60分（〜10:00）」。
String? _workNote(BuildContext context, TimelineEntry entry) {
  final job = entry.job;
  final plan = _TravelScope.maybeOf(context);
  if (job == null ||
      plan == null ||
      entry.kind != TimelineEntryKind.job ||
      job.source != ScheduleJobSource.transport) {
    return null;
  }
  final work = stopWorkOf(entry.label);
  if (work == StopWork.none) return null;
  final minutes = plan.workMinutesOf(job, work);
  return '${work == StopWork.setup ? '設営' : '撤収'}${_formatDurationMinutes(minutes)}'
      '（〜${formatMinutes(entry.minutes + minutes)}）';
}

class _TimelineRow extends StatelessWidget {
  final TimelineEntry entry;
  final bool showTime;

  final _ScheduleColors colors;

  const _TimelineRow({
    required this.entry,
    required this.showTime,
    required this.colors,
  });

  @override
  Widget build(BuildContext context) {
    final job = entry.job;
    final Color accent;
    switch (entry.kind) {
      case TimelineEntryKind.shiftStart:
      case TimelineEntryKind.shiftEnd:
        accent = AppColors.textSecondary;
      case TimelineEntryKind.unavailable:
        accent = AppColors.danger;
      case TimelineEntryKind.job:
        accent = colors.forJob(job!).first;
      case TimelineEntryKind.travel:
      case TimelineEntryKind.travelReturn:
        final vehicle = (entry as _TravelTimelineEntry).leg.vehicle;
        accent = vehicle == null ? _noVehicleColor : colors.vehicle(vehicle);
    }
    if (entry case final _TravelTimelineEntry travelEntry) {
      return _TravelTimelineRow(
        entry: travelEntry,
        accent: accent,
        showTime: showTime,
        colors: colors,
      );
    }
    final isShift =
        entry.kind == TimelineEntryKind.shiftStart ||
        entry.kind == TimelineEntryKind.shiftEnd;

    return IntrinsicHeight(
      child: Row(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          SizedBox(
            width: 52,
            child: Padding(
              padding: const EdgeInsets.only(top: 10),
              child: Text(
                showTime ? formatMinutes(entry.minutes) : '',
                textAlign: TextAlign.right,
                style: const TextStyle(
                  fontSize: 15,
                  fontWeight: FontWeight.w700,
                  fontFeatures: [FontFeature.tabularFigures()],
                ),
              ),
            ),
          ),
          SizedBox(
            width: 24,
            child: Column(
              children: [
                Container(width: 2, height: 14, color: AppColors.dividerGrey),
                Container(
                  width: 10,
                  height: 10,
                  decoration: BoxDecoration(
                    color: isShift ? AppColors.surface : accent,
                    shape: BoxShape.circle,
                    border: Border.all(color: accent, width: 2),
                  ),
                ),
                Expanded(
                  child: Container(width: 2, color: AppColors.dividerGrey),
                ),
              ],
            ),
          ),
          Expanded(
            child: Padding(
              padding: const EdgeInsets.only(top: 4, bottom: 4),
              child: isShift
                  ? Padding(
                      padding: const EdgeInsets.only(top: 6),
                      child: Text.rich(
                        TextSpan(
                          children: [
                            TextSpan(
                              text: '${entry.label}  ',
                              style: const TextStyle(
                                color: AppColors.textSecondary,
                                fontSize: 12,
                              ),
                            ),
                            TextSpan(
                              text: entry.title,
                              style: const TextStyle(
                                fontWeight: FontWeight.w600,
                              ),
                            ),
                          ],
                        ),
                      ),
                    )
                  : SectionCard(
                      onTap: job == null
                          ? null
                          : () => _showJobDetailSheet(context, job, colors),
                      child: Padding(
                        padding: const EdgeInsets.all(10),
                        child: Column(
                          crossAxisAlignment: CrossAxisAlignment.start,
                          children: [
                            Wrap(
                              spacing: 6,
                              runSpacing: 4,
                              crossAxisAlignment: WrapCrossAlignment.center,
                              children: [
                                _SmallTag(entry.label, color: accent),
                                if (job != null && job.isTentative)
                                  const _SmallTag(
                                    '仮',
                                    color: AppColors.brandOrangeDark,
                                  ),
                                if (job != null && job.section != null)
                                  _SmallTag(job.section!),
                              ],
                            ),
                            const SizedBox(height: 4),
                            Text(
                              entry.title,
                              style: const TextStyle(
                                fontWeight: FontWeight.w600,
                              ),
                            ),
                            if (_workNote(context, entry) case final note?)
                              Text(
                                note,
                                style: const TextStyle(
                                  fontSize: 12,
                                  color: AppColors.textSecondary,
                                ),
                              ),
                            if (job != null &&
                                (job.staff.isNotEmpty ||
                                    job.vehicles.isNotEmpty))
                              Padding(
                                padding: const EdgeInsets.only(top: 6),
                                child: _StaffVehicleTags(
                                  job: job,
                                  colors: colors,
                                ),
                              ),
                          ],
                        ),
                      ),
                    ),
            ),
          ),
        ],
      ),
    );
  }
}

class _TimelineNoteSection extends StatelessWidget {
  final String title;
  final Widget child;

  const _TimelineNoteSection({required this.title, required this.child});

  @override
  Widget build(BuildContext context) {
    return Padding(
      padding: const EdgeInsets.only(top: 16),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Text(
            title,
            style: const TextStyle(
              fontSize: 12,
              fontWeight: FontWeight.w700,
              color: AppColors.textSecondary,
            ),
          ),
          const SizedBox(height: 6),
          child,
        ],
      ),
    );
  }
}

class _UntimedJobTile extends StatelessWidget {
  final ScheduleJob job;
  final _ScheduleColors colors;

  const _UntimedJobTile({required this.job, required this.colors});

  @override
  Widget build(BuildContext context) {
    return InkWell(
      onTap: () => _showJobDetailSheet(context, job, colors),
      child: Padding(
        padding: const EdgeInsets.symmetric(vertical: 6),
        child: Row(
          children: [
            Container(
              width: 3,
              height: 18,
              decoration: BoxDecoration(gradient: _stripes(colors.forJob(job))),
            ),
            const SizedBox(width: 8),
            Expanded(
              child: Text(
                '${job.isTentative ? '[仮] ' : ''}${job.title}',
                style: TextStyle(
                  decoration: job.isCancelled
                      ? TextDecoration.lineThrough
                      : null,
                  color: job.isCancelled ? AppColors.textSecondary : null,
                ),
              ),
            ),
          ],
        ),
      ),
    );
  }
}

/// 時系列リストの「出発」「帰庫」の行。案件より控えめに出す。
class _TravelTimelineRow extends StatelessWidget {
  final _TravelTimelineEntry entry;
  final Color accent;
  final bool showTime;
  final _ScheduleColors colors;

  const _TravelTimelineRow({
    required this.entry,
    required this.accent,
    required this.showTime,
    required this.colors,
  });

  @override
  Widget build(BuildContext context) {
    final timing = entry.timing;
    final warn = !timing.fits;
    final color = warn ? AppColors.danger : AppColors.textSecondary;
    final vehicle = entry.leg.vehicle;
    return IntrinsicHeight(
      child: Row(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          SizedBox(
            width: 52,
            child: Padding(
              padding: const EdgeInsets.only(top: 8),
              child: Text(
                showTime ? formatMinutes(entry.minutes) : '',
                textAlign: TextAlign.right,
                style: TextStyle(
                  fontSize: 13,
                  fontWeight: FontWeight.w600,
                  color: color,
                  fontFeatures: const [FontFeature.tabularFigures()],
                ),
              ),
            ),
          ),
          SizedBox(
            width: 24,
            child: Column(
              children: [
                Container(width: 2, height: 10, color: AppColors.dividerGrey),
                Icon(Icons.local_shipping_outlined, size: 14, color: accent),
                Expanded(
                  child: Container(width: 2, color: AppColors.dividerGrey),
                ),
              ],
            ),
          ),
          Expanded(
            child: InkWell(
              onTap: entry.job == null
                  ? null
                  : () => _showJobDetailSheet(context, entry.job!, colors),
              child: Padding(
                padding: const EdgeInsets.only(top: 6, bottom: 6),
                child: Text.rich(
                  TextSpan(
                    children: [
                      TextSpan(
                        text: '${entry.label}  ',
                        style: TextStyle(fontSize: 12, color: color),
                      ),
                      if (vehicle != null)
                        TextSpan(
                          text: '[$vehicle] ',
                          style: TextStyle(
                            fontSize: 12,
                            fontWeight: FontWeight.w700,
                            color: accent,
                          ),
                        ),
                      TextSpan(
                        text: entry.title,
                        style: const TextStyle(fontSize: 13),
                      ),
                      TextSpan(
                        text:
                            '\n${_formatTravelDuration(entry.result)}'
                            '・${formatMinutes(timing.arrive)}着'
                            '${entry.depotSlack == null ? '' : '\n${_formatDepotSlack(entry.depotSlack!)}'}'
                            '${warn ? '  前の予定から間に合いません' : ''}',
                        style: TextStyle(
                          fontSize: 12,
                          color: color,
                          fontWeight: warn ? FontWeight.w700 : null,
                        ),
                      ),
                    ],
                  ),
                ),
              ),
            ),
          ),
        ],
      ),
    );
  }
}
