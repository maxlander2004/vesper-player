/// Progress line shown while modules update.
String moduleUpdateProgressLine(int current, int total, String name) {
  return 'Updating $current of $total, $name';
}

/// Summary shown when some modules fail to update.
String moduleUpdateFailureSummary(List<String> failures) {
  if (failures.isEmpty) return 'All modules updated';
  return '${failures.length} modules failed: ${failures.join(', ')}';
}

/// Build the ordered list of module titles that have an update.
List<String> buildModuleUpdateQueue(
  List<Map<String, dynamic>> catalogue,
  Map<String, String> installedVersions,
) {
  final out = <String>[];
  for (final module in catalogue) {
    final id = (module['id'] ?? '').toString();
    final version = (module['version'] ?? '').toString();
    final installed = installedVersions[id];
    if (installed != null && _compareVersions(version, installed) > 0) {
      out.add((module['title'] ?? id).toString());
    }
  }
  return out;
}

int _compareVersions(String a, String b) {
  final pa = a.split('.').map((s) => int.tryParse(s) ?? 0).toList();
  final pb = b.split('.').map((s) => int.tryParse(s) ?? 0).toList();
  final n = pa.length > pb.length ? pa.length : pb.length;
  for (var i = 0; i < n; i++) {
    final va = i < pa.length ? pa[i] : 0;
    final vb = i < pb.length ? pb[i] : 0;
    if (va != vb) return va.compareTo(vb);
  }
  return 0;
}
