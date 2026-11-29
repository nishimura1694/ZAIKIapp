part of '../main.dart';

// ---------------------------------------------------------------------------
// 車の一日：倉庫 → 現場 → … → 倉庫 を1つのリストで見て直す。立ち寄りも足せる。
// ---------------------------------------------------------------------------

Future<void> _showVehicleDaySheet(
  BuildContext context,
  _DayTravelPlan plan,
  String vehicle,
) => showAppBottomSheet<void>(
  context: context,
  builder: (context) => ValueListenableBuilder<_DayTravelPlan?>(
    // 開いたまま直行・倉庫経由や立ち寄りを変えても、最新の情報で描き直す。
    valueListenable: plan.updates,
    builder: (context, latest, _) =>
        _VehicleDayBody(plan: latest ?? plan, vehicle: vehicle),
  ),
);

class _VehicleDayBody extends StatelessWidget {
  final _DayTravelPlan plan;
  final String vehicle;

  const _VehicleDayBody({required this.plan, required this.vehicle});

  @override
  Widget build(BuildContext context) {
    final color = _vehicleColorMap[vehicle] ?? _noVehicleColor;
    return SafeArea(
      child: SizedBox(
        height: MediaQuery.sizeOf(context).height * 0.85,
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Padding(
              padding: const EdgeInsets.fromLTRB(20, 16, 12, 4),
              child: Row(
                children: [
                  Icon(Icons.local_shipping_outlined, color: color),
                  const SizedBox(width: 8),
                  Expanded(
                    child: Text(
                      '$vehicleの一日（${DateFormat('M/d(E)', 'ja').format(plan.date)}）',
                      style: TextStyle(
                        fontSize: 17,
                        fontWeight: FontWeight.w700,
                        color: color,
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
            ),
            Expanded(
              child: ListView(
                padding: const EdgeInsets.fromLTRB(20, 4, 20, 24),
                children: [
                  _VehicleDayFlow(
                    plan: plan,
                    vehicle: vehicle,
                    group: plan.groupFor(vehicle),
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

/// 1台の車の一日：出発 → 現場の予定とあいだ → 帰庫、立ち寄りの追加、現場が分からない案件。
///
/// 車の一日のシートと、案件の詳細シートの「車ごとの動き」で使う。
class _VehicleDayFlow extends StatelessWidget with _TravelSectionParts {
  @override
  final _DayTravelPlan plan;

  /// null は車が書かれていない案件（その案件だけの予定）。
  final String? vehicle;
  final TravelGroup? group;

  const _VehicleDayFlow({
    required this.plan,
    required this.vehicle,
    required this.group,
  });

  @override
  Widget build(BuildContext context) {
    final group = this.group;
    final vehicle = this.vehicle;
    final color = vehicle == null
        ? _noVehicleColor
        : (_vehicleColorMap[vehicle] ?? _noVehicleColor);
    // この車の案件で、現場が分からず移動に入っていないもの。
    final unmatched = [
      if (vehicle != null)
        for (final job in plan.schedule.jobs)
          if (job.vehicles.contains(vehicle) &&
              !job.isCancelled &&
              job.source == ScheduleJobSource.transport &&
              job.hasTime &&
              !plan.matches.containsKey(job))
            job,
    ];

    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        if (group == null)
          const Padding(
            padding: EdgeInsets.symmetric(vertical: 12),
            child: Text(
              '現場が分かる予定がありません',
              style: TextStyle(color: AppColors.textSecondary),
            ),
          )
        else ...[
          _endpoint(
            '出発',
            // 結果は plan.legs の区間に結びついているので、そこから引く。
            plan.legs.firstWhere(
              (l) =>
                  l.vehicle == vehicle &&
                  l.hop == null &&
                  l.from == null &&
                  l.to?.job == group.stops.first.job,
              orElse: () => group.departure,
            ),
          ),
          for (var i = 0; i < group.stops.length; i++) ...[
            _stopCard(context, group.stops[i], color),
            if (i < group.hops.length) _hopBlock(context, group.hops[i]),
          ],
          _endpoint(
            '帰庫',
            plan.legs.firstWhere(
              (l) =>
                  l.vehicle == vehicle &&
                  l.hop == null &&
                  l.to == null &&
                  l.from?.job == group.stops.last.job,
              orElse: () => group.finalReturn,
            ),
          ),
        ],
        if (vehicle != null) ...[
          const SizedBox(height: 8),
          Align(
            alignment: Alignment.centerLeft,
            child: FilledButton.tonalIcon(
              onPressed: () =>
                  _showExtraStopEditor(context, plan, vehicle: vehicle),
              icon: const Icon(Icons.add_location_alt_outlined),
              label: const Text('立ち寄りを追加'),
            ),
          ),
        ],
        if (unmatched.isNotEmpty) ...[
          const SizedBox(height: 16),
          const Text(
            '現場が分からないため、移動に入っていない案件',
            style: TextStyle(fontSize: 12, color: AppColors.danger),
          ),
          for (final job in unmatched)
            ListTile(
              dense: true,
              contentPadding: EdgeInsets.zero,
              title: Text(job.title),
              trailing: TextButton(
                onPressed: () => plan.changeVenue(context, job),
                child: const Text('現場を選ぶ'),
              ),
            ),
        ],
      ],
    );
  }

  /// 最初の出発・最後の帰庫の行。
  Widget _endpoint(String label, TravelLeg leg) => Padding(
    padding: const EdgeInsets.symmetric(vertical: 4),
    child: Row(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        SizedBox(
          width: 40,
          child: Text(
            label,
            style: const TextStyle(
              fontSize: 12,
              fontWeight: FontWeight.w700,
              color: AppColors.textSecondary,
            ),
          ),
        ),
        Expanded(child: _legLine(leg)),
      ],
    ),
  );

  /// この車が案件のどこに関わるかを選ぶ。
  ///
  /// 設営と撤収の両方がある日は、設営と撤収・ずっと現場・設営だけ・撤収だけ。
  /// それ以外の日は、予定のあと帰庫するか、決めた時刻まで現場にいるか。
  Widget _vehicleShareButton(
    BuildContext context,
    ScheduleJob job,
    String vehicle,
    TravelStop stop,
  ) {
    final current = plan.vehicleShareOf(job, vehicle);
    final until = plan.stayUntilOf(job, vehicle);
    final both = _hasSetupAndTeardown(job);
    final hasSetup = job.milestones.any(
      (m) => stopWorkOf(m.label) == StopWork.setup,
    );
    String label(VehicleShare s) => switch (s) {
      VehicleShare.both =>
        both
            ? '設営と撤収'
            : hasSetup
            ? '設営のあと帰庫'
            : '予定のあと帰庫',
      VehicleShare.stay when both => 'ずっと現場',
      VehicleShare.stay =>
        until == null ? 'ずっと現場（時刻未定）' : 'ずっと現場（〜${formatMinutes(until)}）',
      VehicleShare.setupOnly => '設営だけ',
      VehicleShare.teardownOnly => '撤収だけ',
    };
    String menuText(VehicleShare s) => switch (s) {
      VehicleShare.stay when both => '$vehicleは設営から撤収までずっと現場',
      VehicleShare.stay => '$vehicleは決めた時刻まで現場にいる…',
      _ => '$vehicleは${label(s)}',
    };
    final choices = both
        ? VehicleShare.values
        : const [VehicleShare.both, VehicleShare.stay];

    Future<void> select(VehicleShare s) async {
      if (s != VehicleShare.stay || both) {
        await plan.setVehicleShare(job, vehicle, s);
        return;
      }
      // 撤収のない日は、現場を出る時刻を決める。
      final base = until ?? (stop.readyAt + 60);
      final picked = await showTimePicker(
        context: context,
        helpText: '$vehicleが現場を出る時刻',
        initialTime: TimeOfDay(hour: (base ~/ 60) % 24, minute: base % 60),
        builder: (context, child) => MediaQuery(
          data: MediaQuery.of(context).copyWith(alwaysUse24HourFormat: true),
          child: child!,
        ),
      );
      if (picked == null) return;
      await plan.setVehicleShare(
        job,
        vehicle,
        VehicleShare.stay,
        stayUntil: picked.hour * 60 + picked.minute,
      );
    }

    return PopupMenuButton<VehicleShare>(
      tooltip: 'この車の動き',
      initialValue: current,
      onSelected: select,
      itemBuilder: (context) => [
        for (final s in choices)
          PopupMenuItem(value: s, child: Text(menuText(s))),
      ],
      child: Padding(
        padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 6),
        child: Row(
          mainAxisSize: MainAxisSize.min,
          children: [
            const Icon(Icons.local_shipping_outlined, size: 18),
            const SizedBox(width: 4),
            Flexible(
              child: Text(
                'この車は${label(current)}',
                style: TextStyle(
                  fontSize: 13,
                  fontWeight: current == VehicleShare.both
                      ? null
                      : FontWeight.w700,
                ),
              ),
            ),
            const Icon(Icons.arrow_drop_down, size: 18),
          ],
        ),
      ),
    );
  }

  /// 現場の予定1つ（搬入・搬出・立ち寄りなど）。
  Widget _stopCard(BuildContext context, TravelStop stop, Color color) {
    final job = stop.job;
    final extra = job is ExtraStopJob ? job.stop : null;
    final work = stop.work;
    return _StripedCard(
      color: color,
      margin: const EdgeInsets.symmetric(vertical: 4),
      padding: const EdgeInsets.fromLTRB(10, 8, 6, 8),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Row(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              SizedBox(
                width: 48,
                child: Text(
                  formatMinutes(stop.minutes),
                  style: const TextStyle(
                    fontWeight: FontWeight.w700,
                    fontFeatures: [FontFeature.tabularFigures()],
                  ),
                ),
              ),
              Expanded(
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Text(
                      extra == null
                          ? '${stop.milestone.label}  ${job.title}'
                          : [
                              extraStopLabel,
                              extra.purpose,
                            ].where((s) => s.isNotEmpty).join('  '),
                      style: const TextStyle(fontWeight: FontWeight.w600),
                    ),
                    Text(
                      plan.placeName(stop.placeId),
                      style: const TextStyle(
                        fontSize: 12,
                        color: AppColors.textSecondary,
                      ),
                    ),
                    if (extra != null)
                      Text(
                        '滞在${_formatDurationMinutes(extra.stayMinutes)}'
                        '（〜${formatMinutes(stop.readyAt)}）',
                        style: const TextStyle(fontSize: 12),
                      ),
                  ],
                ),
              ),
              if (extra != null) ...[
                IconButton(
                  tooltip: '編集',
                  visualDensity: VisualDensity.compact,
                  icon: const Icon(Icons.edit_outlined, size: 20),
                  onPressed: () =>
                      _showExtraStopEditor(context, plan, existing: extra),
                ),
                IconButton(
                  tooltip: '削除',
                  visualDensity: VisualDensity.compact,
                  icon: const Icon(Icons.delete_outline, size: 20),
                  onPressed: () async {
                    if (await _confirmDeleteExtraStop(context, extra)) {
                      await plan.deleteExtraStop(extra);
                    }
                  },
                ),
              ],
            ],
          ),
          if (extra == null && work != StopWork.none)
            _workChooser(context, job, work),
          if (extra == null)
            Wrap(
              spacing: 4,
              crossAxisAlignment: WrapCrossAlignment.center,
              children: [
                if (vehicle != null)
                  _vehicleShareButton(context, job, vehicle!, stop),
                TextButton.icon(
                  style: TextButton.styleFrom(
                    visualDensity: VisualDensity.compact,
                  ),
                  onPressed: () => _openJobEstimate(context, plan, job),
                  icon: const Icon(Icons.description_outlined, size: 18),
                  label: const Text('見積を見る'),
                ),
                // この予定のあと（設営・撤収が終わる時刻）に立ち寄りを足す。
                if (vehicle != null)
                  TextButton.icon(
                    style: TextButton.styleFrom(
                      visualDensity: VisualDensity.compact,
                    ),
                    onPressed: () => _showExtraStopEditor(
                      context,
                      plan,
                      vehicle: vehicle,
                      initialMinutes: stop.readyAt,
                    ),
                    icon: const Icon(Icons.add_location_alt_outlined, size: 18),
                    label: const Text('このあとに立ち寄りを追加'),
                  ),
              ],
            ),
        ],
      ),
    );
  }
}

/// 設営と撤収の両方の予定がある案件か（車の担当を分けられるか）。
bool _hasSetupAndTeardown(ScheduleJob job) {
  final works = {for (final m in job.milestones) stopWorkOf(m.label)};
  return works.contains(StopWork.setup) && works.contains(StopWork.teardown);
}

/// 案件の見積を開く。予約が見つかればその予約の見積に絞り、
/// なければ案件名で見積を探す。戻ると車ごとの動きに戻る。
Future<void> _openJobEstimate(
  BuildContext context,
  _DayTravelPlan plan,
  ScheduleJob job,
) {
  final booking = plan.bookingOf(job);
  final customer = booking?.customerName.trim() ?? '';
  final query = customer.isNotEmpty
      ? customer
      : (booking?.venueName.trim().isNotEmpty ?? false)
      ? booking!.venueName.trim()
      : job.title.trim();
  return Navigator.of(context).push(
    MaterialPageRoute(
      builder: (_) => DropboxEstimateTabScreen(
        initialSearchQuery: query.isEmpty ? null : query,
        initialDeliveryDate: booking?.bookingDate.isEmpty ?? true
            ? null
            : booking!.bookingDate,
        initialEstimateJobId: booking?.estimateJobId.isEmpty ?? true
            ? null
            : booking!.estimateJobId,
        expandInitialResults: true,
      ),
    ),
  );
}

// ---------------------------------------------------------------------------
// 車両別：車ごとに一日の流れを横に並べたチェーン表示。
// ---------------------------------------------------------------------------

class _DayScheduleVehicleFlowView extends StatelessWidget {
  final _DayTravelPlan travel;

  const _DayScheduleVehicleFlowView({required this.travel});

  @override
  Widget build(BuildContext context) {
    if (travel.groups.isEmpty) {
      return const EmptyStateView(
        message: '現場が分かる予定がありません',
        icon: Icons.local_shipping_outlined,
      );
    }
    return ListView.separated(
      padding: const EdgeInsets.all(16),
      itemCount: travel.groups.length,
      separatorBuilder: (context, _) => const SizedBox(height: 24),
      itemBuilder: (context, index) =>
          _VehicleFlowLane(plan: travel, group: travel.groups[index]),
    );
  }
}

class _VehicleFlowLane extends StatelessWidget {
  final _DayTravelPlan plan;
  final TravelGroup group;

  const _VehicleFlowLane({required this.plan, required this.group});

  @override
  Widget build(BuildContext context) {
    final vehicle = group.vehicle;
    final color = vehicle == null
        ? _noVehicleColor
        : (_vehicleColorMap[vehicle] ?? _noVehicleColor);
    final label = vehicle ?? '車未記入: ${group.stops.first.job.title}';

    return InkWell(
      borderRadius: BorderRadius.circular(12),
      onTap: vehicle == null
          ? null
          : () => _showVehicleDaySheet(context, plan, vehicle),
      child: Padding(
        padding: const EdgeInsets.symmetric(vertical: 4),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Row(
              children: [
                Icon(
                  vehicle == null
                      ? Icons.person_outline
                      : Icons.local_shipping_outlined,
                  size: 18,
                  color: color,
                ),
                const SizedBox(width: 6),
                Expanded(
                  child: Text(
                    label,
                    style: TextStyle(fontWeight: FontWeight.w700, color: color),
                    overflow: TextOverflow.ellipsis,
                  ),
                ),
                if (vehicle != null)
                  const Icon(
                    Icons.chevron_right,
                    size: 18,
                    color: AppColors.textSecondary,
                  ),
              ],
            ),
            const SizedBox(height: 8),
            SingleChildScrollView(
              scrollDirection: Axis.horizontal,
              padding: const EdgeInsets.only(right: 16),
              child: Row(children: _buildChain(color)),
            ),
          ],
        ),
      ),
    );
  }

  List<Widget> _buildChain(Color color) {
    final segments = <Widget>[];

    void addTravel(TravelLeg leg) {
      segments.add(_FlowPill.travel(minutes: plan.results[leg]?.minutes));
    }

    void addJob(TravelStop stop) {
      final job = stop.job;
      final extra = job is ExtraStopJob ? job.stop : null;
      segments.add(
        _FlowPill.job(
          title: extra == null
              ? job.title
              : [
                  extraStopLabel,
                  extra.purpose,
                ].where((s) => s.isNotEmpty).join('  '),
          color: color,
        ),
      );
      final work = stop.work;
      if (extra == null && work != StopWork.none) {
        final minutes = plan.workMinutesOf(job, work);
        segments.add(
          _FlowPill.work(
            text:
                '${work == StopWork.setup ? '設営' : '撤収'}'
                '${_formatDurationMinutes(minutes)}',
            color: color,
          ),
        );
      }
    }

    addTravel(
      plan.legs.firstWhere(
        (l) =>
            l.vehicle == group.vehicle &&
            l.hop == null &&
            l.from == null &&
            l.to?.job == group.stops.first.job,
        orElse: () => group.departure,
      ),
    );
    for (var i = 0; i < group.stops.length; i++) {
      addJob(group.stops[i]);
      if (i < group.hops.length) {
        final hop = group.hops[i];
        final legs = [
          for (final leg in plan.legs)
            if (leg.hop == hop) leg,
        ];
        if (legs.isEmpty) {
          segments.add(_FlowPill.note('現場で待機'));
        } else {
          for (final leg in legs) {
            addTravel(leg);
          }
        }
      }
    }
    addTravel(
      plan.legs.firstWhere(
        (l) =>
            l.vehicle == group.vehicle &&
            l.hop == null &&
            l.to == null &&
            l.from?.job == group.stops.last.job,
        orElse: () => group.finalReturn,
      ),
    );
    return segments;
  }
}

/// チェーンの中の1区間を表す、つながって見える丸いピル。
class _FlowPill extends StatelessWidget {
  final String text;
  final Color background;
  final Color foreground;
  final Color borderColor;

  const _FlowPill({
    required this.text,
    required this.background,
    required this.foreground,
    required this.borderColor,
  });

  factory _FlowPill.travel({required int? minutes}) => _FlowPill(
    text: minutes == null ? '計算中…' : '→${_formatDurationMinutes(minutes)}',
    background: Colors.transparent,
    foreground: AppColors.textSecondary,
    borderColor: AppColors.dividerGrey,
  );

  factory _FlowPill.job({required String title, required Color color}) =>
      _FlowPill(
        text: title,
        background: color,
        foreground: Colors.white,
        borderColor: color,
      );

  factory _FlowPill.work({required String text, required Color color}) =>
      _FlowPill(
        text: text,
        background: color.withValues(alpha: 0.12),
        foreground: color,
        borderColor: color.withValues(alpha: 0.4),
      );

  factory _FlowPill.note(String text) => _FlowPill(
    text: text,
    background: AppColors.subtleFill,
    foreground: AppColors.textSecondary,
    borderColor: AppColors.dividerGrey,
  );

  @override
  Widget build(BuildContext context) => Container(
    margin: const EdgeInsets.only(right: 6),
    padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 9),
    decoration: BoxDecoration(
      color: background,
      borderRadius: BorderRadius.circular(999),
      border: Border.all(color: borderColor),
    ),
    child: Text(
      text,
      style: TextStyle(
        fontWeight: FontWeight.w600,
        fontSize: 13,
        color: foreground,
      ),
    ),
  );
}

/// 左に車の色の帯がある、角丸のカード。
///
/// 色の違う枠線に角丸は付けられない（開発ビルドではエラーで描かれない）ので、
/// 外側の角丸の枠で切り抜き、内側に左の帯だけを描く。
class _StripedCard extends StatelessWidget {
  final Color color;
  final Widget child;
  final EdgeInsetsGeometry? margin;
  final EdgeInsetsGeometry? padding;

  const _StripedCard({
    required this.color,
    required this.child,
    this.margin,
    this.padding,
  });

  @override
  Widget build(BuildContext context) => Container(
    width: double.infinity,
    margin: margin,
    clipBehavior: Clip.antiAlias,
    decoration: BoxDecoration(
      color: AppColors.surface,
      borderRadius: BorderRadius.circular(8),
      border: Border.all(color: AppColors.dividerGrey),
    ),
    child: Container(
      padding: padding,
      decoration: BoxDecoration(
        border: Border(left: BorderSide(color: color, width: 4)),
      ),
      child: child,
    ),
  );
}

Future<bool> _confirmDeleteExtraStop(
  BuildContext context,
  ExtraStop stop,
) async =>
    await showDialog<bool>(
      context: context,
      builder: (context) => AlertDialog(
        title: const Text('立ち寄りを削除しますか？'),
        content: Text('${formatMinutes(stop.minutes)}  ${stop.title}'),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(context, false),
            child: const Text('やめる'),
          ),
          TextButton(
            onPressed: () => Navigator.pop(context, true),
            child: const Text('削除', style: TextStyle(color: AppColors.danger)),
          ),
        ],
      ),
    ) ??
    false;

/// 立ち寄りを足す・直す。[existing] があれば編集、なければ [vehicle] に足す。
/// [initialMinutes] は新しく足すときの最初の時刻（なければ12:00）。
Future<void> _showExtraStopEditor(
  BuildContext context,
  _DayTravelPlan plan, {
  String? vehicle,
  ExtraStop? existing,
  int? initialMinutes,
}) => showAppBottomSheet<void>(
  context: context,
  builder: (context) => _ExtraStopEditor(
    plan: plan,
    vehicle: existing?.vehicle ?? vehicle!,
    existing: existing,
    initialMinutes: initialMinutes,
  ),
);

class _ExtraStopEditor extends StatefulWidget {
  final _DayTravelPlan plan;
  final String vehicle;
  final ExtraStop? existing;
  final int? initialMinutes;

  const _ExtraStopEditor({
    required this.plan,
    required this.vehicle,
    this.existing,
    this.initialMinutes,
  });

  @override
  State<_ExtraStopEditor> createState() => _ExtraStopEditorState();
}

class _ExtraStopEditorState extends State<_ExtraStopEditor> {
  late int _minutes =
      widget.existing?.minutes ?? widget.initialMinutes ?? 12 * 60;
  late int _stay = widget.existing?.stayMinutes ?? 15;
  bool _saving = false;

  /// 地図で選んだ地点。null は「指定しない」（直前の予定と同じ場所にいる扱い）。
  late LatLng? _point = widget.existing?.isMapPoint == true
      ? LatLng(widget.existing!.lat!, widget.existing!.lng!)
      : null;

  Future<void> _pickOnMap() async {
    // 地図の最初の位置：選んだ地点、なければ大阪市内。
    final picked = await Navigator.of(context).push<LatLng>(
      MaterialPageRoute(
        builder: (_) => MapPickerScreen(
          initialLat: _point?.latitude ?? 34.6937,
          initialLng: _point?.longitude ?? 135.5023,
        ),
      ),
    );
    if (picked != null) setState(() => _point = picked);
  }

  Future<void> _pickTime() async {
    final picked = await showTimePicker(
      context: context,
      initialTime: TimeOfDay(
        hour: (_minutes ~/ 60) % 24,
        minute: _minutes % 60,
      ),
      builder: (context, child) => MediaQuery(
        data: MediaQuery.of(context).copyWith(alwaysUse24HourFormat: true),
        child: child!,
      ),
    );
    if (picked != null) {
      setState(() => _minutes = picked.hour * 60 + picked.minute);
    }
  }

  /// 場所を指定しないときの場所：その時刻の直前の予定と同じ場所（移動は増えない）。
  /// 直前に予定がなければ倉庫。
  String _placeIdAt(int minutes) {
    final existingId = widget.existing?.id;
    final before = [
      for (final s
          in widget.plan.groupFor(widget.vehicle)?.stops ??
              const <TravelStop>[])
        if (s.minutes <= minutes &&
            !(s.job is ExtraStopJob &&
                (s.job as ExtraStopJob).stop.id == existingId))
          s,
    ];
    return before.isEmpty ? depotPlaceId : before.last.placeId;
  }

  Future<void> _save() async {
    final point = _point;
    // 地図の地点なら場所IDは保存するときに決まる（この立ち寄り自身を指す）。
    final placeId = point == null ? _placeIdAt(_minutes) : '';
    setState(() => _saving = true);
    await widget.plan.saveExtraStop(
      ExtraStop(
        id: widget.existing?.id ?? '',
        vehicle: widget.vehicle,
        purpose: widget.existing?.purpose ?? '',
        placeId: placeId,
        placeName: point == null ? widget.plan.placeName(placeId) : '地図の地点',
        minutes: _minutes,
        stayMinutes: _stay,
        lat: point?.latitude,
        lng: point?.longitude,
      ),
    );
    if (mounted) Navigator.of(context).pop();
  }

  @override
  Widget build(BuildContext context) {
    const sectionStyle = TextStyle(
      fontSize: 12,
      fontWeight: FontWeight.w700,
      color: AppColors.textSecondary,
    );
    return SafeArea(
      child: Padding(
        padding: EdgeInsets.fromLTRB(
          20,
          16,
          20,
          16 + MediaQuery.viewInsetsOf(context).bottom,
        ),
        child: SingleChildScrollView(
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            mainAxisSize: MainAxisSize.min,
            children: [
              Text(
                '${widget.existing == null ? '立ち寄りを追加' : '立ち寄りを編集'}'
                '（${widget.vehicle}）',
                style: const TextStyle(
                  fontSize: 17,
                  fontWeight: FontWeight.w700,
                ),
              ),
              const SizedBox(height: 12),
              const Text('場所（任意）', style: sectionStyle),
              const SizedBox(height: 4),
              Wrap(
                spacing: 6,
                runSpacing: 4,
                children: [
                  ChoiceChip(
                    label: const Text('指定しない'),
                    selected: _point == null,
                    onSelected: (_) => setState(() => _point = null),
                  ),
                  ChoiceChip(
                    avatar: const Icon(Icons.map_outlined, size: 18),
                    label: Text(_point == null ? '地図から選ぶ' : '地図の地点（選び直す）'),
                    selected: _point != null,
                    onSelected: (_) => _pickOnMap(),
                  ),
                ],
              ),
              Padding(
                padding: const EdgeInsets.only(top: 2),
                child: Text(
                  _point == null
                      ? '指定しないと、直前の予定と同じ場所（${widget.plan.placeName(_placeIdAt(_minutes))}）にいる扱いです'
                      : '${_point!.latitude.toStringAsFixed(5)}, '
                            '${_point!.longitude.toStringAsFixed(5)}（移動時間に入ります）',
                  style: const TextStyle(
                    fontSize: 11,
                    color: AppColors.textSecondary,
                  ),
                ),
              ),
              const SizedBox(height: 14),
              const Text('時刻', style: sectionStyle),
              const SizedBox(height: 4),
              OutlinedButton.icon(
                onPressed: _pickTime,
                icon: const Icon(Icons.schedule, size: 18),
                label: Text(
                  formatMinutes(_minutes),
                  style: const TextStyle(
                    fontSize: 16,
                    fontWeight: FontWeight.w700,
                  ),
                ),
              ),
              const SizedBox(height: 14),
              Text(
                '滞在（〜${formatMinutes(_minutes + _stay)}）',
                style: sectionStyle,
              ),
              const SizedBox(height: 4),
              Wrap(
                spacing: 4,
                runSpacing: 4,
                children: [
                  for (final choice in {
                    ...extraStopStayChoices,
                    _stay,
                  }.toList()..sort())
                    ChoiceChip(
                      label: Text(_formatDurationMinutes(choice)),
                      selected: choice == _stay,
                      visualDensity: VisualDensity.compact,
                      onSelected: (_) => setState(() => _stay = choice),
                    ),
                ],
              ),
              const SizedBox(height: 20),
              Row(
                mainAxisAlignment: MainAxisAlignment.end,
                children: [
                  TextButton(
                    onPressed: () => Navigator.of(context).pop(),
                    child: const Text('やめる'),
                  ),
                  const SizedBox(width: 8),
                  FilledButton(
                    onPressed: _saving ? null : _save,
                    child: const Text('保存'),
                  ),
                ],
              ),
            ],
          ),
        ),
      ),
    );
  }
}
