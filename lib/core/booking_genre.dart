/// 案件ジャンル（利用データ集計用）。
///
/// Firestore の bookings ドキュメントには `genre` フィールドに [label] を保存する。
/// 並び順は入力画面での表示順。
class BookingGenre {
  final String label;
  final String example;

  const BookingGenre(this.label, this.example);
}

const List<BookingGenre> bookingGenres = [
  BookingGenre('結婚式', ''),
  BookingGenre('企業(社内イベント)', '積水夏祭り'),
  BookingGenre('企業(社外イベント)', 'メンズ館/大栄環境'),
  BookingGenre('学生', '学祭'),
  BookingGenre('社会人サークル', 'るーふぇす'),
  BookingGenre('制作会社', '清水温泉/シンクファンズ'),
  BookingGenre('その他', 'Uma/お祭り'),
];

/// 保存値を既知のジャンル名に揃える。未設定・不明な値は null。
String? normalizeBookingGenre(Object? raw) {
  if (raw == null) return null;
  final value = raw.toString().trim();
  if (value.isEmpty) return null;
  for (final genre in bookingGenres) {
    if (genre.label == value) return genre.label;
  }
  return null;
}

/// ジャンル別の件数。[counts] は [bookingGenres] の順で並ぶ。
class BookingGenreSummary {
  final List<({String label, int count})> counts;
  final int unsetCount;

  const BookingGenreSummary({required this.counts, required this.unsetCount});

  /// ジャンルが設定済みの件数。
  int get assignedCount => counts.fold(0, (sum, c) => sum + c.count);

  int get totalCount => assignedCount + unsetCount;
}

/// 各案件の `genre` の値からジャンル別件数を数える。
/// 未設定・不明な値は [BookingGenreSummary.unsetCount] に入る。
BookingGenreSummary summarizeBookingGenres(Iterable<Object?> rawGenres) {
  final counts = {for (final g in bookingGenres) g.label: 0};
  var unset = 0;
  for (final raw in rawGenres) {
    final genre = normalizeBookingGenre(raw);
    if (genre == null) {
      unset++;
    } else {
      counts[genre] = counts[genre]! + 1;
    }
  }
  return BookingGenreSummary(
    counts: [
      for (final g in bookingGenres) (label: g.label, count: counts[g.label]!),
    ],
    unsetCount: unset,
  );
}
