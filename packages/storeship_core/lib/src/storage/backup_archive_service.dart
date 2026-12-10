import 'dart:convert';
import 'dart:io';

import 'package:archive/archive_io.dart';
import 'package:path/path.dart' as p;
import 'package:uuid/uuid.dart';
import 'package:yaml_writer/yaml_writer.dart';

import '../domain/project_config.dart';
import 'project_repository.dart';

const int kBackupFormatVersion = 1;

enum ConflictResolution {
  skip,
  overwrite,
  copy,
}

class ExportOptions {
  const ExportOptions({
    this.projectIds = const <String>[],
    this.includeSecrets = true,
    this.includeReleases = false,
  });

  /// Project IDs to export; if empty, exports all projects.
  final List<String> projectIds;
  final bool includeSecrets;
  final bool includeReleases;
}

class BackupProjectSummary {
  const BackupProjectSummary({
    required this.id,
    required this.name,
    required this.packageName,
  });

  final String id;
  final String name;
  final String packageName;

  factory BackupProjectSummary.fromJson(Map<String, dynamic> json) {
    return BackupProjectSummary(
      id: json['id']?.toString() ?? '',
      name: json['name']?.toString() ?? '',
      packageName: json['packageName']?.toString() ?? '',
    );
  }

  Map<String, dynamic> toJson() => <String, dynamic>{
        'id': id,
        'name': name,
        'packageName': packageName,
      };
}

class BackupManifest {
  const BackupManifest({
    required this.formatVersion,
    required this.exportedAt,
    required this.includesSecrets,
    required this.includesReleases,
    required this.projects,
  });

  final int formatVersion;
  final DateTime exportedAt;
  final bool includesSecrets;
  final bool includesReleases;
  final List<BackupProjectSummary> projects;

  factory BackupManifest.fromJson(Map<String, dynamic> json) {
    final rawList = json['projects'];
    final projects = <BackupProjectSummary>[];
    if (rawList is List) {
      for (final item in rawList) {
        if (item is Map) {
          projects.add(
            BackupProjectSummary.fromJson(Map<String, dynamic>.from(item)),
          );
        }
      }
    }
    return BackupManifest(
      formatVersion: (json['formatVersion'] as num?)?.toInt() ?? 1,
      exportedAt: DateTime.tryParse(json['exportedAt']?.toString() ?? '') ??
          DateTime.now().toUtc(),
      includesSecrets: json['includesSecrets'] == true,
      includesReleases: json['includesReleases'] == true,
      projects: List<BackupProjectSummary>.unmodifiable(projects),
    );
  }

  Map<String, dynamic> toJson() => <String, dynamic>{
        'formatVersion': formatVersion,
        'exportedAt': exportedAt.toUtc().toIso8601String(),
        'includesSecrets': includesSecrets,
        'includesReleases': includesReleases,
        'projects': projects.map((e) => e.toJson()).toList(growable: false),
      };
}

class ImportConflict {
  const ImportConflict({
    required this.incoming,
    required this.existing,
    required this.matchedById,
    required this.matchedByPackage,
  });

  final BackupProjectSummary incoming;
  final ProjectConfig existing;
  final bool matchedById;
  final bool matchedByPackage;
}

class ImportPreview {
  const ImportPreview({
    required this.manifest,
    required this.conflicts,
  });

  final BackupManifest manifest;
  final List<ImportConflict> conflicts;

  bool get hasConflicts => conflicts.isNotEmpty;
}

class ImportResult {
  const ImportResult({
    required this.importedIds,
    required this.skippedIds,
    required this.overwrittenIds,
    required this.copiedIds,
  });

  final List<String> importedIds;
  final List<String> skippedIds;
  final List<String> overwrittenIds;
  final List<String> copiedIds;
}

/// Self-describing `.zip` backup/restore service for StoreShip projects.
///
/// - Always excludes `runtime_cache.json` and heavy APK `artifacts/` directories.
/// - Validates archive paths against Zip Slip traversal before writing.
/// - Supports previewing conflicts and atomic overwrite/copy/skip strategies.
class BackupArchiveService {
  BackupArchiveService(this.repository);

  final ProjectRepository repository;

  /// Exports selected (or all) projects into a `.zip` file at [outputZipPath].
  Future<BackupManifest> exportArchive(
    String outputZipPath, {
    ExportOptions options = const ExportOptions(),
  }) async {
    final allProjects = repository.listProjects();
    final selected = options.projectIds.isEmpty
        ? allProjects
        : allProjects
            .where((p) => options.projectIds.contains(p.id))
            .toList(growable: false);

    if (selected.isEmpty) {
      throw StateError('No projects selected for export.');
    }

    final targetPath = outputZipPath.toLowerCase().endsWith('.zip')
        ? outputZipPath
        : '$outputZipPath.zip';
    await File(targetPath).parent.create(recursive: true);

    final manifest = BackupManifest(
      formatVersion: kBackupFormatVersion,
      exportedAt: DateTime.now().toUtc(),
      includesSecrets: options.includeSecrets,
      includesReleases: options.includeReleases,
      projects: selected
          .map(
            (proj) => BackupProjectSummary(
              id: proj.id,
              name: proj.name,
              packageName: proj.packageName,
            ),
          )
          .toList(growable: false),
    );

    final archive = Archive();

    // 1. manifest.json
    final manifestBytes = utf8.encode(
      const JsonEncoder.withIndent('  ').convert(manifest.toJson()),
    );
    archive.addFile(
      ArchiveFile('manifest.json', manifestBytes.length, manifestBytes),
    );

    // 2. Each selected project
    for (final proj in selected) {
      final exportProj = options.includeSecrets ? proj : _sanitizeProject(proj);
      final yamlBytes = utf8.encode(YamlWriter().write(exportProj.toJson()));
      archive.addFile(
        ArchiveFile(
          'projects/${proj.id}/project.yaml',
          yamlBytes.length,
          yamlBytes,
        ),
      );

      // Assets
      final assetsDir =
          Directory(repository.paths.projectAssetsDir(proj.id));
      if (await assetsDir.exists()) {
        final keystoreName = p.basename(proj.signing.keystoreFile);
        await for (final entity in assetsDir.list(recursive: true)) {
          if (entity is! File) continue;
          final rel = p.relative(entity.path, from: assetsDir.path);
          if (!options.includeSecrets &&
              keystoreName.isNotEmpty &&
              p.basename(entity.path) == keystoreName) {
            continue;
          }
          final bytes = await entity.readAsBytes();
          final entryName =
              p.posix.join('projects', proj.id, 'assets', _toPosix(rel));
          archive.addFile(ArchiveFile(entryName, bytes.length, bytes));
        }
      }

      // Optional release history (never includes heavy APK artifacts)
      if (options.includeReleases) {
        final relRoot = Directory(repository.paths.releasesDir(proj.id));
        if (await relRoot.exists()) {
          await for (final entity in relRoot.list(recursive: true)) {
            if (entity is! File) continue;
            final rel = p.relative(entity.path, from: relRoot.path);
            final parts = p.split(rel);
            if (parts.contains('artifacts')) continue;
            final bytes = await entity.readAsBytes();
            final entryName =
                p.posix.join('projects', proj.id, 'releases', _toPosix(rel));
            archive.addFile(ArchiveFile(entryName, bytes.length, bytes));
          }
        }
      }
    }

    final zipBytes = ZipEncoder().encode(archive);
    await File(targetPath).writeAsBytes(zipBytes, flush: true);
    return manifest;
  }

  /// Reads and validates a `.zip` archive without modifying local data.
  Future<ImportPreview> previewImport(String zipPath) async {
    final archive = await _decodeAndValidateArchive(zipPath);
    final manifest = _readManifest(archive);
    final existingProjects = repository.listProjects();

    final conflicts = <ImportConflict>[];
    for (final incoming in manifest.projects) {
      ProjectConfig? match;
      var byId = false;
      var byPkg = false;
      for (final existing in existingProjects) {
        if (existing.id == incoming.id) {
          match = existing;
          byId = true;
          byPkg = existing.packageName.isNotEmpty &&
              existing.packageName == incoming.packageName;
          break;
        }
        if (incoming.packageName.isNotEmpty &&
            existing.packageName == incoming.packageName) {
          match = existing;
          byPkg = true;
        }
      }
      if (match != null) {
        conflicts.add(
          ImportConflict(
            incoming: incoming,
            existing: match,
            matchedById: byId,
            matchedByPackage: byPkg,
          ),
        );
      }
    }

    return ImportPreview(manifest: manifest, conflicts: conflicts);
  }

  /// Imports projects from [zipPath] applying [onConflict] to colliding entries.
  Future<ImportResult> importArchive(
    String zipPath, {
    ConflictResolution onConflict = ConflictResolution.skip,
  }) async {
    final archive = await _decodeAndValidateArchive(zipPath);
    final preview = await previewImport(zipPath);
    final conflictByIncomingId = <String, ImportConflict>{
      for (final c in preview.conflicts) c.incoming.id: c,
    };

    final importedIds = <String>[];
    final skippedIds = <String>[];
    final overwrittenIds = <String>[];
    final copiedIds = <String>[];

    final stagingRoot = await Directory.systemTemp.createTemp('storeship_imp_');
    try {
      // Extract archive safely into staging directory first.
      for (final entry in archive) {
        if (!entry.isFile) continue;
        final dst = File(p.join(stagingRoot.path, entry.name));
        await dst.parent.create(recursive: true);
        await dst.writeAsBytes(entry.content as List<int>, flush: true);
      }

      for (final summary in preview.manifest.projects) {
        final stagedProjectDir =
            Directory(p.join(stagingRoot.path, 'projects', summary.id));
        if (!await stagedProjectDir.exists()) continue;

        final conflict = conflictByIncomingId[summary.id];
        if (conflict != null && onConflict == ConflictResolution.skip) {
          skippedIds.add(summary.id);
          continue;
        }

        if (conflict != null && onConflict == ConflictResolution.copy) {
          final newId = const Uuid().v4();
          final targetDir = Directory(repository.paths.projectDir(newId));
          await _copyDirectory(stagedProjectDir, targetDir);
          final loaded = repository.getProject(newId);
          if (loaded != null) {
            await repository.saveProject(
              loaded.copyWith(id: newId, name: '${loaded.name} (导入副本)'),
            );
          }
          copiedIds.add(newId);
          continue;
        }

        final targetId = conflict != null ? conflict.existing.id : summary.id;
        final targetDir = Directory(repository.paths.projectDir(targetId));
        if (await targetDir.exists()) {
          await targetDir.delete(recursive: true);
        }
        await _copyDirectory(stagedProjectDir, targetDir);
        if (targetId != summary.id) {
          final loaded = repository.getProject(targetId);
          if (loaded != null) {
            await repository.saveProject(loaded.copyWith(id: targetId));
          }
        }
        if (conflict != null) {
          overwrittenIds.add(targetId);
        } else {
          importedIds.add(targetId);
        }
      }
    } finally {
      if (await stagingRoot.exists()) {
        await stagingRoot.delete(recursive: true);
      }
    }

    return ImportResult(
      importedIds: importedIds,
      skippedIds: skippedIds,
      overwrittenIds: overwrittenIds,
      copiedIds: copiedIds,
    );
  }

  Future<Archive> _decodeAndValidateArchive(String zipPath) async {
    final file = File(zipPath);
    if (!await file.exists()) {
      throw FileSystemException('Backup archive not found', zipPath);
    }
    final bytes = await file.readAsBytes();
    final archive = ZipDecoder().decodeBytes(bytes);
    for (final entry in archive) {
      final normalized = p.posix.normalize(entry.name);
      if (p.posix.isAbsolute(normalized) ||
          normalized.startsWith('../') ||
          normalized == '..') {
        throw FormatException('Unsafe path in archive: ${entry.name}');
      }
    }
    return archive;
  }

  BackupManifest _readManifest(Archive archive) {
    final manifestFile = archive.findFile('manifest.json');
    if (manifestFile == null) {
      throw const FormatException(
        'Invalid StoreShip backup: missing manifest.json',
      );
    }
    final raw = utf8.decode(manifestFile.content as List<int>);
    final decoded = jsonDecode(raw);
    if (decoded is! Map) {
      throw const FormatException('Invalid manifest.json format');
    }
    final manifest =
        BackupManifest.fromJson(Map<String, dynamic>.from(decoded));
    if (manifest.formatVersion > kBackupFormatVersion) {
      throw FormatException(
        'Unsupported backup formatVersion: ${manifest.formatVersion}',
      );
    }
    return manifest;
  }

  ProjectConfig _sanitizeProject(ProjectConfig project) {
    final sanitizedChannels = project.channels.map(
      (id, entry) => MapEntry(
        id,
        entry.copyWith(credentials: const <String, String>{}),
      ),
    );
    return project.copyWith(
      signing: project.signing.sanitized(),
      channels: sanitizedChannels,
    );
  }

  Future<void> _copyDirectory(Directory source, Directory destination) async {
    await destination.create(recursive: true);
    await for (final entity in source.list(recursive: true)) {
      final rel = p.relative(entity.path, from: source.path);
      final targetPath = p.join(destination.path, rel);
      if (entity is Directory) {
        await Directory(targetPath).create(recursive: true);
      } else if (entity is File) {
        await File(targetPath).parent.create(recursive: true);
        await entity.copy(targetPath);
      }
    }
  }

  String _toPosix(String relativePath) =>
      p.posix.joinAll(p.split(relativePath));
}
