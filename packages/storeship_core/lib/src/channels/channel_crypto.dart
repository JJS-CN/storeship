import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:basic_utils/basic_utils.dart';
import 'package:convert/convert.dart';
import 'package:crypto/crypto.dart';
import 'package:dio/dio.dart';
import 'package:pointycastle/export.dart';

/// Cryptographic signing helpers for Xiaomi, OPPO, vivo, and Tencent markets.
class XiaomiCrypto {
  const XiaomiCrypto._();

  static Future<String> loadPublicKeyFromCerFile(File file) async {
    final certPem = await file.readAsString();
    final certificate = X509Utils.x509CertificateFromPem(certPem);
    final publicKeyHex =
        certificate.tbsCertificate!.subjectPublicKeyInfo.bytes!;
    final publicKeyDer = Uint8List.fromList(hex.decode(publicKeyHex));
    final publicKey = CryptoUtils.rsaPublicKeyFromDERBytes(publicKeyDer);
    return CryptoUtils.encodeRSAPublicKeyToPem(publicKey);
  }

  static String encodeSig(String publicPem, Map<String, dynamic> payload) {
    final publicKey = CryptoUtils.rsaPublicKeyFromPem(publicPem);
    final sourceBytes = utf8.encode(json.encode(payload));
    const maxLen = 117; // RSA-1024 PKCS1 block max payload
    final encryptedAll = <int>[];

    for (var offset = 0; offset < sourceBytes.length; offset += maxLen) {
      final end = (offset + maxLen < sourceBytes.length)
          ? offset + maxLen
          : sourceBytes.length;
      final chunk = sourceBytes.sublist(offset, end);
      encryptedAll.addAll(_rsaEncrypt(chunk, publicKey));
    }

    return encryptedAll
        .map((byte) => byte.toRadixString(16).padLeft(2, '0'))
        .join();
  }

  static Uint8List _rsaEncrypt(List<int> data, RSAPublicKey publicKey) {
    final cipher = PKCS1Encoding(RSAEngine())
      ..init(true, PublicKeyParameter<RSAPublicKey>(publicKey));
    return cipher.process(Uint8List.fromList(data));
  }
}

class OppoSigner {
  const OppoSigner._();

  static void sign(Map<String, dynamic> requestData, String clientSecret) {
    requestData.removeWhere((_, value) => value == null);
    final entries = requestData.entries.toList()
      ..sort((a, b) => a.key.compareTo(b.key));
    final signString =
        entries.map((e) => '${e.key}=${e.value}').join('&');
    final digest =
        Hmac(sha256, utf8.encode(clientSecret)).convert(utf8.encode(signString));
    requestData['api_sign'] = digest.toString().toLowerCase();
  }
}

class VivoSigner {
  const VivoSigner._();

  static void sign(Map<String, dynamic> requestData, String accessSecret) {
    final entries = requestData.entries
        .where((e) => e.key != 'file' && e.value != null)
        .toList()
      ..sort((a, b) => a.key.compareTo(b.key));
    final signString =
        entries.map((e) => '${e.key}=${e.value}').join('&');
    final digest =
        Hmac(sha256, utf8.encode(accessSecret)).convert(utf8.encode(signString));
    requestData['sign'] = digest.toString().toLowerCase();
  }
}

class TencentSigner {
  const TencentSigner._();

  static void sign(Map<String, dynamic> requestData, String secretKey) {
    final entries = requestData.entries
        .where((e) => e.value != null)
        .toList()
      ..sort((a, b) => a.key.compareTo(b.key));
    final signString =
        entries.map((e) => '${e.key}=${e.value}').join('&');
    final digest =
        Hmac(sha256, utf8.encode(secretKey)).convert(utf8.encode(signString));
    requestData['sign'] = digest.toString();
  }

  static Future<Map<String, String>> fetchAppInfoFromWeb(
    String packageName, {
    CancelToken? cancelToken,
  }) async {
    final dio = Dio(
      BaseOptions(
        headers: const <String, String>{
          'User-Agent':
              'Mozilla/5.0 (Windows NT 10.0; Win64; x64) AppleWebKit/537.36',
          'Accept':
              'text/html,application/xhtml+xml,application/xml;q=0.9,*/*;q=0.8',
        },
        connectTimeout: const Duration(seconds: 10),
        receiveTimeout: const Duration(seconds: 10),
      ),
    );
    final response = await dio.get<String>(
      'https://sj.qq.com/appdetail/$packageName',
      cancelToken: cancelToken,
    );
    if (response.statusCode != 200 || response.data == null) {
      return const <String, String>{};
    }
    final match = RegExp(
      r'<script id="__NEXT_DATA__"[^>]*>(.*?)</script>',
      dotAll: true,
      caseSensitive: false,
    ).firstMatch(response.data!);
    if (match == null) return const <String, String>{};
    try {
      final jsonData = jsonDecode(match.group(1)!) as Map<String, dynamic>;
      final appInfo = jsonData['props']['pageProps']['dynamicCardResponse']
          ['data']['components'][1]['data']['itemData'][0];
      final versionName = appInfo['version_name']?.toString() ?? '';
      final timestamp = int.tryParse(appInfo['update_time']?.toString() ?? '');
      final updateTime = timestamp != null
          ? DateTime.fromMillisecondsSinceEpoch(timestamp * 1000).toString()
          : '';
      return <String, String>{
        'versionName': versionName,
        'updateTime': updateTime,
      };
    } catch (_) {
      return const <String, String>{};
    }
  }

  static String stripHtml(String html) {
    return html
        .replaceAll(RegExp(r'<[^>]*>'), '')
        .replaceAll('&quot;', '"')
        .replaceAll('&amp;', '&')
        .trim();
  }
}
