/// シフト表（Googleスプレッドシート公開CSV）の1日分の行から、ZAIKIの
/// 1日のスケジュール（スタッフの出勤時間・案件や予約の時刻）を組み上げる。
///
/// 画面に依存しない純粋なロジックだけを置き、単体テストできるようにしている。
library;

/// シフト表のZAIKI側の列（0始まりのインデックス）。
class ZaikiShiftColumns {
  ZaikiShiftColumns._();

  /// トラポ予約（搬入・搬出など）。
  static const int transport = 10; // K
  /// 店頭予約・業務（引取・返却など）。
  static const int store = 11; // L
  /// Desk（事務・営業）。
  static const int desk = 13; // N
  /// Field（現場・準備・片付け）。出勤時刻が書かれることが多い。
  static const int field = 14; // O
  /// 出勤（シフト作成用）。
  static const int attendance = 16; // Q
  /// 予定（× で不可時間帯を書く）。
  static const int unavailable = 18; // S
  /// 休み。
  static const int off = 19; // T
}

/// 0:00 からの経過分で表した時間帯。翌日にまたがる時刻は 24:00 以降の値になる。
class TimeSpan {
  final int? start;
  final int? end;

  const TimeSpan({this.start, this.end});

  bool get hasStart => start != null;
  bool get hasEnd => end != null;
  bool get isEmpty => start == null && end == null;

  /// 並べ替え用の代表時刻。
  int? get sortKey => start ?? end;

  @override
  bool operator ==(Object other) =>
      other is TimeSpan && other.start == start && other.end == end;

  @override
  int get hashCode => Object.hash(start, end);

  @override
  String toString() =>
      '${start == null ? '' : formatMinutes(start!)}-'
      '${end == null ? '' : formatMinutes(end!)}';
}

/// 分を `9:30` の形式に整形する。
String formatMinutes(int minutes) {
  final h = minutes ~/ 60;
  final m = minutes % 60;
  return '$h:${m.toString().padLeft(2, '0')}';
}

enum ScheduleJobSource {
  /// K列：トラポ予約（トラ・オペ・車上など）。
  transport,

  /// L列：店頭予約・業務。
  store,
}

/// 案件の中の、時刻つきの1項目（搬入・搬出・引取・返却など）。
class ScheduleMilestone {
  /// 「搬入」「返却」など。ラベルが読み取れないときは空文字。
  final String label;
  final TimeSpan time;

  /// 元の行のテキスト。
  final String line;

  const ScheduleMilestone({
    required this.label,
    required this.time,
    required this.line,
  });
}

/// K列・L列の、空行で区切られた1ブロック（1案件・1予約）。
class ScheduleJob {
  final ScheduleJobSource source;
  final String title;

  /// タイトル行以外の行。
  final List<String> details;

  /// KY案件のように `----見出し----` で囲まれた区分。
  final String? section;

  final List<ScheduleMilestone> milestones;

  /// 本文に名前が出てくるスタッフ。
  final List<String> staff;

  /// 本文に出てくる車（レジアス・ハイエース・レンタ①など）。
  final List<String> vehicles;

  /// 車ごとの、その車が書かれていた項目のラベル（「搬入」「バラシ」など）。
  ///
  /// 「搬出14:00 ﾚﾝﾀ①」のように項目の行に書かれていればその項目、
  /// 「バラシ18:00」の次の行のように項目の下に書かれていれば直前の項目になる。
  /// 最初の項目より前（タイトルや人数の行）に書かれていれば空文字で、案件全体を表す。
  final Map<String, Set<String>> vehicleLabels;

  final bool isTentative;
  final bool isCancelled;

  /// 先頭の絵文字から読み取った進捗（機材リスト完成・準備済など）。
  final List<String> progress;

  const ScheduleJob({
    required this.source,
    required this.title,
    required this.details,
    required this.milestones,
    required this.staff,
    this.vehicles = const [],
    this.vehicleLabels = const {},
    this.section,
    this.isTentative = false,
    this.isCancelled = false,
    this.progress = const [],
  });

  /// 時刻つきの項目から求めた、案件全体の時間帯。
  ///
  /// 時刻が1つしかないときは、その時刻だけの点になる（start == end）。
  TimeSpan? get span {
    final points = <int>[];
    for (final m in milestones) {
      if (m.time.start != null) points.add(m.time.start!);
      if (m.time.end != null) points.add(m.time.end!);
    }
    if (points.isEmpty) return null;
    points.sort();
    return TimeSpan(start: points.first, end: points.last);
  }

  bool get hasTime => milestones.isNotEmpty;
}

/// 1人のスタッフのその日の出勤情報。
class StaffShift {
  final String name;

  /// 出勤時間。書かれていなければ start/end が null。
  final TimeSpan time;

  /// 「Field」「Desk」など、名前が書かれていた欄。
  final List<String> roles;

  /// 「夕方」「早め」など、時刻以外の補足。
  final List<String> notes;

  /// 予定欄に × で書かれた、出られない時間帯。
  final List<TimeSpan> unavailable;

  const StaffShift({
    required this.name,
    required this.time,
    required this.roles,
    required this.notes,
    required this.unavailable,
  });
}

class DaySchedule {
  final DateTime date;
  final List<StaffShift> staff;

  /// 休み・終日 × のスタッフ。
  final List<String> offStaff;

  final List<ScheduleJob> jobs;

  const DaySchedule({
    required this.date,
    required this.staff,
    required this.offStaff,
    required this.jobs,
  });

  bool get isEmpty => staff.isEmpty && jobs.isEmpty && offStaff.isEmpty;
}

/// 時系列リストの1行。
class TimelineEntry {
  final int minutes;
  final String label;
  final String title;
  final List<String> staff;
  final ScheduleJob? job;
  final TimelineEntryKind kind;

  const TimelineEntry({
    required this.minutes,
    required this.label,
    required this.title,
    required this.kind,
    this.staff = const [],
    this.job,
  });
}

enum TimelineEntryKind {
  shiftStart,
  shiftEnd,
  unavailable,
  job,

  /// 現場への移動（出発）。画面側で移動時間が分かったときに足す。
  travel,

  /// 現場から倉庫へ戻る移動。同じ時刻の案件の後に並べる。
  travelReturn,
}

const Map<TimelineEntryKind, int> _timelineKindOrder = {
  TimelineEntryKind.shiftStart: 0,
  TimelineEntryKind.travel: 1,
  TimelineEntryKind.job: 2,
  TimelineEntryKind.travelReturn: 3,
  TimelineEntryKind.unavailable: 4,
  TimelineEntryKind.shiftEnd: 5,
};

/// 時系列リストの並び順（時刻順。同じ時刻なら出勤→移動→案件→帰庫→不可→退勤）。
int compareTimelineEntries(TimelineEntry a, TimelineEntry b) {
  final byMinute = a.minutes.compareTo(b.minutes);
  if (byMinute != 0) return byMinute;
  return _timelineKindOrder[a.kind]!.compareTo(_timelineKindOrder[b.kind]!);
}

// ---------------------------------------------------------------------------
// 解析
// ---------------------------------------------------------------------------

final RegExp _rowDatePattern = RegExp(
  r'(\d{4})\s*年\s*(\d{1,2})\s*月\s*(\d{1,2})\s*日',
);
final RegExp _slashDatePattern = RegExp(r'^(\d{4})[/-](\d{1,2})[/-](\d{1,2})');

/// シフト表の1行目（A列）から日付を読み取る。
DateTime? parseShiftRowDate(String cell) {
  final text = cell.trim();
  final match =
      _rowDatePattern.firstMatch(text) ?? _slashDatePattern.firstMatch(text);
  if (match == null) return null;
  final y = int.parse(match.group(1)!);
  final m = int.parse(match.group(2)!);
  final d = int.parse(match.group(3)!);
  if (m < 1 || m > 12 || d < 1 || d > 31) return null;
  return DateTime(y, m, d);
}

/// CSV全体から、A列の日付ごとの行を取り出す。
Map<DateTime, List<String>> indexShiftRowsByDate(List<List<String>> records) {
  final result = <DateTime, List<String>>{};
  for (final row in records) {
    if (row.isEmpty) continue;
    final date = parseShiftRowDate(row.first);
    if (date == null) continue;
    result.putIfAbsent(date, () => row);
  }
  return result;
}

/// 全角数字・記号を半角にそろえ、範囲記号を `-`、不可記号を `×` にする。
String normalizeScheduleText(String input) {
  final buffer = StringBuffer();
  for (final rune in input.runes) {
    if (rune == 0xFF58) {
      buffer.write('×'); // ｘ（全角英字の変換より先に、不可の印として扱う）
      continue;
    }
    if (rune >= 0xFF10 && rune <= 0xFF19) {
      buffer.writeCharCode(rune - 0xFF10 + 0x30); // ０-９
      continue;
    }
    if (rune >= 0xFF21 && rune <= 0xFF3A) {
      buffer.writeCharCode(rune - 0xFF21 + 0x41); // Ａ-Ｚ
      continue;
    }
    if (rune >= 0xFF41 && rune <= 0xFF5A) {
      buffer.writeCharCode(rune - 0xFF41 + 0x61); // ａ-ｚ
      continue;
    }
    switch (rune) {
      case 0xFF1A: // ：
        buffer.write(':');
      case 0xFF0E: // ．
        buffer.write('.');
      case 0x3000: // 全角スペース
        buffer.write(' ');
      case 0xFF5E: // ～
      case 0x301C: // 〜
      case 0x007E: // ~
      case 0xFF0D: // －
      case 0x2212: // −
      case 0x2010: // ‐
      case 0x2013: // –
      case 0x2014: // —
      case 0x2015: // ―
        buffer.write('-');
      case 0x2715: // ✕
      case 0x2716: // ✖
        buffer.write('×');
      case 0xFE0E:
      case 0xFE0F:
        break; // 異体字セレクタは捨てる
      default:
        buffer.writeCharCode(rune);
    }
  }
  return buffer.toString();
}

const String _hourToken = r'\d{1,2}(?:\.\d)?';
const String _clockToken = r'\d{1,2}:\d{2}';

final RegExp _clockRange = RegExp(
  '($_clockToken)(?:\\s*-\\s*($_clockToken|\\d{1,2}(?![\\d:]))?)?',
);
final RegExp _kanjiHour = RegExp(r'(\d{1,2})時(半)?');
final RegExp _hourRange = RegExp(
  '(?<![\\d.:])($_hourToken)?\\s*-\\s*($_hourToken)?(?![\\d.:P人pＰ])',
);
final RegExp _bareHour = RegExp('(?<![\\d.:])($_hourToken)(?![\\d.:P人p])');

int? _tokenToMinutes(String? token) {
  if (token == null || token.isEmpty) return null;
  if (token.contains(':')) {
    final parts = token.split(':');
    final h = int.parse(parts[0]);
    final m = int.parse(parts[1]);
    if (h > 30 || m > 59) return null;
    return h * 60 + m;
  }
  final value = double.tryParse(token);
  if (value == null || value > 30) return null;
  return (value * 60).round();
}

/// テキストから最初の時刻・時間帯を探す。
///
/// `9:00` `18:30-19:00` `19時ごろ` は常に読み取る。`10-` `13-14` `-13` のような
/// 時（hour）だけの表記は、人数表記（`1-2P`）などと紛らわしいので
/// [allowHourOnly] が true のときだけ読み取る。
TimeSpan? findTimeSpan(String text, {bool allowHourOnly = false}) {
  final normalized = normalizeScheduleText(text);

  final clock = _clockRange.firstMatch(normalized);
  if (clock != null) {
    final start = _tokenToMinutes(clock.group(1));
    final end = _tokenToMinutes(clock.group(2));
    if (start != null) {
      final hasDash = clock.group(0)!.contains('-');
      if (!hasDash) {
        // `-18:00` のように開始なしで終わりだけのケース。
        final before = normalized.substring(0, clock.start).trimRight();
        if (before.endsWith('-') &&
            !RegExp(
              r'\d$',
            ).hasMatch(before.substring(0, before.length - 1).trimRight())) {
          return TimeSpan(end: start);
        }
      }
      return TimeSpan(start: start, end: end);
    }
  }

  final kanji = _kanjiHour.firstMatch(normalized);
  if (kanji != null) {
    final h = int.parse(kanji.group(1)!);
    if (h <= 30) {
      return TimeSpan(start: h * 60 + (kanji.group(2) != null ? 30 : 0));
    }
  }

  if (!allowHourOnly) return null;

  for (final match in _hourRange.allMatches(normalized)) {
    final start = _tokenToMinutes(match.group(1));
    final end = _tokenToMinutes(match.group(2));
    if (start == null && end == null) continue;
    return TimeSpan(start: start, end: end);
  }
  return null;
}

const List<String> _milestoneLabels = [
  '搬入',
  '搬出',
  '入り',
  'バラシ',
  '引取り',
  '引取',
  '引き取り',
  '引渡し',
  '引き渡し',
  '返却',
  'TR',
];

String _canonicalLabel(String label) {
  switch (label) {
    case '引取り':
    case '引き取り':
      return '引取';
    case '引き渡し':
      return '引渡し';
    default:
      return label;
  }
}

String? _findLabel(String line) {
  String? best;
  var bestIndex = -1;
  for (final label in _milestoneLabels) {
    final index = line.indexOf(label);
    if (index < 0) continue;
    if (bestIndex < 0 ||
        index < bestIndex ||
        (index == bestIndex && label.length > best!.length)) {
      best = label;
      bestIndex = index;
    }
  }
  return best == null ? null : _canonicalLabel(best);
}

bool _isLabelOnlyLine(String line) {
  final trimmed = line.trim();
  return _milestoneLabels.contains(trimmed);
}

final RegExp _startsWithTime = RegExp(r'^\s*(?:\d{1,2}(?:[:.]\d{1,2})?)?\s*-');

const Map<String, String> _progressIcons = {
  '📝': '機材リスト完成',
  '✅': '準備済',
  '🚙': '積込済',
  '🕒': '時間確認済',
};

final RegExp _dashOnlyLine = RegExp(r'^[-ー─━=＝\s]+$');
final RegExp _dashWrappedLine = RegExp(r'^-{3,}\s*(.+?)\s*-{3,}$');

/// K列・L列のセルを、空行区切りのブロックごとに案件として解析する。
List<ScheduleJob> parseJobsCell(
  String cell,
  ScheduleJobSource source, {
  Iterable<String> knownStaff = const [],
}) {
  final jobs = <ScheduleJob>[];
  final lines = cell
      .replaceAll('\r\n', '\n')
      .replaceAll('\r', '\n')
      .split('\n');

  String? section;
  String? carriedLabel;
  var block = <String>[];

  void flush() {
    if (block.isEmpty) return;
    final normalizedFirst = normalizeScheduleText(block.first).trim();
    // 「【店頭】」のような見出しだけのブロックは、以降のブロックの区分にする。
    if (block.length == 1 && _sectionHeader.hasMatch(normalizedFirst)) {
      section = normalizedFirst.replaceAll(RegExp(r'[【】]'), '');
      carriedLabel = null;
      block = <String>[];
      return;
    }
    // 「引取り」「返却」がブロック先頭（見出しの直後を含む）の小見出しなら、
    // 続くブロックにも引き継ぐ。
    for (final line in block.take(2)) {
      final normalized = normalizeScheduleText(line).trim();
      if (_isLabelOnlyLine(normalized)) {
        carriedLabel = _canonicalLabel(normalized);
        break;
      }
    }
    jobs.add(_parseJobBlock(block, source, section, knownStaff, carriedLabel));
    block = <String>[];
  }

  for (final rawLine in lines) {
    final line = rawLine.trim();
    final normalizedLine = normalizeScheduleText(line);
    if (line.isEmpty) {
      flush();
      continue;
    }
    if (_dashOnlyLine.hasMatch(normalizedLine)) {
      flush();
      section = null;
      carriedLabel = null;
      continue;
    }
    final wrapped = _dashWrappedLine.firstMatch(normalizedLine);
    if (wrapped != null) {
      flush();
      section = wrapped.group(1);
      carriedLabel = null;
      continue;
    }
    block.add(line);
  }
  flush();
  return jobs;
}

final RegExp _sectionHeader = RegExp(r'^(?:【[^】]{1,6}】|(?:倉庫)?店頭)$');
final RegExp _clockInText = RegExp(
  r'\d{1,2}:\d{2}(?:\s*-\s*\d{1,2}(?::\d{2})?)?\S*',
);
final RegExp _kanjiHourInText = RegExp(r'\d{1,2}時\S*');

ScheduleJob _parseJobBlock(
  List<String> lines,
  ScheduleJobSource source,
  String? section,
  Iterable<String> knownStaff,
  String? initialLabel,
) {
  final progress = <String>[];
  var title = lines.first;
  // 先頭の進捗絵文字を取り除く。
  var changed = true;
  while (changed) {
    changed = false;
    title = title.trimLeft();
    for (final entry in _progressIcons.entries) {
      if (title.startsWith(entry.key)) {
        title = title.substring(entry.key.length);
        title = title.replaceFirst(RegExp('^[︎️]'), '');
        if (!progress.contains(entry.value)) progress.add(entry.value);
        changed = true;
      }
    }
  }
  title = title.trim();
  final details = lines.skip(1).toList(growable: false);

  if (_isLabelOnlyLine(normalizeScheduleText(title)) && details.isNotEmpty) {
    // 「引取り」の小見出しから始まるブロックは、次の行（お客様名）をタイトルにする。
    title = details.first.trim();
  } else {
    // 「倉庫店頭」「ﾚﾝﾀ①②」のような短い見出しだけの行は、
    // 次の行（お客様名など）と合わせてタイトルにする。
    final bareTitle = title.replaceAll(RegExp(r'[【】\[\]\s]'), '');
    if (details.isNotEmpty && bareTitle.length <= 5) {
      final next = details.firstWhere(
        (line) => !_isLabelOnlyLine(normalizeScheduleText(line)),
        orElse: () => '',
      );
      final nextName = normalizeScheduleText(
        next,
      ).replaceAll(_clockInText, '').replaceAll(_kanjiHourInText, '').trim();
      final nextIsOnlyTime = findTimeSpan(next) != null && nextName.isEmpty;
      if (nextName.isNotEmpty &&
          !nextIsOnlyTime &&
          _findLabel(normalizeScheduleText(next)) == null) {
        title = '$title $nextName';
      }
    }
  }
  // 「あだちさま20:00」のようにタイトルに時刻が入っていれば取り除く。
  final strippedTitle = normalizeScheduleText(
    title,
  ).replaceAll(_clockInText, '').trim();
  if (strippedTitle.isNotEmpty &&
      strippedTitle != normalizeScheduleText(title)) {
    title = strippedTitle;
  }

  final milestones = <ScheduleMilestone>[];
  String? pendingLabel = initialLabel;
  for (final line in lines) {
    final normalized = normalizeScheduleText(line);
    if (_isLabelOnlyLine(normalized)) {
      pendingLabel = _canonicalLabel(normalized.trim());
      continue;
    }
    final label = _findLabel(normalized);
    final allowHourOnly = label != null || _startsWithTime.hasMatch(normalized);
    final time = findTimeSpan(normalized, allowHourOnly: allowHourOnly);
    if (time == null) continue;
    milestones.add(
      ScheduleMilestone(
        label: label ?? pendingLabel ?? '',
        time: time,
        line: line,
      ),
    );
  }

  final allText = lines.join('\n');
  final normalizedAll = normalizeScheduleText(allText);
  final normalizedTitle = normalizeScheduleText(title);
  final isCancelled =
      normalizedAll.contains('キャンセル') || normalizedTitle.startsWith('キャン');
  final isTentative =
      normalizedAll.contains('【仮】') ||
      normalizedTitle.startsWith('仮') ||
      normalizedTitle.contains('(仮)') ||
      RegExp(r'^\S+仮(\s|$)').hasMatch(normalizedTitle);

  final staff = findStaffNames(details.join('\n'), knownStaff);
  // 車はタイトル行（「ﾚﾝﾀ①②」など）にも書かれるので、ブロック全体から探す。
  final vehicles = findVehicles(lines.join('\n'));
  // どの項目（搬入・搬出など）の行やその下に書かれていたかも覚えておく。
  final vehicleLabels = <String, Set<String>>{};
  String? currentLabel = initialLabel;
  for (final line in lines) {
    final normalized = normalizeScheduleText(line);
    final label = _isLabelOnlyLine(normalized)
        ? _canonicalLabel(normalized.trim())
        : _findLabel(normalized);
    if (label != null) currentLabel = label;
    for (final v in findVehicles(line)) {
      vehicleLabels.putIfAbsent(v, () => {}).add(currentLabel ?? '');
    }
  }

  return ScheduleJob(
    source: source,
    title: title,
    details: details,
    section: section,
    milestones: milestones,
    staff: staff,
    vehicles: vehicles,
    vehicleLabels: vehicleLabels,
    isTentative: isTentative,
    isCancelled: isCancelled,
    progress: progress,
  );
}

/// 車の呼び名。シフト表では「ﾚｼﾞｱｽ」「ﾚｼﾞ」「ﾊｲｴｰｽ」「ﾊｲ」「ﾚﾝﾀ①②」のように書かれる。
const String vehicleRegius = 'レジアス';
const String vehicleHiace = 'ハイエース';
const String vehicleRental1 = 'レンタ①';
const String vehicleRental2 = 'レンタ②';
const String vehicleRental = 'レンタ';

/// 表示順をそろえるための、既知の車の一覧。
const List<String> knownVehicles = [
  vehicleRegius,
  vehicleHiace,
  vehicleRental1,
  vehicleRental2,
  vehicleRental,
];

final RegExp _regiusPattern = RegExp(r'レジ(?:アス)?(?![ァ-ヶ])');
final RegExp _hiacePattern = RegExp(r'ハイ(?:エース)?(?![ァ-ヶ])');
final RegExp _rentalPattern = RegExp(r'レンタ([①②12]*)');

/// テキストに出てくる車を、[knownVehicles] の順で返す。
///
/// 「ﾚﾝﾀ①②」は2台、番号のない「ﾚﾝﾀ」はどちらか分からないので「レンタ」とする。
/// 半角カナのままでも全角に正規化済みでも読めるようにしている。
List<String> findVehicles(String text) {
  final normalized = text
      .replaceAll('ﾚｼﾞ', 'レジ')
      .replaceAll('ﾊｲ', 'ハイ')
      .replaceAll('ﾚﾝﾀ', 'レンタ')
      .replaceAll('ｱｽ', 'アス')
      .replaceAll('ｴｰｽ', 'エース');
  final found = <String>{};
  if (_regiusPattern.hasMatch(normalized)) found.add(vehicleRegius);
  if (_hiacePattern.hasMatch(normalized)) found.add(vehicleHiace);
  for (final match in _rentalPattern.allMatches(normalized)) {
    final numbers = match.group(1)!;
    if (numbers.isEmpty) {
      found.add(vehicleRental);
      continue;
    }
    if (numbers.contains('①') || numbers.contains('1')) {
      found.add(vehicleRental1);
    }
    if (numbers.contains('②') || numbers.contains('2')) {
      found.add(vehicleRental2);
    }
  }
  return [
    for (final v in knownVehicles)
      if (found.contains(v)) v,
  ];
}

bool _isKanji(int rune) =>
    (rune >= 0x4E00 && rune <= 0x9FFF) || rune == 0x3005; // 々

/// テキスト中に出てくるスタッフ名を、[knownStaff] の順で返す。
///
/// 「小林さま」のようにお客様の敬称がつくものは除く。1文字の名前（「町」など）は
/// 地名の一部と区別するため、前後が漢字でないときだけ一致とみなす。
List<String> findStaffNames(String text, Iterable<String> knownStaff) {
  final found = <String>[];
  for (final name in knownStaff) {
    if (name.isEmpty) continue;
    var from = 0;
    while (true) {
      final index = text.indexOf(name, from);
      if (index < 0) break;
      from = index + name.length;
      final after = text.substring(index + name.length);
      if (after.startsWith('さま') ||
          after.startsWith('様') ||
          after.startsWith('さん')) {
        continue;
      }
      if (name.runes.length == 1) {
        final beforeRune = index > 0 ? text.codeUnitAt(index - 1) : null;
        final afterRune = after.isNotEmpty ? after.codeUnitAt(0) : null;
        if ((beforeRune != null && _isKanji(beforeRune)) ||
            (afterRune != null && _isKanji(afterRune))) {
          continue;
        }
      }
      found.add(name);
      break;
    }
  }
  return found;
}

final RegExp _leadingName = RegExp(r'^[゠-ヿ一-鿿々]+');
const Set<String> _nonNameWords = {'仮', '済', '未', '休'};

List<String> _cellLines(String cell) => cell
    .replaceAll('\r\n', '\n')
    .replaceAll('\r', '\n')
    .split('\n')
    .map((e) => e.trim())
    .where((e) => e.isNotEmpty)
    .toList(growable: false);

/// 行頭の名前を読み取る。[known] に一致するものを優先する（長い名前から）。
(String, String)? _splitLeadingName(String line, List<String> known) {
  final normalized = normalizeScheduleText(line).trim();
  final sorted = [...known]..sort((a, b) => b.length.compareTo(a.length));
  for (final name in sorted) {
    if (normalized.startsWith(name)) {
      return (name, normalized.substring(name.length).trim());
    }
  }
  final match = _leadingName.firstMatch(normalized);
  if (match == null) return null;
  final name = match.group(0)!;
  if (_nonNameWords.contains(name)) return null;
  return (name, normalized.substring(name.length).trim());
}

class _StaffBuilder {
  final String name;
  TimeSpan time = const TimeSpan();
  final List<String> roles = [];
  final List<String> notes = [];
  final List<TimeSpan> unavailable = [];

  _StaffBuilder(this.name);

  void addRole(String role) {
    if (!roles.contains(role)) roles.add(role);
  }

  StaffShift build() => StaffShift(
    name: name,
    time: time,
    roles: List.unmodifiable(roles),
    notes: List.unmodifiable(notes),
    unavailable: List.unmodifiable(unavailable),
  );
}

/// 名前に続く残りの文字列から、時刻と補足を読み取る。
(TimeSpan?, String) _parseStaffRest(String rest) {
  var time = findTimeSpan(rest, allowHourOnly: true);
  if (time == null) {
    // 「松縄早め7」のように数字だけ書かれていれば開始時刻とみなす。
    final bare = _bareHour.firstMatch(rest);
    if (bare != null) {
      final start = _tokenToMinutes(bare.group(1));
      if (start != null) time = TimeSpan(start: start);
    }
  }
  final note = rest
      .replaceAll(RegExp(r'[\d.:\-×〇○◯]'), '')
      .replaceAll(RegExp(r'\s+'), ' ')
      .trim();
  return (time, note);
}

/// シート全体の出勤欄（Q列）・Field欄（O列）から、スタッフ名の名簿を作る。
///
/// その日の欄に名前が無いスタッフ（「搬出19-20 野添」など）も、案件の担当者として
/// 見つけられるようにするために使う。
List<String> collectStaffRoster(Iterable<List<String>> rows) {
  final roster = <String>[];
  for (final row in rows) {
    for (final column in [
      ZaikiShiftColumns.attendance,
      ZaikiShiftColumns.field,
    ]) {
      if (column >= row.length) continue;
      for (final line in _cellLines(row[column])) {
        final split = _splitLeadingName(line, roster);
        if (split == null) continue;
        if (!roster.contains(split.$1)) roster.add(split.$1);
      }
    }
  }
  return roster;
}

/// シフト表の1日分の行から、ZAIKIのスケジュールを組み上げる。
///
/// [row] のセルは、半角カナの正規化などを済ませた状態で渡す。[roster] は
/// [collectStaffRoster] で作ったシート全体の名簿で、案件の担当者探しに使う。
DaySchedule parseZaikiDaySchedule({
  required DateTime date,
  required List<String> row,
  Iterable<String> roster = const [],
}) {
  String cell(int index) => index < row.length ? row[index] : '';

  final known = <String>[];
  void addKnown(String name) {
    if (name.isNotEmpty && !known.contains(name)) known.add(name);
  }

  final builders = <String, _StaffBuilder>{};
  _StaffBuilder builderFor(String name) =>
      builders.putIfAbsent(name, () => _StaffBuilder(name));

  // 出勤（Q列）：ここに書かれた名前を基準にする。
  for (final line in _cellLines(cell(ZaikiShiftColumns.attendance))) {
    final split = _splitLeadingName(line, known);
    if (split == null) continue;
    final (name, rest) = split;
    addKnown(name);
    final builder = builderFor(name);
    final (time, _) = _parseStaffRest(rest);
    if (time != null) builder.time = time;
  }

  // Field（O列）・Desk（N列）：出勤時刻が書かれていればそちらを優先する。
  void readRoleColumn(int column, String role) {
    for (final line in _cellLines(cell(column))) {
      final split = _splitLeadingName(line, known);
      if (split == null) continue;
      final (name, rest) = split;
      addKnown(name);
      final builder = builderFor(name)..addRole(role);
      final (time, note) = _parseStaffRest(rest);
      if (time != null) builder.time = time;
      if (note.isNotEmpty && !builder.notes.contains(note)) {
        builder.notes.add(note);
      }
    }
  }

  readRoleColumn(ZaikiShiftColumns.field, 'Field');
  readRoleColumn(ZaikiShiftColumns.desk, 'Desk');

  // 予定（S列）：「ニコ18-×」は一部不可、「野添×」は終日不可。
  final offStaff = <String>[];
  for (final line in _cellLines(cell(ZaikiShiftColumns.unavailable))) {
    final normalized = normalizeScheduleText(line);
    if (!normalized.contains('×')) continue;
    final split = _splitLeadingName(normalized, known);
    if (split == null) continue;
    final (name, rest) = split;
    addKnown(name);
    final time = findTimeSpan(rest, allowHourOnly: true);
    if (time == null) {
      if (!builders.containsKey(name) && !offStaff.contains(name)) {
        offStaff.add(name);
      }
      continue;
    }
    if (builders.containsKey(name)) {
      builders[name]!.unavailable.add(time);
    }
  }

  // 休み（T列）。
  for (final line in _cellLines(cell(ZaikiShiftColumns.off))) {
    final split = _splitLeadingName(line, known);
    final name = split?.$1 ?? normalizeScheduleText(line).trim();
    if (split != null) addKnown(name);
    if (name.isEmpty || builders.containsKey(name)) continue;
    if (!offStaff.contains(name)) offStaff.add(name);
  }

  roster.forEach(addKnown);

  final jobs = [
    ...parseJobsCell(
      cell(ZaikiShiftColumns.transport),
      ScheduleJobSource.transport,
      knownStaff: known,
    ),
    ...parseJobsCell(
      cell(ZaikiShiftColumns.store),
      ScheduleJobSource.store,
      knownStaff: known,
    ),
  ];

  final staff = builders.values.map((b) => b.build()).toList()
    ..sort((a, b) {
      final ak = a.time.sortKey;
      final bk = b.time.sortKey;
      if (ak == null && bk == null) return 0;
      if (ak == null) return 1;
      if (bk == null) return -1;
      return ak.compareTo(bk);
    });

  return DaySchedule(date: date, staff: staff, offStaff: offStaff, jobs: jobs);
}

/// 時系列リスト用に、出勤・退勤・不可・案件の時刻を時刻順に並べる。
///
/// 同じ時刻に出勤するスタッフは1行にまとめる。キャンセル済みの案件は含めない。
List<TimelineEntry> buildTimeline(DaySchedule schedule) {
  final entries = <TimelineEntry>[];

  final startsByMinute = <int, List<String>>{};
  final endsByMinute = <int, List<String>>{};
  for (final s in schedule.staff) {
    if (s.time.start != null) {
      startsByMinute.putIfAbsent(s.time.start!, () => []).add(s.name);
    }
    if (s.time.end != null) {
      endsByMinute.putIfAbsent(s.time.end!, () => []).add(s.name);
    }
    for (final u in s.unavailable) {
      final minute = u.start ?? u.end;
      if (minute == null) continue;
      entries.add(
        TimelineEntry(
          minutes: minute,
          label: '不可',
          title:
              '${s.name} ${u.start == null ? '〜${formatMinutes(u.end!)}' : '${formatMinutes(u.start!)}〜${u.end == null ? '' : formatMinutes(u.end!)}'} ×',
          staff: [s.name],
          kind: TimelineEntryKind.unavailable,
        ),
      );
    }
  }
  startsByMinute.forEach((minute, names) {
    entries.add(
      TimelineEntry(
        minutes: minute,
        label: '出勤',
        title: names.join('・'),
        staff: names,
        kind: TimelineEntryKind.shiftStart,
      ),
    );
  });
  endsByMinute.forEach((minute, names) {
    entries.add(
      TimelineEntry(
        minutes: minute,
        label: '退勤',
        title: names.join('・'),
        staff: names,
        kind: TimelineEntryKind.shiftEnd,
      ),
    );
  });

  for (final job in schedule.jobs) {
    if (job.isCancelled) continue;
    for (final m in job.milestones) {
      final minute = m.time.sortKey;
      if (minute == null) continue;
      entries.add(
        TimelineEntry(
          minutes: minute,
          label: m.label.isEmpty ? '時刻' : m.label,
          title: job.title,
          staff: job.staff,
          job: job,
          kind: TimelineEntryKind.job,
        ),
      );
    }
  }

  entries.sort(compareTimelineEntries);
  return entries;
}
