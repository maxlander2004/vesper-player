import 'package:flutter_test/flutter_test.dart';
import 'package:vesper_player/core/module/webview_support.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  final messenger =
      TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger;

  tearDown(() {
    messenger.setMockMethodCallHandler(WebViewSupport.channel, null);
    WebViewSupport.reset();
  });

  test('a device without a WebView is unusable and says what to install',
      () async {
    messenger.setMockMethodCallHandler(WebViewSupport.channel, (call) async {
      expect(call.method, 'usable');
      return false;
    });

    expect(await WebViewSupport.probe(), isFalse);
    expect(WebViewSupport.problem, isNotNull);
    expect(WebViewSupport.problem!.message, contains('Android System WebView'));
  });

  test('a working WebView leaves no problem message', () async {
    messenger.setMockMethodCallHandler(
      WebViewSupport.channel,
      (call) async => true,
    );

    expect(await WebViewSupport.probe(), isTrue);
    expect(WebViewSupport.problem, isNull);
  });

  test('a platform with no such channel does not block modules', () async {
    // The handler is cleared in tearDown, so the call has no plugin to reach.
    expect(await WebViewSupport.probe(), isTrue);
    expect(WebViewSupport.problem, isNull);
  });

  test('the platform is asked once, so module calls stay fast', () async {
    var calls = 0;
    messenger.setMockMethodCallHandler(WebViewSupport.channel, (call) async {
      calls++;
      return true;
    });

    await WebViewSupport.probe();
    await WebViewSupport.probe();
    await WebViewSupport.probe();

    expect(calls, 1);
  });
}
