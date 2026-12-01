import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:firebase_auth/firebase_auth.dart';
import 'package:flutter/foundation.dart';
import 'package:http/http.dart' as http;

import '../env/env.dart';

/// Which feature a failed call belonged to, so AppError can pick the
/// right user-facing message without inspecting error text.
enum ApiArea { ai, pdf, storage, account }

/// Any failed call to the empyreal-api Worker.
class EmpyrealApiException implements Exception {
  EmpyrealApiException(this.code, this.message, {required this.area, this.statusCode});

  /// Worker error code (e.g. `rate_limited`, `incomplete`, `pdf_quota`),
  /// `network` when no reply arrived, or `http_<status>` for a non-JSON reply.
  final String code;
  final String message;
  final ApiArea area;
  final int? statusCode;

  bool get isNetwork => code == 'network';

  @override
  String toString() => 'EmpyrealApiException(${area.name}/$code, $statusCode): $message';
}

class AiImage {
  const AiImage({required this.mimeType, required this.bytes});
  final String mimeType;
  final Uint8List bytes;
}

/// Client for the shared Cloudflare Worker (empyreal-api): R2 storage,
/// OpenAI text/vision/images and Browser Run PDFs. Every call carries the
/// signed-in user's Firebase ID token; no AI keys live in the app.
class EmpyrealApi {
  EmpyrealApi._();
  static final EmpyrealApi instance = EmpyrealApi._();

  static const _app = 'bizdocx';
  String get _base => '${Env.empyrealApiUrl.replaceAll(RegExp(r'/+$'), '')}/v1/$_app';

  Future<Map<String, String>> _authHeaders() async {
    final token = await FirebaseAuth.instance.currentUser?.getIdToken();
    if (token == null) {
      throw EmpyrealApiException('unauthenticated', 'Not signed in', area: ApiArea.account);
    }
    return {'Authorization': 'Bearer $token'};
  }

  Future<http.Response> _send(
    ApiArea area,
    Future<http.Response> Function(Map<String, String> auth) call, {
    Duration timeout = const Duration(minutes: 5),
  }) async {
    final http.Response res;
    try {
      res = await call(await _authHeaders()).timeout(timeout);
    } on EmpyrealApiException {
      rethrow;
    } catch (e) {
      // No reply at all: offline, DNS, TLS, timeout.
      debugPrint('[EmpyrealApi] ${area.name} request failed: $e');
      throw EmpyrealApiException('network', '$e', area: area);
    }
    if (res.statusCode >= 200 && res.statusCode < 300) return res;

    try {
      final body = jsonDecode(res.body) as Map<String, dynamic>;
      throw EmpyrealApiException('${body['error'] ?? 'error'}', '${body['message'] ?? ''}',
          area: area, statusCode: res.statusCode);
    } on FormatException {
      // A reply that isn't ours (e.g. a Cloudflare error page).
      final snippet = res.body.length > 300 ? res.body.substring(0, 300) : res.body;
      debugPrint('[EmpyrealApi] ${area.name} HTTP ${res.statusCode}: $snippet');
      throw EmpyrealApiException('http_${res.statusCode}', 'Unexpected server reply',
          area: area, statusCode: res.statusCode);
    }
  }

  Map<String, String> _json(Map<String, String> auth) =>
      {...auth, 'Content-Type': 'application/json'};

  // ── AI ────────────────────────────────────────────────────────────────────

  /// Runs a prompt through OpenAI and returns its text.
  /// [smart] picks the stronger model; the Worker maps classes to model IDs.
  Future<String> generate({
    required String prompt,
    bool smart = false,
    bool json = false,
    int maxOutputTokens = 8192,
    String? effort,
    List<AiImage> images = const [],
  }) async {
    final res = await _send(ApiArea.ai, (auth) => http.post(
          Uri.parse('$_base/ai/generate'),
          headers: _json(auth),
          body: jsonEncode({
            'model': smart ? 'smart' : 'fast',
            'prompt': prompt,
            'json': json,
            'maxOutputTokens': maxOutputTokens,
            if (effort != null) 'effort': effort,
            if (images.isNotEmpty)
              'images': [
                for (final img in images) {'mimeType': img.mimeType, 'data': base64Encode(img.bytes)}
              ],
          }),
        ));
    final text = (jsonDecode(res.body) as Map<String, dynamic>)['text'] as String?;
    if (text == null || text.isEmpty) {
      throw EmpyrealApiException('empty', 'Empty AI response', area: ApiArea.ai);
    }
    return text;
  }

  /// Generates a PNG. [size] is `auto`, `1024x1024`, `1536x1024` or `1024x1536`;
  /// [quality] is `low`, `medium` or `high`.
  Future<Uint8List> generateImage({
    required String prompt,
    String size = 'auto',
    String quality = 'medium',
    bool transparent = false,
  }) async {
    final res = await _send(ApiArea.ai, (auth) => http.post(
          Uri.parse('$_base/ai/image'),
          headers: _json(auth),
          body: jsonEncode({
            'prompt': prompt,
            'size': size,
            'quality': quality,
            if (transparent) 'background': 'transparent',
          }),
        ));
    final data = (jsonDecode(res.body) as Map<String, dynamic>)['data'] as List?;
    final b64 = (data != null && data.isNotEmpty) ? (data.first as Map)['b64_json'] as String? : null;
    if (b64 == null) throw EmpyrealApiException('empty', 'No image returned', area: ApiArea.ai);
    return base64Decode(b64);
  }

  // ── PDF ───────────────────────────────────────────────────────────────────

  /// Renders HTML with Cloudflare Browser Run. Throws on quota limits or
  /// unsupported sizes (executive, continuous) so callers fall back.
  Future<Uint8List> renderPdf({required String html, required String paperSize}) async {
    final res = await _send(
      ApiArea.pdf,
      (auth) => http.post(
        Uri.parse('$_base/pdf'),
        headers: _json(auth),
        body: jsonEncode({'html': html, 'paperSize': paperSize}),
      ),
      timeout: const Duration(seconds: 60),
    );
    return res.bodyBytes;
  }

  // ── Storage ───────────────────────────────────────────────────────────────

  /// Uploads [file] to [path] and returns a long-lived download URL
  /// (like Firebase Storage's getDownloadURL()).
  Future<String> uploadFile({
    required String path,
    required File file,
    String contentType = 'application/octet-stream',
  }) async {
    final bytes = await file.readAsBytes();
    final res = await _send(ApiArea.storage, (auth) => http.put(
          Uri.parse('$_base/storage').replace(queryParameters: {'path': path}),
          headers: {...auth, 'Content-Type': contentType},
          body: bytes,
        ));
    return (jsonDecode(res.body) as Map<String, dynamic>)['url'] as String;
  }

  Future<void> deleteFile(String path) async {
    await _send(ApiArea.storage, (auth) => http.delete(
          Uri.parse('$_base/storage').replace(queryParameters: {'path': path}),
          headers: auth,
        ));
  }

  /// Deletes every file the signed-in user owns (account deletion).
  Future<void> deleteAllMyFiles() async {
    await _send(ApiArea.account, (auth) => http.delete(
          Uri.parse('$_base/storage/mine'),
          headers: auth,
        ));
  }

  /// The storage path inside a download URL this API returned, or null for
  /// any other URL (e.g. legacy Firebase Storage links).
  static String? pathFromUrl(String url) {
    final uri = Uri.tryParse(url);
    if (uri == null) return null;
    const marker = '/v1/$_app/files/';
    final i = uri.path.indexOf(marker);
    if (i < 0) return null;
    return Uri.decodeComponent(uri.path.substring(i + marker.length));
  }
}
