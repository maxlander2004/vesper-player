import 'dart:async';

import 'package:material_ui/material_ui.dart';
import 'package:url_launcher/url_launcher.dart';
import 'package:webview_flutter/webview_flutter.dart';
import 'package:webview_flutter_android/webview_flutter_android.dart';

import '../core/cloudflare/cloudflare_solver.dart';
import '../core/log.dart';

const String _mobileChromeUserAgent =
    'Mozilla/5.0 (Linux; Android 13; Pixel 7) AppleWebKit/537.36 '
    '(KHTML, like Gecko) Chrome/124.0.6367.113 Mobile Safari/537.36';

class CloudflareSolverSheet extends StatefulWidget {
  const CloudflareSolverSheet({
    super.key,
    required this.domain,
    required this.solver,
  });

  final String domain;
  final CloudflareSolver solver;

  @override
  State<CloudflareSolverSheet> createState() => _CloudflareSolverSheetState();
}

class _CloudflareSolverSheetState extends State<CloudflareSolverSheet> {
  WebViewController? _controller;
  Timer? _poll;
  bool _solved = false;
  bool _browserNotSupported = false;

  @override
  void initState() {
    super.initState();
    _initController();
  }

  Future<void> _initController() async {
    final controller = WebViewController();
    try {
      await controller.setJavaScriptMode(JavaScriptMode.unrestricted);
      await controller.setUserAgent(_mobileChromeUserAgent);
      await controller.setBackgroundColor(const Color(0x00000000));
      // Enable third-party cookies and DOM storage on Android.
      try {
        if (controller.platform is AndroidWebViewController) {
          final androidManager = WebViewCookieManager().platform;
          if (androidManager is AndroidWebViewCookieManager) {
            await androidManager.setAcceptThirdPartyCookies(
              controller.platform as AndroidWebViewController,
              true,
            );
          }
        }
      } catch (error, stack) {
        AppLog.caught('enable third-party cookies', error, stack);
      }
      controller.setNavigationDelegate(
        NavigationDelegate(
          onPageFinished: (_) => _onPageFinished(),
        ),
      );
      if (!mounted) return;
      setState(() => _controller = controller);
      await controller.loadRequest(Uri.parse('https://${widget.domain}/'));
      _poll = Timer.periodic(const Duration(seconds: 1), (_) => _checkCookies());
    } catch (error) {
      if (mounted) setState(() => _controller = controller);
    }
  }

  Future<void> _onPageFinished() async {
    if (_solved || !mounted || _browserNotSupported) return;
    try {
      final title = await _controller?.getTitle();
      final bodyResult = await _controller?.runJavaScriptReturningResult(
        'document.body ? document.body.innerText : ""',
      );
      final text = '${title ?? ''} ${bodyResult ?? ''}'.toLowerCase();
      if (text.contains('browser not supported') ||
          text.contains('blocks ad blockers') ||
          text.contains('ad blocker')) {
        _browserNotSupported = true;
        _poll?.cancel();
        if (mounted) setState(() {});
        return;
      }
    } catch (_) {
      // Ignore: detection is best-effort.
    }
    await _checkCookies();
  }

  Future<void> _checkCookies() async {
    if (_solved || !mounted || _browserNotSupported) return;
    await widget.solver.syncFromWebView(widget.domain);
    if (widget.solver.hasValidCookies(widget.domain)) {
      _solved = true;
      _poll?.cancel();
      if (mounted) Navigator.of(context).pop(true);
    }
  }

  @override
  void dispose() {
    _poll?.cancel();
    super.dispose();
  }

  Future<void> _openInBrowser() async {
    final uri = Uri.parse('https://${widget.domain}/');
    if (await canLaunchUrl(uri)) {
      await launchUrl(uri, mode: LaunchMode.externalApplication);
    }
  }

  @override
  Widget build(BuildContext context) {
    return Dialog(
      backgroundColor: Colors.transparent,
      insetPadding: const EdgeInsets.all(24),
      child: Container(
        width: 340,
        height: 420,
        decoration: BoxDecoration(
          color: const Color(0xCC12131A),
          borderRadius: BorderRadius.circular(16),
          border: Border.all(color: Colors.white24),
        ),
        clipBehavior: Clip.antiAlias,
        child: Column(
          children: <Widget>[
            Padding(
              padding: const EdgeInsets.fromLTRB(16, 12, 8, 8),
              child: Row(
                children: <Widget>[
                  Expanded(
                    child: Text(
                      'Verify ${widget.domain}',
                      style: const TextStyle(
                        color: Colors.white,
                        fontWeight: FontWeight.w600,
                      ),
                      overflow: TextOverflow.ellipsis,
                    ),
                  ),
                  TextButton(
                    onPressed: _openInBrowser,
                    child: const Text('Open In Browser'),
                  ),
                ],
              ),
            ),
            const Divider(height: 1, color: Colors.white12),
            Expanded(
              child: _browserNotSupported
                  ? Center(
                      child: Padding(
                        padding: const EdgeInsets.all(16),
                        child: Column(
                          mainAxisSize: MainAxisSize.min,
                          children: <Widget>[
                            const Icon(Icons.warning_amber_rounded,
                                color: Colors.orange, size: 40),
                            const SizedBox(height: 12),
                            const Text(
                              'This site blocked the in-app browser. '
                              'Use Open In Browser instead.',
                              textAlign: TextAlign.center,
                              style: TextStyle(color: Colors.white),
                            ),
                            const SizedBox(height: 12),
                            TextButton(
                              onPressed: () => Navigator.of(context).pop(false),
                              child: const Text('Close'),
                            ),
                          ],
                        ),
                      ),
                    )
                  : (_controller == null
                      ? const Center(child: CircularProgressIndicator())
                      : WebViewWidget(controller: _controller!)),
            ),
          ],
        ),
      ),
    );
  }
}
