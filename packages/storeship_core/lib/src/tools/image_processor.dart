import 'dart:io';

import 'package:image/image.dart' as img;
import 'package:path/path.dart' as p;

/// Pure Dart image utilities for store screenshots and multi-size app icons.
class ImageProcessor {
  const ImageProcessor._();

  /// Compresses [sourceFile] to be at or below [targetSizeKb] (default 1024KB).
  /// Writes to [outputPath] if provided, otherwise overwrites [sourceFile].
  static Future<File> compressIfNeeded(
    File sourceFile, {
    int targetSizeKb = 1024,
    String? outputPath,
    int minQuality = 20,
    int maxQuality = 95,
    int maxWidth = 1920,
    int maxHeight = 1080,
  }) async {
    final targetBytes = targetSizeKb * 1024;
    if (await sourceFile.length() <= targetBytes) {
      if (outputPath != null && outputPath != sourceFile.path) {
        await File(outputPath).parent.create(recursive: true);
        return sourceFile.copy(outputPath);
      }
      return sourceFile;
    }

    final bytes = await sourceFile.readAsBytes();
    final decoded = img.decodeImage(bytes);
    if (decoded == null) return sourceFile;

    var resized = decoded;
    if (decoded.width > maxWidth || decoded.height > maxHeight) {
      resized = img.copyResize(
        decoded,
        width: decoded.width > maxWidth ? maxWidth : null,
        height: decoded.height > maxHeight ? maxHeight : null,
      );
    }

    List<int>? bestBytes;
    var low = minQuality;
    var high = maxQuality;
    while (low <= high) {
      final mid = (low + high) ~/ 2;
      final encoded = img.encodeJpg(resized, quality: mid);
      if (encoded.length <= targetBytes) {
        bestBytes = encoded;
        low = mid + 1;
      } else {
        high = mid - 1;
      }
    }
    bestBytes ??= img.encodeJpg(resized, quality: minQuality);

    final targetFile = File(outputPath ?? sourceFile.path);
    await targetFile.parent.create(recursive: true);
    await targetFile.writeAsBytes(bestBytes, flush: true);
    return targetFile;
  }

  /// Generates standard store icon sizes (`icon_<size>.png`) inside [targetDir].
  static Future<Map<int, String>> generateLogoSizes({
    required File sourceFile,
    required String targetDir,
    List<int> sizes = const <int>[144, 192, 216, 256, 512],
  }) async {
    final dir = Directory(targetDir);
    await dir.create(recursive: true);

    final bytes = await sourceFile.readAsBytes();
    final original = img.decodeImage(bytes);
    if (original == null) return const <int, String>{};

    final output = <int, String>{};
    for (final size in sizes) {
      final resized = img.copyResize(
        original,
        width: size,
        height: size,
        interpolation: img.Interpolation.linear,
      );
      final outPath = p.join(dir.path, 'icon_$size.png');
      await File(outPath).writeAsBytes(img.encodePng(resized), flush: true);
      output[size] = outPath;
    }
    return output;
  }
}
