import 'package:flutter_test/flutter_test.dart';
import 'package:zaiki_app/core/booking_genre.dart';

void main() {
  group('normalizeBookingGenre', () {
    test('既知のジャンル名はそのまま返す', () {
      for (final genre in bookingGenres) {
        expect(normalizeBookingGenre(genre.label), genre.label);
      }
    });

    test('前後の空白は無視する', () {
      expect(normalizeBookingGenre(' 学生 '), '学生');
    });

    test('未設定・不明な値は null', () {
      expect(normalizeBookingGenre(null), isNull);
      expect(normalizeBookingGenre(''), isNull);
      expect(normalizeBookingGenre('不明なジャンル'), isNull);
    });
  });

  group('summarizeBookingGenres', () {
    test('ジャンルごとに数え、未設定・不明はまとめる', () {
      final summary = summarizeBookingGenres([
        '学生',
        '結婚式',
        '学生',
        null,
        '',
        '不明なジャンル',
      ]);
      expect(summary.counts.map((c) => c.label).toList(), [
        for (final g in bookingGenres) g.label,
      ]);
      final byLabel = {for (final c in summary.counts) c.label: c.count};
      expect(byLabel['学生'], 2);
      expect(byLabel['結婚式'], 1);
      expect(byLabel['その他'], 0);
      expect(summary.unsetCount, 3);
      expect(summary.assignedCount, 3);
      expect(summary.totalCount, 6);
    });

    test('案件がなければすべて0件', () {
      final summary = summarizeBookingGenres(const []);
      expect(summary.totalCount, 0);
      expect(summary.counts.every((c) => c.count == 0), isTrue);
    });
  });
}
