/// Date-only month addition, adapted from the App Factory COPY-READY
/// Civil Date Recurrence Engine v1 (owner-internal, ADAPT):
/// App-Factory-Core@ce3d0c743a0b2cee3ac26fbc72023e479b178837,
/// reference_engines/lib/src/civil_date.dart (blob bc85a8848dc563ea148ec979f05b1a7bc72816e3).
///
/// Maintenance dates use an explicit CLAMP policy: retain the original anchor
/// day in the target month, or its last day. An N-month interval is resolved
/// directly, not by N sequential (possibly clamped) monthly occurrences.
/// Return null if the requested interval exceeds the supported Gregorian range
/// or if the target local civil day cannot be represented without rollover.
DateTime? addCivilMonthsClamped(DateTime anchor, int months) {
  if (anchor.year < 1 || anchor.year > 9999 || months < 1) {
    return null;
  }

  // Bound first: never add an arbitrary user-supplied integer to a month.
  final monthsAvailable = (9999 - anchor.year) * 12 + (12 - anchor.month);
  if (months > monthsAvailable) return null;

  final monthIndex = anchor.month - 1 + months;
  final year = anchor.year + monthIndex ~/ 12;
  final month = monthIndex % 12 + 1;
  final lastDay = DateTime.utc(year, month + 1, 0).day;
  final day = anchor.day > lastDay ? lastDay : anchor.day;

  // Preserve the existing local-midnight storage boundary. The arithmetic
  // above is civil/Gregorian, never a duration or timezone conversion.
  final result = DateTime(year, month, day);
  if (result.year != year || result.month != month || result.day != day) {
    return null;
  }
  return result;
}
