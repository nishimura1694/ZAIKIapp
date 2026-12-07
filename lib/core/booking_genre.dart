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
