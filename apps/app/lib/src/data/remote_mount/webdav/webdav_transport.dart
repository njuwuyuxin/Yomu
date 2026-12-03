import 'dart:async';
import 'dart:io';
import 'dart:typed_data';

import 'package:komga_api/komga_api.dart' show ServerCertificate, TlsTrust;
import 'package:yomu/src/data/remote_mount/remote_mount_config.dart';
import 'package:yomu/src/data/remote_mount/webdav/webdav_digest_auth.dart';
import 'package:yomu/src/data/remote_mount/webdav/webdav_http_helpers.dart';
import 'package:yomu_platform/yomu_platform.dart';

/// 单次 WebDAV HTTP 响应封装。
final class WebDavHttpResponse {
  const WebDavHttpResponse(this.statusCode, this.headers, this.body);

  final int statusCode;
  final HttpHeaders headers;
  final Uint8List body;
}

/// WebDAV 底层 HTTP 传输层：手动跨源 302 去 Auth 重定向、Basic/Digest 协商、206 防爆校验与 TOFU TLS。
final class WebDavTransport {
  WebDavTransport({
    Duration connectTimeout = const Duration(seconds: 8),
    Duration requestTimeout = const Duration(seconds: 25),
  }) : _connectTimeout = connectTimeout,
       _requestTimeout = requestTimeout;

  static const int _maxRedirects = 5;
  static const int max200FallbackBytes = 2 * 1024 * 1024;

  final Duration _connectTimeout;
  final Duration _requestTimeout;
  final Map<String, DigestChallenge> _digestCache = <String, DigestChallenge>{};
  int _ncSeq = 1;

  Future<WebDavHttpResponse> send({
    required String method,
    required Uri uri,
    required MountCredentials credentials,
    required TlsTrust trust,
    Map<String, String> headers = const <String, String>{},
    List<int>? bodyBytes,
    bool expectPartialContent = false,
    int? maxBodyBytes,
    Duration? connectTimeoutOverride,
    Duration? requestTimeoutOverride,
  }) async {
    final effectiveRequestTimeout = requestTimeoutOverride ?? _requestTimeout;
    final deadline = DateTime.now().add(effectiveRequestTimeout);
    Duration remainingTimeout() {
      final left = deadline.difference(DateTime.now());
      if (left <= Duration.zero) {
        throw TimeoutException('Request timed out', effectiveRequestTimeout);
      }
      return left;
    }

    final client = HttpClient()
      ..connectionTimeout = connectTimeoutOverride ?? _connectTimeout
      ..idleTimeout = const Duration(seconds: 5);
    if (!trust.isStrict) {
      client.badCertificateCallback = (
        X509Certificate cert,
        String host,
        int port,
      ) => trust.allows(ServerCertificate.from(cert));
    }
    try {
      var currentUri = uri;
      final originKey = webDavOriginOf(uri);
      var allowAuth = !credentials.isAnonymous;
      var retriedAuth = false;

      for (var hop = 0; hop <= _maxRedirects; hop++) {
        final authHeader = allowAuth
            ? _buildAuthHeader(originKey, method, currentUri, credentials)
            : null;
        final response = await _executeSingle(
          client: client,
          method: method,
          uri: currentUri,
          headers: headers,
          authHeader: authHeader,
          bodyBytes: bodyBytes,
        ).timeout(remainingTimeout());

        if (isWebDavRedirect(response.statusCode)) {
          final loc = response.headers.value(HttpHeaders.locationHeader);
          await response.drain<void>().timeout(remainingTimeout());
          if (loc == null || loc.isEmpty) {
            throw const ExternalRootException(
              ExternalRootErrorKind.ioError,
              'Redirect without Location header',
            );
          }
          final nextUri = currentUri.resolve(loc);
          if (webDavOriginOf(nextUri) != originKey) allowAuth = false;
          currentUri = nextUri;
          continue;
        }

        if (response.statusCode == 401 && allowAuth && !retriedAuth) {
          final challenge = DigestChallenge.tryParse(
            response.headers[HttpHeaders.wwwAuthenticateHeader],
          );
          await response.drain<void>().timeout(remainingTimeout());
          if (challenge != null) {
            _digestCache[originKey] = challenge;
            retriedAuth = true;
            continue;
          }
          throw const ExternalRootException(
            ExternalRootErrorKind.authFailed,
            'HTTP 401 Unauthorized',
          );
        }

        if (expectPartialContent && response.statusCode == 200) {
          final contentLen = response.contentLength;
          if (contentLen < 0 || contentLen > max200FallbackBytes) {
            client.close(force: true);
            throw const ExternalRootException(
              ExternalRootErrorKind.unsupported,
              'Server ignored Range header and returned full 200 response',
            );
          }
        }

        final limit = response.statusCode == 200 && expectPartialContent
            ? max200FallbackBytes
            : maxBodyBytes;
        final bytes = await readWebDavResponseBytes(
          response,
          maxBytes: limit,
        ).timeout(remainingTimeout());
        return WebDavHttpResponse(response.statusCode, response.headers, bytes);
      }

      throw const ExternalRootException(
        ExternalRootErrorKind.ioError,
        'Too many redirects',
      );
    } on ExternalRootException {
      rethrow;
    } on HandshakeException catch (e) {
      throw ExternalRootException(
        trust.presented != null
            ? ExternalRootErrorKind.certificateUntrusted
            : ExternalRootErrorKind.networkUnreachable,
        e.message,
      );
    } on TlsException catch (e) {
      throw ExternalRootException(
        ExternalRootErrorKind.certificateUntrusted,
        e.message,
      );
    } on TimeoutException catch (e) {
      throw ExternalRootException(
        ExternalRootErrorKind.networkUnreachable,
        e.message ?? 'Request timed out',
      );
    } on SocketException catch (e) {
      throw ExternalRootException(
        ExternalRootErrorKind.networkUnreachable,
        e.message,
      );
    } on HttpException catch (e) {
      throw ExternalRootException(ExternalRootErrorKind.ioError, e.message);
    } finally {
      client.close(force: true);
    }
  }

  Future<HttpClientResponse> _executeSingle({
    required HttpClient client,
    required String method,
    required Uri uri,
    required Map<String, String> headers,
    required String? authHeader,
    required List<int>? bodyBytes,
  }) async {
    final req = await client.openUrl(method, uri);
    req.followRedirects = false;
    req.headers.set(HttpHeaders.userAgentHeader, 'Yomu/WebDAV');
    if (authHeader != null) {
      req.headers.set(HttpHeaders.authorizationHeader, authHeader);
    }
    headers.forEach((k, v) => req.headers.set(k, v));
    if (bodyBytes != null && bodyBytes.isNotEmpty) {
      req.contentLength = bodyBytes.length;
      req.add(bodyBytes);
    }
    return req.close();
  }

  String _buildAuthHeader(
    String originKey,
    String method,
    Uri uri,
    MountCredentials credentials,
  ) {
    final cachedDigest = _digestCache[originKey];
    if (cachedDigest != null) {
      final pathAndQuery = uri.hasQuery ? '${uri.path}?${uri.query}' : uri.path;
      return cachedDigest.buildAuthorizationHeader(
        method: method,
        uriPathAndQuery: pathAndQuery.isEmpty ? '/' : pathAndQuery,
        username: credentials.username,
        password: credentials.password,
        nonceCount: _ncSeq++,
      );
    }
    return buildBasicAuthHeader(credentials.username, credentials.password);
  }
}
