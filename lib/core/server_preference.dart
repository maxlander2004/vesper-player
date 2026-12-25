/// Key that identifies one server entry.
String serverKey(String serverName, String quality) {
  return '${serverName.trim()}|${quality.trim()}';
}

/// Read the saved preferred server for a module, or for a title when present.
String? preferredServerFor(
  Map<String, String> prefs,
  String moduleId,
  String itemId,
) {
  final titleKey = '$moduleId::$itemId';
  final moduleKey = '$moduleId::*';
  final value = prefs[titleKey] ?? prefs[moduleKey];
  if (value == null || value.trim().isEmpty) return null;
  return value;
}

/// Save a preferred server for both the module and the title.
Map<String, String> savePreferredServer(
  Map<String, String> prefs,
  String moduleId,
  String itemId,
  String serverKey,
) {
  final next = Map<String, String>.from(prefs);
  next['$moduleId::$itemId'] = serverKey;
  next['$moduleId::*'] = serverKey;
  return next;
}

/// Move the preferred server to the front of the source list.
List<int> preferredSourceOrder(List<String> sourceKeys, String? preferred) {
  if (preferred == null || preferred.isEmpty) {
    return List<int>.generate(sourceKeys.length, (i) => i);
  }
  final preferredIndex = sourceKeys.indexOf(preferred);
  if (preferredIndex <= 0) {
    return List<int>.generate(sourceKeys.length, (i) => i);
  }
  return <int>[
    preferredIndex,
    ...List<int>.generate(sourceKeys.length, (i) => i)
        .where((i) => i != preferredIndex),
  ];
}
