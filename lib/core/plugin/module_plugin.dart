import 'package:material_ui/material_ui.dart';

import '../app_state.dart';
import '../db/app_database.dart';
import '../models.dart';
import 'plugin.dart';

class ModulePlugin implements Plugin {
  ModulePlugin({
    required this.module,
    required this.state,
  });

  final InstalledModule module;
  final AppState state;

  @override
  String get id => module.moduleId;

  @override
  String get name => module.name;

  @override
  IconData get icon => Icons.extension;

  @override
  String get lang => 'en';

  @override
  bool get hasQuickSearch => true;

  @override
  Set<String> get supportedTypes {
    final ct = module.contentType.toLowerCase();
    if (ct == 'anime') return const {'anime', 'series'};
    if (ct == 'image') return const {'movie'};
    return const {'movie', 'series'};
  }

  /// Whether [module]'s web host requires a Cloudflare check before requests.
  bool _needsCloudflare() {
    final url = module.siteUrl;
    if (url.isEmpty) return false;
    final uri = Uri.tryParse(url);
    return uri != null && uri.host.isNotEmpty;
  }

  /// Ensure Cloudflare clearance for [module]'s home request, showing the
  /// check prompt when user action is needed. Returns the clearance or null.
  Future<CloudflareClearance?> _ensureHomeCloudflare() async {
    if (!_needsCloudflare()) return null;
    final url = module.siteUrl;
    final uri = Uri.tryParse(url);
    if (uri == null || uri.host.isEmpty) return null;
    // beginVisit clears the per-visit prompt flag so the host can be tried again.
    state.beginCloudflareVisit(uri.host);
    return await state.ensureCloudflareClearance(url, userAction: true);
  }

  @override
  Future<List<HomeSection>> getHomeSections() async {
    // Ensure Cloudflare clearance before loading the home feed.
    final clearance = await _ensureHomeCloudflare();
    // If a clearance was obtained, pass cookies and user agent to the runtime.
    if (clearance != null) {
      return state.withRuntime(module, (runtime) => runtime.homeSections(
        cookies: clearance.cookies,
        userAgent: clearance.userAgent,
      ));
    }
    // No Cloudflare needed; run as before.
    return state.withRuntime(module, (runtime) => runtime.homeSections());
  }

  @override
  Future<List<MediaItem>> search(String query, {int page = 1}) =>
      state.withRuntime(module, (runtime) => runtime.search(query, page: page));
}
