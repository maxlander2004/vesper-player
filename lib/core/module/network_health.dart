import 'dart:async';
import 'dart:io';

import 'package:dio/dio.dart';

/// A single recorded failure for a host. Kept for [HostHealth.ttl] so the app
/// does not spend 20+ seconds on every call to a dead host.
class _HostFailure {
  _HostFailure(this.reason, this.when);
  final String reason;
  final DateTime when;
}

/// In-memory per-host health. A failure is remembered for [HostHealth.ttl];
/// a "Retry" clears the entry so the next attempt really hits the network.
class HostHealth {
  HostHealth._();

  static const Duration ttl = Duration(minutes: 5);

  static final Map<String, _HostFailure> _failures = <String, _HostFailure>{};

  static String? reasonFor(String host) {
    if (host.isEmpty) return null;
    final f = _failures[host];
    if (f == null) return null;
    if (DateTime.now().difference(f.when) > ttl) {
      _failures.remove(host);
      return null;
    }
    return f.reason;
  }

  static bool isFailed(String host) => reasonFor(host) != null;

  static void record(String host, String reason) {
    if (host.isEmpty || reason.isEmpty) return;
    _failures[host] = _HostFailure(reason, DateTime.now());
  }

  static void clear(String host) => _failures.remove(host);
  static void clearAll() => _failures.clear();

  // Mirror registry: original host -> alternate base URLs.
  static final Map<String, List<String>> _mirrors = <String, List<String>>{};

  static void registerMirrors(String host, List<String> mirrors) {
    if (host.isEmpty || mirrors.isEmpty) return;
    _mirrors[host] = List<String>.from(mirrors);
  }

  static List<String> mirrorsFor(String host) =>
      _mirrors[host] ?? const <String>[];
}

/// Maps a Dio/Socket failure to a plain-English reason. Never returns "HTTP 0".
String classifyNetworkError(Object error, {String host = ''}) {
  if (error is DioException) {
    switch (error.type) {
      case DioExceptionType.connectionTimeout:
      case DioExceptionType.sendTimeout:
        return 'Connection timed out';
      case DioExceptionType.receiveTimeout:
        return 'Timed out waiting for a response';
      case DioExceptionType.connectionError:
        final msg = (error.message ?? error.toString()).toLowerCase();
        if (msg.contains('failed host lookup') ||
            msg.contains('name or service not known') ||
            msg.contains('no address associated')) {
          return 'Cannot find the server (DNS)';
        }
        if (msg.contains('connection refused')) return 'Connection refused';
        if (msg.contains('network is unreachable') ||
            msg.contains('no internet')) {
          return 'No internet connection';
        }
        if (msg.contains('handshake') || msg.contains('certificate')) {
          return 'Secure connection failed';
        }
        return 'Cannot connect to the server';
      case DioExceptionType.badCertificate:
        return 'Secure connection failed';
      case DioExceptionType.cancel:
        return 'Request cancelled';
      case DioExceptionType.badResponse:
        final code = error.response?.statusCode;
        if (code == 403) return 'Blocked by the site (403 challenge)';
        if (code == 404) return 'Not found (404)';
        if (code != null) return 'Server returned HTTP $code';
        return 'Bad response';
      case DioExceptionType.transformTimeout:
      case DioExceptionType.unknown:
        final msg = (error.message ?? error.toString()).toLowerCase();
        if (msg.contains('failed host lookup') ||
            msg.contains('name or service not known')) {
          return 'Cannot find the server (DNS)';
        }
        if (msg.contains('handshake') || msg.contains('certificate')) {
          return 'Secure connection failed';
        }
        if (msg.contains('connection refused')) return 'Connection refused';
        if (msg.contains('timed out') || msg.contains('timeout')) {
          return 'Timed out';
        }
        if (msg.contains('network is unreachable') ||
            msg.contains('no internet')) {
          return 'No internet connection';
        }
        return 'Network error';
    }
  }
  final text = error.toString().toLowerCase();
  if (text.contains('failed host lookup') ||
      text.contains('name or service not known')) {
    return 'Cannot find the server (DNS)';
  }
  if (text.contains('connection refused')) return 'Connection refused';
  if (text.contains('timed out') || text.contains('timeout')) return 'Timed out';
  if (text.contains('handshake') || text.contains('certificate')) {
    return 'Secure connection failed';
  }
  if (text.contains('network is unreachable') || text.contains('no internet')) {
    return 'No internet connection';
  }
  final raw = error.toString();
  return raw.length > 160 ? '${raw.substring(0, 160)}…' : raw;
}

/// Extracts a host from a URL or an error message containing a URL.
String? hostFromText(String text) {
  final urlMatch = RegExp(r'https?://([^/\s]+)').firstMatch(text);
  if (urlMatch != null) {
    var host = urlMatch.group(1)!;
    final colon = host.indexOf(':');
    if (colon > 0) host = host.substring(0, colon);
    return host.toLowerCase();
  }
  return null;
}

bool isConnectionErrorText(String text) {
  final lower = text.toLowerCase();
  return lower.contains('dns') ||
      lower.contains('cannot find the server') ||
      lower.contains('cannot connect') ||
      lower.contains('timed out') ||
      lower.contains('timeout') ||
      lower.contains('connection refused') ||
      lower.contains('no internet') ||
      lower.contains('secure connection') ||
      lower.contains('network error') ||
      lower.contains('http 0');
}

/// In-memory log of failed module requests. Shown in Settings -> Diagnostics.
class NetworkLogEntry {
  NetworkLogEntry(this.time, this.module, this.host, this.reason);
  final DateTime time;
  final String module;
  final String host;
  final String reason;
}

class NetworkRequestLog {
  NetworkRequestLog._();
  static final List<NetworkLogEntry> entries = <NetworkLogEntry>[];

  static void add(String module, String host, String reason) {
    entries.insert(0, NetworkLogEntry(DateTime.now(), module, host, reason));
    if (entries.length > 200) entries.removeLast();
  }
}

/// A single step in the connection diagnosis.
class DiagnosisStep {
  DiagnosisStep(this.name, this.ok, this.detail);
  final String name;
  final bool ok;
  final String detail;
}

class ConnectionDiagnosis {
  ConnectionDiagnosis(this.host, this.steps);
  final String host;
  final List<DiagnosisStep> steps;

  String get conclusion {
    final internet = steps.isNotEmpty ? steps[0].ok : true;
    final dns = steps.length > 1 ? steps[1].ok : true;
    final tcp = steps.length > 2 ? steps[2].ok : true;
    final http = steps.length > 3 ? steps[3].ok : true;
    if (!internet) {
      return 'No internet connection detected on this device.';
    }
    if (!dns) {
      return 'Your internet works but $host cannot be resolved (DNS): '
          'it may be blocked by your DNS/ISP or down. Try another source, '
          'a VPN or a different DNS.';
    }
    if (!tcp) {
      return 'DNS resolves $host but the connection is refused or blocked: '
          'it may be down or filtered on this network. Try another source or a VPN.';
    }
    if (!http) {
      return 'TCP/TLS to $host works but the page request failed: '
          'the site may be blocking this client. Try another source.';
    }
    return '$host is reachable from this network.';
  }
}

/// Runs the four-step diagnosis. Uses Dio for the HTTP steps.
Future<ConnectionDiagnosis> diagnoseHost(String host, {Dio? dio}) async {
  final client = dio ??
      Dio(BaseOptions(
        connectTimeout: const Duration(seconds: 10),
        receiveTimeout: const Duration(seconds: 15),
        followRedirects: true,
        headers: const {'User-Agent': 'VesperPlayer/0.2'},
      ));
  final steps = <DiagnosisStep>[];

  // (a) general internet
  try {
    final resp = await client.get<String>(
      'https://www.google.com/generate_204',
      options: Options(validateStatus: (_) => true),
    );
    final code = resp.statusCode ?? 0;
    steps.add(DiagnosisStep(
      'General internet',
      code == 204 || (code >= 200 && code < 400),
      'HTTP $code',
    ));
  } on Object catch (e) {
    steps.add(DiagnosisStep('General internet', false, classifyNetworkError(e)));
  }

  // (b) DNS lookup
  try {
    final addrs = await InternetAddress.lookup(host);
    steps.add(DiagnosisStep(
      'DNS lookup of $host',
      addrs.isNotEmpty,
      addrs.isEmpty ? 'no addresses' : addrs.map((a) => a.address).join(', '),
    ));
  } on Object catch (e) {
    steps.add(DiagnosisStep('DNS lookup of $host', false, classifyNetworkError(e)));
  }

  // (c) TCP/TLS connect
  try {
    final socket = await SecureSocket.connect(
      host,
      443,
      timeout: const Duration(seconds: 10),
    );
    socket.destroy();
    steps.add(DiagnosisStep('TCP/TLS connect to $host:443', true, 'connected'));
  } on Object catch (_) {
    // Fall back to plain TCP on 80 for hosts without TLS.
    try {
      final socket = await Socket.connect(host, 80,
          timeout: const Duration(seconds: 10));
      socket.destroy();
      steps.add(DiagnosisStep(
          'TCP connect to $host:80', true, 'connected (no TLS on 443)'));
    } on Object catch (e2) {
      steps.add(DiagnosisStep(
          'TCP/TLS connect to $host', false, classifyNetworkError(e2)));
    }
  }

  // (d) GET the page
  try {
    final resp = await client.get<String>(
      'https://$host/',
      options: Options(
        validateStatus: (_) => true,
        receiveDataWhenStatusError: true,
      ),
    );
    final code = resp.statusCode ?? 0;
    steps.add(DiagnosisStep(
      'GET https://$host/',
      code >= 200 && code < 400,
      'HTTP $code',
    ));
  } on Object catch (e) {
    steps.add(DiagnosisStep('GET https://$host/', false, classifyNetworkError(e)));
  }

  return ConnectionDiagnosis(host, steps);
}
