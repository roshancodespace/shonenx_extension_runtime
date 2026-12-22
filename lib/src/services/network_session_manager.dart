import '../runtime/contracts/runtime_registry.dart';
import '../core/logging.dart';

/// Callback invoked when an extension encounters a Cloudflare or bot challenge.
typedef CloudflareChallengeHandler = Future<bool> Function(String url);

/// Manages shared HTTP cookies, User-Agent overrides, DNS mode, and challenge hooks.
class NetworkSessionManager {
  final Map<String, String> _cookiesByHost = {};
  final Map<String, String> _userAgentsByHost = {};
  CloudflareChallengeHandler? onSolveCloudflare;

  final RuntimeRegistry _runtimes;
  final FrameworkLogger _logger;

  NetworkSessionManager({
    required RuntimeRegistry runtimes,
    required FrameworkLogger logger,
    this.onSolveCloudflare,
  })  : _runtimes = runtimes,
        _logger = logger;

  String? getCookiesForUrl(String url) {
    final host = Uri.tryParse(url)?.host;
    if (host == null || host.isEmpty) return null;
    return _cookiesByHost[host];
  }

  String? getUserAgentForUrl(String url) {
    final host = Uri.tryParse(url)?.host;
    if (host == null || host.isEmpty) return null;
    return _userAgentsByHost[host];
  }

  /// Stores cookies for [url]'s host and attempts to notify active runtimes.
  /// Completion does not confirm website access.
  Future<void> setCookies(String url, String cookieHeader) async {
    final host = Uri.tryParse(url)?.host;
    if (host != null && host.isNotEmpty) {
      _cookiesByHost[host] = cookieHeader;
    }
    await _broadcast('setCookies', {'url': url, 'cookieString': cookieHeader});
  }

  /// Stores a User-Agent override and attempts to notify active runtimes.
  /// Completion does not confirm website access.
  Future<void> setUserAgent(String url, String userAgent) async {
    final host = Uri.tryParse(url)?.host;
    if (host != null && host.isNotEmpty) {
      _userAgentsByHost[host] = userAgent;
    }
    await _broadcast('setUserAgent', {'url': url, 'userAgent': userAgent});
  }

  /// Clears stored cookies/user-agents for [url] (or all hosts if omitted).
  Future<void> clearCookies([String? url]) async {
    if (url != null && url.isNotEmpty) {
      final host = Uri.tryParse(url)?.host;
      if (host != null && host.isNotEmpty) {
        _cookiesByHost.remove(host);
        _cookiesByHost.remove(host.replaceFirst('www.', ''));
        _userAgentsByHost.remove(host);
        _userAgentsByHost.remove(host.replaceFirst('www.', ''));
      }
    } else {
      _cookiesByHost.clear();
      _userAgentsByHost.clear();
    }
    await _broadcast('clearCookies', {'url': url});
  }

  /// Configures DNS-over-HTTPS or system DNS in runtimes that support it.
  Future<bool> setDns({String mode = 'system', String? url, String? ip}) async {
    var applied = false;
    for (final provider in _runtimes.all) {
      final transport = provider.transport;
      if (transport == null || !provider.status.isReady) continue;
      try {
        final res = await transport.invoke('setDns', {
          'mode': mode,
          if (url != null) 'url': url,
          if (ip != null) 'ip': ip,
        });
        if (res == true || res == 'ok') applied = true;
      } catch (e) {
        _logger.debug('Network', 'setDns ignored by ${provider.id}: $e');
      }
    }
    return applied;
  }

  Future<void> _broadcast(String method, Map<String, dynamic> args) async {
    for (final provider in _runtimes.all) {
      final transport = provider.transport;
      if (transport == null || !provider.status.isReady) continue;
      try {
        await transport.invoke(method, args);
      } catch (_) {
        _logger.warning('Network', '$method failed for runtime ${provider.id}');
      }
    }
  }
}
