part of '../main.dart';

// --- 案件ジャンル別の集計 ---
class GenreStatsScreen extends StatefulWidget {
  const GenreStatsScreen({super.key});

  @override
  State<GenreStatsScreen> createState() => _GenreStatsScreenState();
}

class _GenreStatsScreenState extends State<GenreStatsScreen> {
  /// 集計する年。null は全期間。
  int? _year = DateTime.now().year;
  late Future<List<QueryDocumentSnapshot<Map<String, dynamic>>>> _future;

  @override
  void initState() {
    super.initState();
    _future = _fetch();
  }

  Future<List<QueryDocumentSnapshot<Map<String, dynamic>>>> _fetch() async {
    Query<Map<String, dynamic>> query = FirebaseFirestore.instance.collection(
      'bookings',
    );
    final year = _year;
    if (year != null) {
      // bookingDate は "yyyy/MM/dd" の文字列なので、年の接頭辞で範囲指定できる。
      query = query
          .where('bookingDate', isGreaterThanOrEqualTo: '$year/')
          .where('bookingDate', isLessThan: '${year + 1}/');
    }
    final snapshot = await query.get();
    final docs = snapshot.docs.toList()
      ..sort((a, b) {
        final aDate = (a.data()['bookingDate'] ?? '').toString();
        final bDate = (b.data()['bookingDate'] ?? '').toString();
        return bDate.compareTo(aDate);
      });
    return docs;
  }

  void _reload() {
    setState(() => _future = _fetch());
  }

  void _changeYear(int? year) {
    if (_year == year) return;
    _year = year;
    _reload();
  }

  Future<void> _openBooking(
    QueryDocumentSnapshot<Map<String, dynamic>> doc,
  ) async {
    await showAppBottomSheet(
      context: context,
      builder: (_) => BookingDetailSheet(data: doc.data(), docId: doc.id),
    );
    // 詳細から編集してジャンルを付けた場合に備えて取り直す。
    if (mounted) _reload();
  }

  @override
  Widget build(BuildContext context) {
    return Scaffold(
      appBar: AppBar(
        title: const Text('ジャンル別集計'),
        actions: [
          IconButton(
            icon: const Icon(Icons.refresh),
            tooltip: '再読み込み',
            onPressed: _reload,
          ),
        ],
      ),
      body: Column(
        children: [
          _buildPeriodSelector(),
          Expanded(
            child:
                FutureBuilder<
                  List<QueryDocumentSnapshot<Map<String, dynamic>>>
                >(
                  future: _future,
                  builder: (context, snapshot) {
                    if (snapshot.hasError) {
                      return ErrorRetryView(onRetry: _reload);
                    }
                    if (!snapshot.hasData) return const LoadingView();
                    return _buildSummary(snapshot.data!);
                  },
                ),
          ),
        ],
      ),
    );
  }

  Widget _buildPeriodSelector() {
    final year = _year;
    return Padding(
      padding: const EdgeInsets.fromLTRB(16, 12, 16, 4),
      child: Row(
        children: [
          IconButton(
            icon: const Icon(Icons.chevron_left),
            tooltip: '前の年',
            onPressed: () => _changeYear((year ?? DateTime.now().year) - 1),
          ),
          Expanded(
            child: Text(
              year == null ? '全期間' : '$year年',
              textAlign: TextAlign.center,
              style: const TextStyle(fontSize: 18, fontWeight: FontWeight.bold),
            ),
          ),
          IconButton(
            icon: const Icon(Icons.chevron_right),
            tooltip: '次の年',
            onPressed: () => _changeYear((year ?? DateTime.now().year) + 1),
          ),
          const SizedBox(width: 8),
          FilterChip(
            label: const Text('全期間'),
            selected: year == null,
            onSelected: (selected) =>
                _changeYear(selected ? null : DateTime.now().year),
          ),
        ],
      ),
    );
  }

  Widget _buildSummary(List<QueryDocumentSnapshot<Map<String, dynamic>>> docs) {
    final summary = summarizeBookingGenres(docs.map((d) => d.data()['genre']));
    final docsByGenre =
        <String?, List<QueryDocumentSnapshot<Map<String, dynamic>>>>{};
    for (final doc in docs) {
      final genre = normalizeBookingGenre(doc.data()['genre']);
      docsByGenre.putIfAbsent(genre, () => []).add(doc);
    }
    final assigned = summary.assignedCount;

    return RefreshIndicator(
      onRefresh: () async {
        _reload();
        await _future;
      },
      child: ListView(
        padding: const EdgeInsets.fromLTRB(16, 8, 16, 24),
        children: [
          Text(
            '案件 ${summary.totalCount}件（ジャンル設定済み $assigned件・未設定 ${summary.unsetCount}件）',
            style: const TextStyle(color: AppColors.textSecondary),
          ),
          const SizedBox(height: 4),
          const Text(
            '割合はジャンル設定済みの案件に対する割合です',
            style: TextStyle(fontSize: 11, color: AppColors.textSecondary),
          ),
          const SizedBox(height: 12),
          for (final c in summary.counts) ...[
            _buildGenreCard(
              label: c.label,
              count: c.count,
              ratio: assigned == 0 ? null : c.count / assigned,
              docs: docsByGenre[c.label] ?? const [],
            ),
            const SizedBox(height: 8),
          ],
          const SizedBox(height: 8),
          _buildGenreCard(
            label: '未設定',
            count: summary.unsetCount,
            ratio: null,
            docs: docsByGenre[null] ?? const [],
            muted: true,
          ),
        ],
      ),
    );
  }

  Widget _buildGenreCard({
    required String label,
    required int count,
    required double? ratio,
    required List<QueryDocumentSnapshot<Map<String, dynamic>>> docs,
    bool muted = false,
  }) {
    final percent = ratio == null ? '' : '  ${(ratio * 100).round()}%';
    return SectionCard(
      child: Theme(
        // ExpansionTile の上下の区切り線を消す
        data: Theme.of(context).copyWith(dividerColor: Colors.transparent),
        child: ExpansionTile(
          enabled: docs.isNotEmpty,
          tilePadding: const EdgeInsets.symmetric(horizontal: 12),
          title: Row(
            children: [
              Expanded(
                child: Text(
                  label,
                  style: TextStyle(
                    fontWeight: FontWeight.bold,
                    color: muted ? AppColors.textSecondary : null,
                  ),
                ),
              ),
              Text(
                '$count件$percent',
                style: const TextStyle(fontWeight: FontWeight.bold),
              ),
            ],
          ),
          subtitle: ratio == null
              ? null
              : Padding(
                  padding: const EdgeInsets.only(top: 6),
                  child: ClipRRect(
                    borderRadius: BorderRadius.circular(4),
                    child: LinearProgressIndicator(
                      value: ratio,
                      minHeight: 8,
                      backgroundColor: AppColors.subtleFill,
                      color: AppColors.brandOrange,
                    ),
                  ),
                ),
          children: [
            for (final doc in docs)
              ListTile(
                dense: true,
                title: Text(
                  (doc.data()['customerName'] ?? '').toString().trim().isEmpty
                      ? '(案件名なし)'
                      : doc.data()['customerName'].toString(),
                ),
                subtitle: Text(
                  [
                    (doc.data()['bookingDate'] ?? '').toString(),
                    (doc.data()['venueName'] ?? '').toString(),
                  ].where((s) => s.trim().isNotEmpty).join('  '),
                ),
                trailing: const Icon(Icons.chevron_right, size: 18),
                onTap: () => _openBooking(doc),
              ),
          ],
        ),
      ),
    );
  }
}
