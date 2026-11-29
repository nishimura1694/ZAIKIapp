part of '../main.dart';

// --- 会場詳細シート ---
class VenueDetailSheet extends StatefulWidget {
  final Map<String, dynamic> data;
  final String docId;
  const VenueDetailSheet({super.key, required this.data, required this.docId});

  @override
  State<VenueDetailSheet> createState() => _VenueDetailSheetState();
}

class _VenueDetailSheetState extends State<VenueDetailSheet> {
  late Map<String, dynamic> _currentData = Map<String, dynamic>.from(
    widget.data,
  );

  void _showVenuePhotoViewer(List<String> urls, int initialIndex) {
    Navigator.of(context).push(
      MaterialPageRoute(
        builder: (_) =>
            _VenuePhotoViewer(urls: urls, initialIndex: initialIndex),
      ),
    );
  }

  Future<void> _openMapForAddress(BuildContext context, String address) async {
    final String uri =
        'https://maps.google.com/?q=${Uri.encodeComponent(address)}';
    try {
      if (await canLaunchUrl(Uri.parse(uri))) {
        await launchUrl(Uri.parse(uri), mode: LaunchMode.externalApplication);
      } else if (context.mounted) {
        ScaffoldMessenger.of(
          context,
        ).showSnackBar(const SnackBar(content: Text('地図アプリを開けませんでした')));
      }
    } catch (e) {
      if (context.mounted) {
        ScaffoldMessenger.of(
          context,
        ).showSnackBar(SnackBar(content: Text('エラー: $e')));
      }
    }
  }

  Widget _buildAddressRow(String? address) {
    final trimmed = (address ?? '').trim();
    return Padding(
      padding: const EdgeInsets.only(bottom: 20),
      child: Row(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Container(
            padding: const EdgeInsets.all(8),
            decoration: BoxDecoration(
              color: AppColors.subtleFill,
              borderRadius: BorderRadius.circular(8),
            ),
            child: const Icon(
              Icons.place_outlined,
              size: 20,
              color: AppColors.textSecondary,
            ),
          ),
          const SizedBox(width: 16),
          Expanded(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                const Text(
                  '住所',
                  style: TextStyle(
                    fontSize: 12,
                    color: AppColors.textSecondary,
                    fontWeight: FontWeight.w500,
                  ),
                ),
                const SizedBox(height: 4),
                Text(
                  trimmed.isEmpty ? '-' : trimmed,
                  style: const TextStyle(
                    fontSize: 16,
                    color: AppColors.textPrimary,
                    fontWeight: FontWeight.w600,
                  ),
                ),
              ],
            ),
          ),
          if (trimmed.isNotEmpty)
            SizedBox(
              width: 28,
              height: 28,
              child: IconButton(
                icon: const Icon(Icons.location_on),
                iconSize: 18,
                padding: EdgeInsets.zero,
                splashRadius: 16,
                visualDensity: VisualDensity.compact,
                color: AppColors.brandOrange,
                tooltip: '地図アプリで開く',
                onPressed: () => _openMapForAddress(context, trimmed),
              ),
            ),
        ],
      ),
    );
  }

  Future<void> _launchVenueUrl(BuildContext context, String url) async {
    final raw = url.trim();
    if (raw.isEmpty) return;

    final uri = Uri.parse(raw.startsWith('http') ? raw : 'https://$raw');
    try {
      if (await canLaunchUrl(uri)) {
        await launchUrl(uri, mode: LaunchMode.externalApplication);
      } else {
        if (!context.mounted) return;
        ScaffoldMessenger.of(
          context,
        ).showSnackBar(const SnackBar(content: Text('リンクを開けませんでした')));
      }
    } catch (_) {
      if (!context.mounted) return;
      ScaffoldMessenger.of(
        context,
      ).showSnackBar(const SnackBar(content: Text('リンクを開けませんでした')));
    }
  }

  Future<void> _reloadVenue() async {
    final snap = await FirebaseFirestore.instance
        .collection('venues')
        .doc(widget.docId)
        .get();
    if (!mounted || !snap.exists) return;
    setState(() {
      _currentData = snap.data() ?? <String, dynamic>{};
    });
  }

  Future<void> _deleteVenue(BuildContext context) async {
    final confirm = await showDialog<bool>(
      context: context,
      builder: (ctx) => AlertDialog(
        backgroundColor: AppColors.surface,
        surfaceTintColor: Colors.transparent,
        title: const Text('会場の削除'),
        content: const Text('この会場情報を削除しますか？'),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(ctx, false),
            child: const Text('キャンセル'),
          ),
          TextButton(
            onPressed: () {
              HapticFeedback.mediumImpact();
              Navigator.pop(ctx, true);
            },
            child: const Text('削除', style: TextStyle(color: AppColors.danger)),
          ),
        ],
      ),
    );
    if (confirm != true || !context.mounted) return;

    final messenger = ScaffoldMessenger.of(context);
    final restoreData = Map<String, dynamic>.from(_currentData);
    final docId = widget.docId;

    await FirebaseFirestore.instance.collection('venues').doc(docId).delete();
    _invalidateSearchQueryCache(namespace: 'venues');
    if (context.mounted) Navigator.pop(context);

    messenger.showSnackBar(
      SnackBar(
        content: const Text('会場を削除しました'),
        action: SnackBarAction(
          label: '元に戻す',
          onPressed: () async {
            await FirebaseFirestore.instance
                .collection('venues')
                .doc(docId)
                .set(restoreData);
            _invalidateSearchQueryCache(namespace: 'venues');
            messenger.showSnackBar(const SnackBar(content: Text('会場を元に戻しました')));
          },
        ),
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    final data = _currentData;
    final attentionItems = _extractVenueAttentionItems(data);
    final extraChargeNote = _extractVenueExtraChargeNote(data);
    final venueImageUrls = ((data['imageUrls'] as List?) ?? const [])
        .map((url) => url.toString())
        .where((url) => url.isNotEmpty)
        .toList(growable: false);
    return DraggableScrollableSheet(
      initialChildSize: 0.7,
      minChildSize: 0.5,
      maxChildSize: 0.95,
      expand: false,
      builder: (_, controller) => Container(
        padding: const EdgeInsets.symmetric(horizontal: 24),
        child: Column(
          children: [
            Container(
              margin: const EdgeInsets.symmetric(vertical: 12),
              width: 40,
              height: 4,
              decoration: BoxDecoration(
                color: AppColors.dividerGrey,
                borderRadius: BorderRadius.circular(2),
              ),
            ),
            Expanded(
              child: SelectionArea(
                child: ListView(
                  controller: controller,
                  children: [
                    Row(
                      mainAxisAlignment: MainAxisAlignment.spaceBetween,
                      children: [
                        Expanded(
                          child: Text(
                            data['name'] ?? '',
                            style: const TextStyle(
                              fontSize: 24,
                              fontWeight: FontWeight.bold,
                            ),
                          ),
                        ),
                        Row(
                          children: [
                            IconButton(
                              icon: const Icon(Icons.edit_outlined),
                              onPressed: () async {
                                final updated = await Navigator.push<bool>(
                                  context,
                                  MaterialPageRoute(
                                    builder: (_) => AddVenueScreen(
                                      docId: widget.docId,
                                      initialData: data,
                                    ),
                                  ),
                                );
                                if (updated != false) {
                                  await _reloadVenue();
                                }
                              },
                            ),
                            IconButton(
                              icon: const Icon(
                                Icons.delete_outline,
                                color: AppColors.danger,
                              ),
                              onPressed: () => _deleteVenue(context),
                            ),
                          ],
                        ),
                      ],
                    ),
                    Text(
                      data['shopAndRoom'] ?? '',
                      style: TextStyle(fontSize: 16, color: Colors.grey[600]),
                    ),
                    const SizedBox(height: 32),
                    _buildAddressRow(data['address']),
                    _detailRow(Icons.grid_view, 'エリア', data['block']),
                    _detailRow(Icons.category, 'カテゴリ', data['category']),
                    _detailRow(Icons.power, '電源仕様', data['power']),
                    _detailRow(
                      Icons.door_front_door,
                      '搬入口・動線',
                      data['loadingPort'],
                    ),
                    _detailRow(Icons.local_parking, '駐車場', data['parking']),
                    _detailRow(Icons.groups, 'キャパシティ', data['capacity']),
                    if ((data['url'] ?? '').toString().trim().isNotEmpty)
                      Padding(
                        padding: const EdgeInsets.only(bottom: 20),
                        child: InkWell(
                          onTap: () => _launchVenueUrl(context, data['url']),
                          child: _detailRow(
                            Icons.link,
                            'URLリンク (タップで開く)',
                            data['url'],
                          ),
                        ),
                      ),
                    _detailRow(
                      Icons.warning_amber,
                      '要注意項目',
                      attentionItems.isEmpty
                          ? null
                          : attentionItems.join(' / '),
                    ),
                    _detailRow(
                      Icons.currency_yen_rounded,
                      '追加料金発生',
                      extraChargeNote.isEmpty ? null : extraChargeNote,
                    ),
                    const Divider(height: 32, color: AppColors.dividerGrey),
                    const Text(
                      '写真',
                      style: TextStyle(
                        fontWeight: FontWeight.bold,
                        fontSize: 14,
                        color: Colors.grey,
                      ),
                    ),
                    const SizedBox(height: 12),
                    if (venueImageUrls.isEmpty)
                      const Text('なし')
                    else
                      GridView.builder(
                        shrinkWrap: true,
                        physics: const NeverScrollableScrollPhysics(),
                        clipBehavior: Clip.hardEdge,
                        gridDelegate:
                            const SliverGridDelegateWithFixedCrossAxisCount(
                              crossAxisCount: 2,
                              crossAxisSpacing: 10,
                              mainAxisSpacing: 10,
                              childAspectRatio: 1,
                            ),
                        itemCount: venueImageUrls.length,
                        itemBuilder: (context, i) => GestureDetector(
                          onTap: () => _showVenuePhotoViewer(venueImageUrls, i),
                          child: AspectRatio(
                            aspectRatio: 1,
                            child: ClipRRect(
                              borderRadius: BorderRadius.circular(8),
                              child: SizedBox.expand(
                                child: Image.network(
                                  venueImageUrls[i],
                                  fit: BoxFit.cover,
                                  cacheWidth: 640,
                                  cacheHeight: 640,
                                  filterQuality: FilterQuality.medium,
                                  errorBuilder: (context, error, stack) =>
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
                        ),
                      ),
                    const SizedBox(height: 20),
                    const Text(
                      'この会場の予約履歴',
                      style: TextStyle(
                        fontWeight: FontWeight.bold,
                        fontSize: 14,
                        color: Colors.grey,
                      ),
                    ),
                    const SizedBox(height: 8),
                    StreamBuilder<QuerySnapshot>(
                      stream: FirebaseFirestore.instance
                          .collection('bookings')
                          .where('venueId', isEqualTo: widget.docId)
                          .snapshots(),
                      builder: (context, snap) {
                        if (snap.hasError) {
                          return SizedBox(
                            height: 120,
                            child: Center(
                              child: Column(
                                mainAxisSize: MainAxisSize.min,
                                children: [
                                  Text(
                                    '履歴の取得に失敗しました',
                                    style: TextStyle(
                                      color: Colors.grey[600],
                                      fontSize: 13,
                                    ),
                                  ),
                                  TextButton.icon(
                                    onPressed: () => setState(() {}),
                                    icon: const Icon(Icons.refresh, size: 16),
                                    label: const Text('再試行'),
                                  ),
                                ],
                              ),
                            ),
                          );
                        }
                        if (snap.connectionState == ConnectionState.waiting) {
                          return const SizedBox(
                            height: 120,
                            child: LoadingView(),
                          );
                        }
                        var docs = snap.data?.docs ?? [];
                        docs.sort((a, b) {
                          final aDate =
                              (a.data() as Map)['bookingDate']?.toString() ??
                              '';
                          final bDate =
                              (b.data() as Map)['bookingDate']?.toString() ??
                              '';
                          return bDate.compareTo(aDate);
                        });
                        if (docs.isEmpty) {
                          return const SizedBox(
                            height: 120,
                            child: EmptyStateView(
                              icon: Icons.history,
                              message: '履歴がありません',
                            ),
                          );
                        }
                        return ListView.separated(
                          shrinkWrap: true,
                          physics: const NeverScrollableScrollPhysics(),
                          itemCount: docs.length,
                          padding: EdgeInsets.zero,
                          separatorBuilder: (_, _) => const SizedBox(height: 8),
                          itemBuilder: (context, i) {
                            final b = docs[i].data() as Map<String, dynamic>;
                            final List urls = b['imageUrls'] ?? [];
                            final thumbnailUrl = (b['thumbnailUrl'] ?? '')
                                .toString();
                            final displayThumbnailUrl = thumbnailUrl.isNotEmpty
                                ? thumbnailUrl
                                : (urls.isNotEmpty ? urls[0].toString() : null);
                            final bookingTags = _extractBookingTagsFromData(b);
                            return InkWell(
                              onTap: () {
                                showAppBottomSheet(
                                  context: context,
                                  builder: (_) => BookingDetailSheet(
                                    data: b,
                                    docId: docs[i].id,
                                  ),
                                );
                              },
                              child: ListTile(
                                contentPadding: EdgeInsets.zero,
                                leading: displayThumbnailUrl != null
                                    ? ClipRRect(
                                        borderRadius: BorderRadius.circular(6),
                                        child: Image.network(
                                          displayThumbnailUrl,
                                          width: 50,
                                          height: 50,
                                          fit: BoxFit.cover,
                                          cacheWidth: 120,
                                          cacheHeight: 120,
                                          filterQuality: FilterQuality.medium,
                                          errorBuilder:
                                              (
                                                context,
                                                error,
                                                stack,
                                              ) => Container(
                                                width: 50,
                                                height: 50,
                                                decoration: BoxDecoration(
                                                  color: AppColors.subtleFill,
                                                  borderRadius:
                                                      BorderRadius.circular(6),
                                                ),
                                                child: const Icon(
                                                  Icons.image_outlined,
                                                  color: Colors.grey,
                                                ),
                                              ),
                                        ),
                                      )
                                    : Container(
                                        width: 50,
                                        height: 50,
                                        decoration: BoxDecoration(
                                          color: AppColors.subtleFill,
                                          borderRadius: BorderRadius.circular(
                                            6,
                                          ),
                                        ),
                                        child: const Icon(
                                          Icons.image_outlined,
                                          color: Colors.grey,
                                        ),
                                      ),
                                title: Row(
                                  children: [
                                    Expanded(
                                      child: Text(
                                        b['customerName'] ?? '',
                                        style: const TextStyle(
                                          fontWeight: FontWeight.bold,
                                        ),
                                        overflow: TextOverflow.ellipsis,
                                      ),
                                    ),
                                    if (bookingTags.isNotEmpty) ...[
                                      const SizedBox(width: 8),
                                      Wrap(
                                        spacing: 4,
                                        runSpacing: 4,
                                        children: bookingTags
                                            .map(_buildBookingTagChip)
                                            .toList(growable: false),
                                      ),
                                    ],
                                  ],
                                ),
                                subtitle: Text(b['bookingDate'] ?? '-'),
                              ),
                            );
                          },
                        );
                      },
                    ),
                    const Divider(height: 40, color: AppColors.dividerGrey),
                    const Text(
                      '備考',
                      style: TextStyle(
                        fontWeight: FontWeight.bold,
                        fontSize: 14,
                        color: Colors.grey,
                      ),
                    ),
                    const SizedBox(height: 12),
                    Text(
                      data['remarks'] ?? 'なし',
                      style: const TextStyle(fontSize: 16, height: 1.6),
                    ),
                    const SizedBox(height: 40),
                  ],
                ),
              ),
            ),
          ],
        ),
      ),
    );
  }
}

class _VenuePhotoViewer extends StatefulWidget {
  final List<String> urls;
  final int initialIndex;

  const _VenuePhotoViewer({required this.urls, required this.initialIndex});

  @override
  State<_VenuePhotoViewer> createState() => _VenuePhotoViewerState();
}

class _VenuePhotoViewerState extends State<_VenuePhotoViewer> {
  late final PageController _pageController = PageController(
    initialPage: widget.initialIndex,
  );
  late int _currentIndex = widget.initialIndex;

  @override
  void dispose() {
    _pageController.dispose();
    super.dispose();
  }

  void _goToPage(int index) {
    _pageController.animateToPage(
      index,
      duration: const Duration(milliseconds: 250),
      curve: Curves.easeOut,
    );
  }

  @override
  Widget build(BuildContext context) {
    return Scaffold(
      backgroundColor: Colors.black,
      body: SafeArea(
        child: Stack(
          children: [
            PageView.builder(
              controller: _pageController,
              itemCount: widget.urls.length,
              onPageChanged: (index) => setState(() => _currentIndex = index),
              itemBuilder: (context, index) => InteractiveViewer(
                clipBehavior: Clip.hardEdge,
                child: Center(
                  child: Image.network(widget.urls[index], fit: BoxFit.contain),
                ),
              ),
            ),
            Positioned(
              top: 8,
              left: 8,
              child: IconButton(
                onPressed: () => Navigator.of(context).pop(),
                icon: const Icon(Icons.close, color: Colors.white),
              ),
            ),
            if (widget.urls.length > 1)
              Positioned(
                left: 0,
                right: 0,
                bottom: 24,
                child: Center(
                  child: Container(
                    padding: const EdgeInsets.symmetric(
                      horizontal: 12,
                      vertical: 6,
                    ),
                    decoration: BoxDecoration(
                      color: Colors.black54,
                      borderRadius: BorderRadius.circular(999),
                    ),
                    child: Text(
                      '${_currentIndex + 1} / ${widget.urls.length}',
                      style: const TextStyle(color: Colors.white),
                    ),
                  ),
                ),
              ),
            if (widget.urls.length > 1 && _currentIndex > 0)
              Positioned(
                left: 4,
                top: 0,
                bottom: 0,
                child: Center(
                  child: IconButton(
                    onPressed: () => _goToPage(_currentIndex - 1),
                    icon: const Icon(Icons.chevron_left, color: Colors.white),
                    iconSize: 36,
                    style: IconButton.styleFrom(
                      backgroundColor: Colors.black38,
                    ),
                  ),
                ),
              ),
            if (widget.urls.length > 1 &&
                _currentIndex < widget.urls.length - 1)
              Positioned(
                right: 4,
                top: 0,
                bottom: 0,
                child: Center(
                  child: IconButton(
                    onPressed: () => _goToPage(_currentIndex + 1),
                    icon: const Icon(Icons.chevron_right, color: Colors.white),
                    iconSize: 36,
                    style: IconButton.styleFrom(
                      backgroundColor: Colors.black38,
                    ),
                  ),
                ),
              ),
          ],
        ),
      ),
    );
  }
}
