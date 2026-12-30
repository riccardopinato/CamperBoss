import 'package:camperboss/core/utils/civil_month_interval.dart';
import 'package:flutter_test/flutter_test.dart';

void main() {
  test('explicit CLAMP resolves Gregorian month ends and leap years', () {
    expect(addCivilMonthsClamped(DateTime(2027, 1, 31), 1),
        DateTime(2027, 2, 28));
    expect(addCivilMonthsClamped(DateTime(2028, 1, 31), 1),
        DateTime(2028, 2, 29));
    expect(addCivilMonthsClamped(DateTime(2028, 2, 29), 12),
        DateTime(2029, 2, 28));
    expect(addCivilMonthsClamped(DateTime(2027, 3, 31), 1),
        DateTime(2027, 4, 30));
  });

  test('multi-month interval preserves the original anchor day', () {
    expect(addCivilMonthsClamped(DateTime(2027, 1, 31), 2),
        DateTime(2027, 3, 31));
    expect(addCivilMonthsClamped(DateTime(2027, 12, 31), 2),
        DateTime(2028, 2, 29));
    expect(addCivilMonthsClamped(DateTime(2027, 4, 30), 12),
        DateTime(2028, 4, 30));
    expect(addCivilMonthsClamped(DateTime(2027, 12, 1), 1),
        DateTime(2028, 1, 1));
  });

  test('civil fields, not elapsed time or UTC conversion, select the date', () {
    final result = addCivilMonthsClamped(DateTime.utc(2027, 2, 28, 23), 1);
    expect(result, DateTime(2027, 3, 28));
    expect(result!.isUtc, isFalse);
  });

  test('nonpositive and out-of-range intervals fail closed', () {
    final anchor = DateTime(2027, 1, 31);
    expect(addCivilMonthsClamped(anchor, 0), isNull);
    expect(addCivilMonthsClamped(anchor, -1), isNull);
    expect(addCivilMonthsClamped(anchor, 9007199254740991), isNull);
    expect(addCivilMonthsClamped(DateTime(10000, 1, 1), 1), isNull);
    expect(addCivilMonthsClamped(DateTime(9999, 11, 30), 1),
        DateTime(9999, 12, 30));
    expect(addCivilMonthsClamped(DateTime(9999, 12, 31), 1), isNull);
  });
}
