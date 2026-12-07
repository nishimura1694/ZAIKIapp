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
}
