import 'package:flutter/material.dart';

import 'models.dart';

/// A parsed deep link. Currently supports:
///   vesper://module/<moduleId>/item/<itemId>?title=...
class DeepLink {
  const DeepLink.module(this.moduleId) : itemId = null, title = null;
  const DeepLink.item(this.moduleId, this.itemId, {this.title});

  final String moduleId;
  final String? itemId;
  final String? title;

  bool get isItem => itemId != null && itemId!.isNotEmpty;

  static DeepLink? parse(String raw) {
    final uri = Uri.tryParse(raw.trim());
    if (uri == null) return null;
    if (uri.scheme != 'vesper') return null;
    // host may be 'module' or path starts with /module
    final segments = uri.pathSegments;
    List<String> parts = segments;
    if (uri.host == 'module') {
      parts = ['module', ...segments];
    }
    if (parts.length < 2 || parts[0] != 'module') return null;
    final moduleId = parts[1];
    if (moduleId.isEmpty) return null;
    if (parts.length >= 4 && parts[2] == 'item') {
      final itemId = parts[3];
      if (itemId.isEmpty) return null;
      return DeepLink.item(moduleId, itemId, title: uri.queryParameters['title']);
    }
    return DeepLink.module(moduleId);
  }

  String toUrl() {
    if (isItem) {
      final base = 'vesper://module/$moduleId/item/$itemId';
      if (title == null || title!.isEmpty) return base;
      return '$base?title=${Uri.encodeQueryComponent(title!)}';
    }
    return 'vesper://module/$moduleId';
  }

  /// Builds a MediaItem for an item link.
  MediaItem toItem() => MediaItem(
        id: itemId!,
        title: (title == null || title!.isEmpty) ? itemId! : title!,
      );
}