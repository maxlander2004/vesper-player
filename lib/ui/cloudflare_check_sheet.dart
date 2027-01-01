import 'package:material_ui/material_ui.dart';
import 'package:webview_flutter/webview_flutter.dart';

import '../core/cloudflare_clearance.dart';

/// A compact sheet that shows the real challenge page for one host.
class CloudflareChallengeSheet extends StatefulWidget {
  const CloudflareChallengeSheet({
    super.key,
    required this.url,
    required this.userAgent,
    this.onSolved,
  });

  final String url;
  final String userAgent;
  final void Function(CloudflareClearance clearance)? onSolved;

  @override
  State<CloudflareChallengeSheet> createState() =>
      _CloudflareChallengeSheetState();
}

class _CloudflareChallengeSheetState extends State<CloudflareChallengeSheet> {
  late final WebViewController _controller;
  bool _done = false;
  String? _oldPass;

  @override
  void initState() {
    super.initState();
    _controller = WebViewController()
      ..setJavaScriptMode(JavaScriptMode.unrestricted)
      ..setUserAgent(widget.userAgent.isEmpty ? null : widget.userAgent)
      ..setNavigationDelegate(
        NavigationDelegate(
          onPageFinished: (_) => _checkCookies(),
        ),
      )
      ;
    _open();
  }

  /// Remember the pass that was just refused, so it is not accepted again.
  Future<void> _open() async {
    final uri = Uri.parse(widget.url);
    final old = await CloudflareClearanceManager.shared
        .load(uri.host.toLowerCase());
    _oldPass = old?.cookies['cf_clearance'];
    if (mounted) await _controller.loadRequest(uri);
  }

  Future<void> _checkCookies() async {
    final uri = Uri.tryParse(widget.url);
    if (uri == null) return;
    final cookies = await WebViewCookieManager().getCookies(domain: uri);
    final map = <String, String>{};
    for (final cookie in cookies) {
      map[cookie.name] = cookie.value;
    }
    final pass = map['cf_clearance'];
    if (pass == null || pass == _oldPass) return;
    // The pass only works with the same browser identity that earned it.
    final agent = await _controller.getUserAgent() ?? widget.userAgent;
    if (_done || !mounted) return;
    _done = true;
    final clearance = CloudflareClearance(
      host: uri.host.toLowerCase(),
      cookies: map,
      userAgent: agent,
      savedAt: DateTime.now(),
      expiresAt: DateTime.now().add(const Duration(days: 365)),
    );
    await CloudflareClearanceManager.shared.store.save(clearance);
    widget.onSolved?.call(clearance);
    if (mounted) Navigator.of(context).pop(clearance);
  }

  @override
  Widget build(BuildContext context) {
    return SizedBox(
      height: MediaQuery.of(context).size.height * 0.72,
      child: Column(
        children: [
          Padding(
            padding: const EdgeInsets.all(12),
            child: Row(
              children: [
                const Expanded(
                  child: Text(
                    'Complete the check below to continue',
                    style: TextStyle(fontWeight: FontWeight.w600),
                  ),
                ),
                IconButton(
                  icon: const Icon(Icons.close),
                  onPressed: () => Navigator.of(context).pop(),
                ),
              ],
            ),
          ),
          const Divider(height: 1),
          Expanded(child: WebViewWidget(controller: _controller)),
        ],
      ),
    );
  }
}

/// Shows the compact Cloudflare check page for [url] and returns the clearance
/// when the user solves it, or null when the page is closed.
Future<CloudflareClearance?> showCloudflareCheck(
  BuildContext context,
  String url,
) async {
  final uri = Uri.tryParse(url);
  if (uri == null) return null;
  return showModalBottomSheet<CloudflareClearance?>(
    context: context,
    isScrollControlled: true,
    useSafeArea: true,
    enableDrag: false,
    builder: (_) => CloudflareChallengeSheet(
      url: url,
      userAgent: '',
    ),
  );
}
