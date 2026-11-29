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

  /// 最初に開くタブ（0: スタッフ別、1: 時系列）。
  final int initialTab;

  const DayScheduleScreen({super.key, this.initialDate, this.initialTab = 0});

  @override
  State<DayScheduleScreen> createState() => _DayScheduleScreenState();
}

class _DayScheduleScreenState extends State<DayScheduleScreen> {
  late Future<_ShiftSheetData> _sheetFuture;
  late DateTime _date;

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

  void _moveDay(int delta) {
    setState(
      () => _date = DateTime(_date.year, _date.month, _date.day + delta),
    );
  }

  Future<void> _pickDate() async {
    final picked = await showDatePicker(
      context: context,
      initialDate: _date,
      firstDate: DateTime(_date.year - 1),
      lastDate: DateTime(_date.year + 2),
      locale: const Locale('ja'),
    );
    if (picked != null) {
      setState(() => _date = DateTime(picked.year, picked.month, picked.day));
    }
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
                      onPressed: () => _moveDay(-1),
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
                    Tab(text: '車両別'),
                    Tab(text: '時系列'),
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
            final schedule = parseZaikiDaySchedule(
              date: _date,
              row: row,
              roster: sheet.roster,
            );
            if (schedule.isEmpty) {
              return const EmptyStateView(
                message: 'この日のZAIKIの予定はありません',
                icon: Icons.event_available_outlined,
              );
            }
            const colors = _ScheduleColors();
            return _DayScheduleTravelHost(
              schedule: schedule,
              // 立ち寄りを足した予定（travel.schedule）を表示する。
              builder: (context, travel) => TabBarView(
                children: [
                  _DayScheduleVehicleFlowView(travel: travel),
                  _DayScheduleTimelineView(
                    schedule: travel.schedule,
                    colors: colors,
                    travel: travel,
                    onRefresh: _reload,
                  ),
                ],
              ),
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
