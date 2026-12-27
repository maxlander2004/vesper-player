import 'dart:async';

import 'package:material_ui/material_ui.dart';
import 'package:url_launcher/url_launcher.dart';
import 'package:webview_flutter/webview_flutter.dart';

import '../core/cloudflare/cloudflare_solver.dart';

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

  @override
  void initState() {
    super.initState();
    _controller = WebViewController()
      ..setJavaScriptMode(JavaScriptMode.unrestricted)
      ..setBackgroundColor(const Color(0x00000000))
      ..setNavigationDelegate(
        NavigationDelegate(
          onPageFinished: (_) => _checkCookies(),
        ),
      )
      ..loadRequest(Uri.parse('https://${widget.domain}/'));
    _poll = Timer.periodic(const Duration(seconds: 1), (_) => _checkCookies());
  }

  Future<void> _checkCookies() async {
    if (_solved || !mounted) return;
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
              child: _controller == null
                  ? const Center(child: CircularProgressIndicator())
                  : WebViewWidget(controller: _controller!),
            ),
          ],
        ),
      ),
    );
  }
}
