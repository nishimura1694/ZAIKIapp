part of '../main.dart';

// --- 写真アルバム ---
// 予約に添付された写真を月ごと・時系列でまとめて振り返れる一覧。

class _AlbumPhoto {
  final String url;
  final String bookingId;
  final String customerName;
  final String venueName;
  final String bookingDate;
  final String monthKey;

  const _AlbumPhoto({
    required this.url,
    required this.bookingId,
    required this.customerName,
    required this.venueName,
    required this.bookingDate,
    required this.monthKey,
  });
}

String _albumMonthKeyFromBookingDate(String bookingDate) {
  final normalized = bookingDate.trim().replaceAll('-', '/');
  final match = RegExp(r'^(\d{4})/(\d{1,2})').firstMatch(normalized);
  if (match == null) return '';
  final year = match.group(1)!;
  final month = match.group(2)!.padLeft(2, '0');
  return '$year/$month';
}

String _albumFormatMonthLabel(String monthKey) {
  final parts = monthKey.split('/');
  if (parts.length != 2) return '日付不明';
  return '${parts[0]}年${parts[1]}月';
}

class PhotoAlbumScreen extends StatefulWidget {
  const PhotoAlbumScreen({super.key});

  @override
  State<PhotoAlbumScreen> createState() => _PhotoAlbumScreenState();
}

class _PhotoAlbumScreenState extends State<PhotoAlbumScreen>
    with AutomaticKeepAliveClientMixin {
  final ScrollController _scrollController = ScrollController();
  final Set<String> _expandedMonths = {};
  // 「すべて表示/閉じる」の一括操作時だけキーを変えてExpansionTileを
  // 作り直させ、画面外(未構築)の月にも初期展開状態を強制反映させる。
  int _expansionEpoch = 0;

  @override
  bool get wantKeepAlive => true;

  @override
  void dispose() {
    _scrollController.dispose();
    super.dispose();
  }

  /// タブを再選択した際に一覧を初期表示状態に戻す。
  void resetToInitialState() {
    if (_scrollController.hasClients) {
      _scrollController.jumpTo(0);
    }
  }

  Future<void> _refresh() async {
    await FirebaseFirestore.instance
        .collection('bookings')
        .get(const GetOptions(source: Source.server));
    await Future<void>.delayed(const Duration(milliseconds: 300));
  }

  Future<void> _openBookingDetail(String bookingId) async {
    try {
      final doc = await FirebaseFirestore.instance
          .collection('bookings')
          .doc(bookingId)
          .get();
      if (!doc.exists || !mounted) return;
      showAppBottomSheet(
        context: context,
        builder: (_) => BookingDetailSheet(data: doc.data()!, docId: doc.id),
      );
    } catch (_) {
      if (!mounted) return;
      ScaffoldMessenger.of(
        context,
      ).showSnackBar(const SnackBar(content: Text('予約情報の取得に失敗しました')));
    }
  }

  void _openViewer(List<_AlbumPhoto> photos, int initialIndex) {
    Navigator.of(context).push(
      MaterialPageRoute(
        builder: (_) => _AlbumPhotoViewer(
          photos: photos,
          initialIndex: initialIndex,
          onOpenBooking: _openBookingDetail,
        ),
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    super.build(context);
    return Scaffold(
      appBar: AppBar(title: const Text('写真アルバム')),
      body: StreamBuilder<QuerySnapshot<Map<String, dynamic>>>(
        stream: FirebaseFirestore.instance
            .collection('bookings')
            .orderBy('bookingDate', descending: true)
            .limit(400)
            .snapshots(),
        builder: (context, snapshot) {
          if (snapshot.hasError && !snapshot.hasData) {
            return ErrorRetryView(onRetry: () => setState(() {}));
          }
          if (!snapshot.hasData) {
            return const SkeletonList();
          }

          final photos = <_AlbumPhoto>[];
          for (final doc in snapshot.data!.docs) {
            final data = doc.data();
            final urls = (data['imageUrls'] as List?) ?? const [];
            if (urls.isEmpty) continue;
            final bookingDate = (data['bookingDate'] ?? '').toString();
            final monthKey = _albumMonthKeyFromBookingDate(bookingDate);
            for (final rawUrl in urls) {
              final url = rawUrl.toString();
              if (url.isEmpty) continue;
              photos.add(
                _AlbumPhoto(
                  url: url,
                  bookingId: doc.id,
                  customerName: (data['customerName'] ?? '').toString(),
                  venueName: (data['venueName'] ?? '').toString(),
                  bookingDate: bookingDate,
                  monthKey: monthKey,
                ),
              );
            }
          }

          if (photos.isEmpty) {
            return RefreshIndicator(
              onRefresh: _refresh,
              child: ListView(
                physics: const AlwaysScrollableScrollPhysics(),
                children: const [
                  SizedBox(height: 80),
                  EmptyStateView(
                    icon: Icons.photo_library_outlined,
                    message: 'まだ写真がアップロードされていません',
                  ),
                ],
              ),
            );
          }

          // すでに bookingDate 降順で取得しているため、先頭から詰めるだけで
          // 月ごと・時系列のグルーピングになる。日付が解釈できない予約は
          // 月をまたいで混在しうるため、一度グループ化してから表示順を
          // 作り直し、ビューア用のインデックスが必ず連続するようにする。
          final monthKeys = <String>[];
          final photosByMonth = <String, List<_AlbumPhoto>>{};
          for (final photo in photos) {
            final key = photo.monthKey;
            (photosByMonth[key] ??= []).add(photo);
            if (!monthKeys.contains(key)) monthKeys.add(key);
          }
          final orderedPhotos = <_AlbumPhoto>[
            for (final key in monthKeys) ...photosByMonth[key]!,
          ];
          final monthStartIndex = <String, int>{};
          var runningIndex = 0;
          for (final key in monthKeys) {
            monthStartIndex[key] = runningIndex;
            runningIndex += photosByMonth[key]!.length;
          }

          return RefreshIndicator(
            onRefresh: _refresh,
            child: ListView(
              controller: _scrollController,
              physics: const AlwaysScrollableScrollPhysics(),
              padding: const EdgeInsets.only(bottom: 24),
              children: [
                Padding(
                  padding: const EdgeInsets.fromLTRB(16, 16, 16, 4),
                  child: Row(
                    children: [
                      Text(
                        '全${photos.length}枚',
                        style: const TextStyle(
                          color: AppColors.textSecondary,
                          fontSize: 12,
                        ),
                      ),
                      const Spacer(),
                      Builder(
                        builder: (context) {
                          final allExpanded =
                              monthKeys.isNotEmpty &&
                              monthKeys.every(_expandedMonths.contains);
                          return TextButton.icon(
                            onPressed: () {
                              setState(() {
                                if (allExpanded) {
                                  _expandedMonths.clear();
                                } else {
                                  _expandedMonths
                                    ..clear()
                                    ..addAll(monthKeys);
                                }
                                _expansionEpoch++;
                              });
                            },
                            icon: Icon(
                              allExpanded
                                  ? Icons.unfold_less
                                  : Icons.unfold_more,
                              size: 18,
                            ),
                            label: Text(allExpanded ? 'すべて閉じる' : 'すべて表示'),
                          );
                        },
                      ),
                    ],
                  ),
                ),
                for (final monthKey in monthKeys)
                  _buildMonthSection(
                    monthKey: monthKey,
                    monthPhotos: photosByMonth[monthKey]!,
                    startIndex: monthStartIndex[monthKey]!,
                    orderedPhotos: orderedPhotos,
                  ),
              ],
            ),
          );
        },
      ),
    );
  }

  Widget _buildMonthSection({
    required String monthKey,
    required List<_AlbumPhoto> monthPhotos,
    required int startIndex,
    required List<_AlbumPhoto> orderedPhotos,
  }) {
    return Padding(
      padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 4),
      child: Theme(
        data: Theme.of(context).copyWith(dividerColor: Colors.transparent),
        child: ExpansionTile(
          key: ValueKey<String>('$monthKey-$_expansionEpoch'),
          initiallyExpanded: _expandedMonths.contains(monthKey),
          onExpansionChanged: (expanded) {
            setState(() {
              if (expanded) {
                _expandedMonths.add(monthKey);
              } else {
                _expandedMonths.remove(monthKey);
              }
            });
          },
          tilePadding: EdgeInsets.zero,
          childrenPadding: const EdgeInsets.only(bottom: 12),
          title: Text(
            _albumFormatMonthLabel(monthKey),
            style: const TextStyle(fontWeight: FontWeight.bold, fontSize: 16),
          ),
          subtitle: Text(
            '${monthPhotos.length}枚',
            style: const TextStyle(
              color: AppColors.textSecondary,
              fontSize: 12,
            ),
          ),
          children: [
            GridView.builder(
              key: ValueKey<String>('photos-$monthKey'),
              shrinkWrap: true,
              physics: const NeverScrollableScrollPhysics(),
              clipBehavior: Clip.hardEdge,
              gridDelegate: const SliverGridDelegateWithMaxCrossAxisExtent(
                maxCrossAxisExtent: 160,
                mainAxisSpacing: 10,
                crossAxisSpacing: 10,
                childAspectRatio: 1,
              ),
              itemCount: monthPhotos.length,
              itemBuilder: (context, i) {
                final photo = monthPhotos[i];
                final globalIndex = startIndex + i;
                return GestureDetector(
                  onTap: () => _openViewer(orderedPhotos, globalIndex),
                  child: AspectRatio(
                    aspectRatio: 1,
                    child: ClipRRect(
                      borderRadius: BorderRadius.circular(8),
                      child: SizedBox.expand(
                        child: Image.network(
                          photo.url,
                          fit: BoxFit.cover,
                          cacheWidth: 640,
                          cacheHeight: 640,
                          filterQuality: FilterQuality.medium,
                          errorBuilder: (context, error, stackTrace) =>
                              Container(
                                color: AppColors.subtleFill,
                                child: const Icon(
                                  Icons.broken_image_outlined,
                                  color: Colors.grey,
                                ),
                              ),
                        ),
                      ),
                    ),
                  ),
                );
              },
            ),
          ],
        ),
      ),
    );
  }
}

class _AlbumPhotoViewer extends StatefulWidget {
  final List<_AlbumPhoto> photos;
  final int initialIndex;
  final ValueChanged<String> onOpenBooking;

  const _AlbumPhotoViewer({
    required this.photos,
    required this.initialIndex,
    required this.onOpenBooking,
  });

  @override
  State<_AlbumPhotoViewer> createState() => _AlbumPhotoViewerState();
}

class _AlbumPhotoViewerState extends State<_AlbumPhotoViewer> {
  late final PageController _pageController = PageController(
    initialPage: widget.initialIndex,
  );
  late int _currentIndex = widget.initialIndex;

  @override
  void dispose() {
    _pageController.dispose();
    super.dispose();
  }

  Future<void> _copyLink(String url) async {
    await Clipboard.setData(ClipboardData(text: url));
    if (!mounted) return;
    ScaffoldMessenger.of(
      context,
    ).showSnackBar(const SnackBar(content: Text('画像のリンクをコピーしました')));
  }

  void _goToPrevious() {
    if (_currentIndex <= 0) return;
    _pageController.previousPage(
      duration: const Duration(milliseconds: 220),
      curve: Curves.easeOut,
    );
  }

  void _goToNext() {
    if (_currentIndex >= widget.photos.length - 1) return;
    _pageController.nextPage(
      duration: const Duration(milliseconds: 220),
      curve: Curves.easeOut,
    );
  }

  Future<void> _openExternally(String url) async {
    try {
      final uri = Uri.parse(url);
      if (await canLaunchUrl(uri)) {
        await launchUrl(uri, mode: LaunchMode.externalApplication);
      } else if (mounted) {
        ScaffoldMessenger.of(
          context,
        ).showSnackBar(const SnackBar(content: Text('画像を開けませんでした')));
      }
    } catch (e) {
      if (!mounted) return;
      ScaffoldMessenger.of(
        context,
      ).showSnackBar(SnackBar(content: Text('画像を開けませんでした: $e')));
    }
  }

  @override
  Widget build(BuildContext context) {
    final photo = widget.photos[_currentIndex];
    final captionParts = <String>[
      if (photo.customerName.isNotEmpty) photo.customerName,
      if (photo.venueName.isNotEmpty) photo.venueName,
      if (photo.bookingDate.isNotEmpty) photo.bookingDate,
    ];

    return Scaffold(
      backgroundColor: Colors.black,
      body: SafeArea(
        child: Stack(
          children: [
            PageView.builder(
              controller: _pageController,
              itemCount: widget.photos.length,
              onPageChanged: (index) => setState(() => _currentIndex = index),
              itemBuilder: (context, index) => InteractiveViewer(
                clipBehavior: Clip.hardEdge,
                child: Center(
                  child: Image.network(
                    widget.photos[index].url,
                    fit: BoxFit.contain,
                  ),
                ),
              ),
            ),
            Positioned(
              top: 8,
              left: 8,
              right: 8,
              child: Row(
                children: [
                  IconButton(
                    onPressed: () => Navigator.of(context).pop(),
                    icon: const Icon(Icons.close, color: Colors.white),
                  ),
                  Expanded(
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: [
                        if (captionParts.isNotEmpty)
                          Text(
                            captionParts.join(' / '),
                            maxLines: 2,
                            overflow: TextOverflow.ellipsis,
                            style: const TextStyle(
                              color: Colors.white,
                              fontSize: 13,
                            ),
                          ),
                        if (widget.photos.length <= 1)
                          Text(
                            '${_currentIndex + 1} / ${widget.photos.length}',
                            style: const TextStyle(
                              color: Colors.white70,
                              fontSize: 11,
                            ),
                          ),
                      ],
                    ),
                  ),
                ],
              ),
            ),
            Positioned(
              right: 12,
              bottom: 24,
              child: Column(
                mainAxisSize: MainAxisSize.min,
                children: [
                  _ViewerActionButton(
                    icon: Icons.event_note_outlined,
                    tooltip: 'この予約を見る',
                    onTap: () {
                      Navigator.of(context).pop();
                      widget.onOpenBooking(photo.bookingId);
                    },
                  ),
                  const SizedBox(height: 10),
                  _ViewerActionButton(
                    icon: Icons.link,
                    tooltip: 'リンクをコピー',
                    onTap: () => _copyLink(photo.url),
                  ),
                  const SizedBox(height: 10),
                  _ViewerActionButton(
                    icon: Icons.open_in_new,
                    tooltip: '外部アプリで開く',
                    onTap: () => _openExternally(photo.url),
                  ),
                ],
              ),
            ),
            if (widget.photos.length > 1)
              Positioned(
                left: 0,
                right: 0,
                bottom: 24,
                child: Row(
                  mainAxisAlignment: MainAxisAlignment.center,
                  children: [
                    IconButton.filledTonal(
                      onPressed: _currentIndex > 0 ? _goToPrevious : null,
                      icon: const Icon(Icons.chevron_left),
                    ),
                    const SizedBox(width: 16),
                    Text(
                      '${_currentIndex + 1} / ${widget.photos.length}',
                      style: const TextStyle(color: Colors.white),
                    ),
                    const SizedBox(width: 16),
                    IconButton.filledTonal(
                      onPressed: _currentIndex < widget.photos.length - 1
                          ? _goToNext
                          : null,
                      icon: const Icon(Icons.chevron_right),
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

class _ViewerActionButton extends StatelessWidget {
  final IconData icon;
  final String tooltip;
  final VoidCallback onTap;

  const _ViewerActionButton({
    required this.icon,
    required this.tooltip,
    required this.onTap,
  });

  @override
  Widget build(BuildContext context) {
    return Material(
      color: Colors.black54,
      borderRadius: BorderRadius.circular(999),
      child: InkWell(
        borderRadius: BorderRadius.circular(999),
        onTap: onTap,
        child: Padding(
          padding: const EdgeInsets.all(10),
          child: Tooltip(
            message: tooltip,
            child: Icon(icon, size: 20, color: Colors.white),
          ),
        ),
      ),
    );
  }
}
