import 'dart:convert';

/// Pure helpers. Their only input is the data supplied for the current turn.
abstract final class LocalUtilityTools {
  static const ids = {
    'date_difference',
    'unit_convert',
    'word_count',
    'json_format',
    'percentage_change',
  };

  static const maxTextLength = 12000;
  static const maxJsonLength = 4000;
  static const maxAbsoluteValue = 1e12;

  static final _isoDate = RegExp(r'^(\d{4})-(\d{2})-(\d{2})$');
  static final _word = RegExp(
    r"[\p{L}\p{N}][\p{L}\p{N}\p{M}]*(?:['’\-][\p{L}\p{N}][\p{L}\p{N}\p{M}]*)*",
    unicode: true,
  );

  static DateTime _parseDate(String value) {
    final parts = _isoDate.firstMatch(value);
    if (parts == null) {
      throw const FormatException('Use a date in YYYY-MM-DD format.');
    }
    final year = int.parse(parts[1]!);
    final month = int.parse(parts[2]!);
    final day = int.parse(parts[3]!);
    final date = DateTime.utc(year, month, day);
    if (year == 0 ||
        date.year != year ||
        date.month != month ||
        date.day != day) {
      throw const FormatException(
          'The specified calendar date does not exist.');
    }
    return date;
  }

  /// Signed difference, end minus start. The first day is not counted.
  static int dateDifference(String start, String end) =>
      _parseDate(end).difference(_parseDate(start)).inDays;

  /// Supported units and their scale relative to one SI unit.
  static const _scale = <String, ({String category, double factor})>{
    'mm': (category: 'length', factor: 0.001),
    'cm': (category: 'length', factor: 0.01),
    'm': (category: 'length', factor: 1),
    'km': (category: 'length', factor: 1000),
    'in': (category: 'length', factor: 0.0254),
    'ft': (category: 'length', factor: 0.3048),
    'mi': (category: 'length', factor: 1609.344),
    'm2': (category: 'area', factor: 1),
    'ha': (category: 'area', factor: 10000),
    'acre': (category: 'area', factor: 4046.8564224),
    'g': (category: 'mass', factor: 0.001),
    'kg': (category: 'mass', factor: 1),
    'tonne': (category: 'mass', factor: 1000),
    'oz': (category: 'mass', factor: 0.028349523125),
    'lb': (category: 'mass', factor: 0.45359237),
    'ml': (category: 'volume', factor: 0.001),
    'l': (category: 'volume', factor: 1),
    'gal_us': (category: 'volume', factor: 3.785411784),
    's': (category: 'duration', factor: 1),
    'min': (category: 'duration', factor: 60),
    'h': (category: 'duration', factor: 3600),
    'day': (category: 'duration', factor: 86400),
  };
  static const _temperature = {'c', 'f', 'k'};
  static final unitIds = [..._scale.keys, ..._temperature];

  static double unitConvert(num value, String from, String to) {
    _checkNumber(value);
    if (_temperature.contains(from) && _temperature.contains(to)) {
      final celsius = switch (from) {
        'c' => value.toDouble(),
        'f' => (value - 32) * 5 / 9,
        _ => value - 273.15,
      };
      if (celsius < -273.15 - 1e-10) {
        throw const FormatException('Temperature is below absolute zero.');
      }
      return switch (to) {
        'c' => celsius,
        'f' => celsius * 9 / 5 + 32,
        _ => celsius + 273.15,
      };
    }
    final a = _scale[from];
    final b = _scale[to];
    if (a == null || b == null || a.category != b.category) {
      throw const FormatException('Select units of the same supported kind.');
    }
    return value.toDouble() * a.factor / b.factor;
  }

  /// Counts letter and digit runs, including Devanagari vowel signs and marks.
  static int wordCount(String text) {
    if (text.length > maxTextLength) {
      throw const FormatException('Text is too long for local word count.');
    }
    return _word.allMatches(text).length;
  }

  static String formatJson(String text) {
    if (text.length > maxJsonLength) {
      throw const FormatException('JSON is too long to format in chat.');
    }
    final String formatted;
    try {
      final decoded = jsonDecode(text);
      formatted = const JsonEncoder.withIndent('  ').convert(decoded);
    } on FormatException {
      throw const FormatException('Invalid JSON syntax.');
    } on JsonUnsupportedObjectError {
      throw const FormatException('JSON has an unsupported numeric value.');
    } on StackOverflowError {
      throw const FormatException('JSON is nested too deeply.');
    }
    if (formatted.length > maxTextLength) {
      throw const FormatException('Formatted JSON is too long for chat.');
    }
    return formatted;
  }

  static double percentageChange(num baseline, num current) {
    _checkNumber(baseline);
    _checkNumber(current);
    if (baseline <= 0) {
      throw const FormatException(
          'Percentage change needs a positive baseline.');
    }
    final result = (current - baseline) / baseline * 100;
    if (!result.isFinite) {
      throw const FormatException('Percentage change is too large.');
    }
    return result;
  }

  static void _checkNumber(num value) {
    if (!value.isFinite || value.abs() > maxAbsoluteValue) {
      throw const FormatException('Number is outside the supported range.');
    }
  }
}
