// Shared wire limits for the desktop, mobile and standalone server.
const listeningRequestLimit = 512 * 1024;
const listeningStoreLimit = 8 * 1024 * 1024;
const listeningBatch = 64;

Map<String, dynamic> listeningMap(Object? value) {
  if (value is! Map<String, dynamic>) throw const FormatException();
  return value;
}

int listeningNumber(Object? value, [int max = 0x1fffffffffffff]) {
  if (value is! int || value < 0 || value > max) throw const FormatException();
  return value;
}

String listeningDevice(Object? value) {
  if (value is! String || !RegExp(r'^[a-zA-Z0-9_-]{43}$').hasMatch(value)) {
    throw const FormatException();
  }
  return value;
}

Map<String, int> listeningDays(Object? raw, {bool combined = false}) {
  final days = listeningMap(raw);
  if (days.length > 20000) throw const FormatException();
  return days.map((key, value) {
    if (key.length != 10 ||
        DateTime.tryParse(key)?.toIso8601String().split('T').first != key) {
      throw const FormatException();
    }
    return MapEntry(
      key,
      listeningNumber(value, 172800000 * (combined ? 128 : 1)),
    );
  });
}
