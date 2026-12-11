import 'dart:io';
import 'dart:math';

import 'package:archive/archive_io.dart';
import 'package:dio/dio.dart';
import 'package:image/image.dart' as img;
import 'package:path/path.dart' as p;
import 'package:storeship_core/storeship_core.dart';
import 'package:test/test.dart';

class _FakeSuccessPlugin extends ChannelPlugin {
  const _FakeSuccessPlugin(this._id);
  final String _id;

  @override
  String get id => _id;
  @override
  String get displayName => 'Fake $_id';
  @override
  String get docsUrl => '';
  @override
  List<ChannelFieldSchema> get fieldSchemas => const <ChannelFieldSchema>[];

  @override
  Future<OnlineStatusSnapshot> queryOnlineStatus({
    required ProjectConfig project,
    required String projectDir,
    required ChannelEntry entry,
    required ChannelTokenStore tokenStore,
    int? referenceVersionCode,
    CancelToken? cancelToken,
  }) async =>
      OnlineStatusSnapshot(
        channelId: id,
        queryState: QueryState.success,
        auditStatus: AuditStatus.approved,
      );

  @override
  Future<String> publish(ChannelExecutionContext ctx) async {
    ctx.reporter.reportUpload(
      ChannelPhase.uploadingApk,
      sent: 150,
      total: 100, // intentionally out-of-bounds to test clamping
    );
    return 'ok-receipt';
  }
}

class _FakeErrorPlugin extends ChannelPlugin {
  const _FakeErrorPlugin(this._id);
  final String _id;

  @override
  String get id => _id;
  @override
  String get displayName => 'Broken $_id';
  @override
  String get docsUrl => '';
  @override
  List<ChannelFieldSchema> get fieldSchemas => const <ChannelFieldSchema>[];

  @override
  Future<OnlineStatusSnapshot> queryOnlineStatus({
    required ProjectConfig project,
    required String projectDir,
    required ChannelEntry entry,
    required ChannelTokenStore tokenStore,
    int? referenceVersionCode,
    CancelToken? cancelToken,
  }) async =>
      throw StateError('boom');

  @override
  Future<String> publish(ChannelExecutionContext ctx) async {
    // Throws a Dart Error (not Exception) to verify worker pool fault isolation.
    throw StateError('simulated fatal error');
  }
}

class _FakeToolchain extends ApkToolchain {
  _FakeToolchain() : super(ToolLocator());

  @override
  Future<bool> isZipAligned(String apkPath) async => true;

  @override
  Future<bool> isApkSigned(String apkPath) async => true;

  @override
  Future<Map<String, String>> generateChannelApks({
    required String inputApkPath,
    required List<String> channels,
    required String outDir,
  }) async {
    await Directory(outDir).create(recursive: true);
    final result = <String, String>{};
    for (final ch in channels) {
      final path = p.join(outDir, 'app_$ch.apk');
      await File(inputApkPath).copy(path);
      result[ch] = path;
    }
    return result;
  }
}

void main() {
  late Directory tempDir;
  late ProjectRepository repo;

  setUp(() async {
    tempDir = await Directory.systemTemp.createTemp('storeship_test_');
    repo = ProjectRepository(paths: StoreShipPaths(rootDir: tempDir.path));
  });

  tearDown(() async {
    if (await tempDir.exists()) {
      await tempDir.delete(recursive: true);
    }
  });

  test('ProjectConfig.create enforces valid name and Android packageName', () {
    expect(
      () => ProjectConfig.create(name: '', packageName: 'com.demo.app'),
      throwsArgumentError,
    );
    expect(
      () => ProjectConfig.create(name: 'Demo', packageName: 'invalid'),
      throwsArgumentError,
    );
    final valid = ProjectConfig.create(
      name: 'Demo',
      packageName: 'com.demo.app_1',
    );
    expect(valid.packageName, 'com.demo.app_1');
  });

  test('ProjectConfig preserves draft channels and resolves env vars', () async {
    final project = ProjectConfig.create(
      name: 'Demo App',
      packageName: 'com.demo.app',
    )
        .copyWith(
          signing: const SigningConfig(
            keystoreFile: 'assets/demo.jks',
            keyAlias: 'release',
            storePassword: r'${TEST_STORE_PASS}',
            keyPassword: 'plain',
          ),
        )
        .withChannel(
          'huawei',
          const ChannelEntry(
            enabled: true,
            // Draft: clientSecret intentionally missing
            credentials: <String, String>{'appId': '12345'},
          ),
        );

    await repo.saveProject(project);
    final loaded = repo.getProject(project.id);
    expect(loaded, isNotNull);
    expect(loaded!.name, 'Demo App');
    expect(loaded.channelFor('huawei').enabled, isTrue);
    expect(loaded.channelFor('huawei').value('appId'), '12345');
    expect(
      loaded.signing.resolvedStorePassword(<String, String>{
        'TEST_STORE_PASS': 's3cr3t',
      }),
      's3cr3t',
    );
  });

  test('BackupArchiveService exports cleanly and handles conflicts', () async {
    final project = ProjectConfig.create(
      name: 'Backup App',
      packageName: 'com.backup.app',
    )
        .copyWith(
          signing: const SigningConfig(
            keystoreFile: 'assets/key.jks',
            keyAlias: 'alias',
            storePassword: 'pwd',
            keyPassword: 'pwd',
          ),
        )
        .withChannel(
          'xiaomi',
          const ChannelEntry(
            enabled: true,
            credentials: <String, String>{'userName': 'dev@mi.com'},
          ),
        );
    await repo.saveProject(project);

    // Create dummy keystore + runtime cache (cache must NOT be exported).
    final ksFile = File(repo.paths.resolveProjectPath(project.id, 'assets/key.jks'));
    await ksFile.parent.create(recursive: true);
    await ksFile.writeAsString('dummy-keystore');
    await repo.saveChannelToken(
      project.id,
      'huawei',
      const ChannelTokenCache(accessToken: 'tok', expireAtMs: 9999999999999),
    );

    final backupService = BackupArchiveService(repo);
    final zipPath = p.join(tempDir.path, 'export_sanitized.zip');
    final manifest = await backupService.exportArchive(
      zipPath,
      options: const ExportOptions(includeSecrets: false),
    );
    expect(manifest.projects.length, 1);
    expect(manifest.includesSecrets, isFalse);

    // Inspect archive to ensure runtime_cache.json and keystore are excluded.
    final archive = ZipDecoder().decodeBytes(await File(zipPath).readAsBytes());
    final names = archive.map((f) => f.name).toList();
    expect(names.any((n) => n.contains('runtime_cache.json')), isFalse);
    expect(names.any((n) => n.endsWith('key.jks')), isFalse);

    // Preview detects conflict with existing project.
    final preview = await backupService.previewImport(zipPath);
    expect(preview.hasConflicts, isTrue);

    // Import as copy creates a second project.
    final copyRes = await backupService.importArchive(
      zipPath,
      onConflict: ConflictResolution.copy,
    );
    expect(copyRes.copiedIds.length, 1);
    expect(repo.listProjects().length, 2);
  });

  test('PublishPipeline isolates per-channel Error and never deletes source APK',
      () async {
    final project = ProjectConfig.create(
      name: 'Pipe App',
      packageName: 'com.pipe.app',
    )
        .withChannel('ok_ch', const ChannelEntry(enabled: true))
        .withChannel('bad_ch', const ChannelEntry(enabled: true));
    await repo.saveProject(project);

    final sourceApk = File(p.join(tempDir.path, 'original.apk'));
    await sourceApk.writeAsBytes(List<int>.filled(1024, 7));

    final now = DateTime.now().toUtc();
    final release = ReleaseRecord(
      versionCode: 100,
      versionName: '1.0.0',
      createdAt: now,
      updatedAt: now,
      apk: ApkMetadata(
        sourcePath: sourceApk.path,
        packageName: 'com.pipe.app',
        versionName: '1.0.0',
        versionCode: 100,
      ),
      notes: const ReleaseNotes(updateDesc: 'Fix bugs'),
    );
    await repo.saveRelease(project.id, release);

    final pipeline = PublishPipeline(
      repository: repo,
      registry: ChannelRegistry(
        plugins: const <ChannelPlugin>[
          _FakeSuccessPlugin('ok_ch'),
          _FakeErrorPlugin('bad_ch'),
        ],
      ),
      toolchain: _FakeToolchain(),
    );

    final ctx = PublishContext(
      project: project,
      projectDir: repo.paths.projectDir(project.id),
      release: release,
      releaseDir: repo.paths.releaseDir(project.id, 100),
      mode: PublishMode.publish,
      targetChannels: const <String>['ok_ch', 'bad_ch'],
      concurrency: 2,
      outputDir: p.join(tempDir.path, 'out'),
      outputNamingTemplate: '{name}_{versionName}_{channel}.apk',
    );

    final events = await pipeline.run(ctx).toList();
    final finished = events.whereType<PipelineFinishedEvent>().single;

    expect(finished.succeededChannels, <String>['ok_ch']);
    expect(finished.failedChannels, <String>['bad_ch']);
    expect(await sourceApk.exists(), isTrue);

    // Progress was clamped to <= 1.0
    final uploads = events
        .whereType<ChannelProgressEvent>()
        .where((e) => e.channelId == 'ok_ch' && e.progress != null);
    expect(uploads.every((e) => e.progress! <= 1.0), isTrue);

    // Persisted release record tracks per-channel status for retryFailed.
    final persisted = repo.getRelease(project.id, 100)!;
    expect(
      persisted.channelResults['ok_ch']?.status,
      ChannelReleaseStatus.submitted,
    );
    expect(
      persisted.channelResults['bad_ch']?.status,
      ChannelReleaseStatus.failed,
    );
    expect(persisted.failedChannelIds, <String>['bad_ch']);
  });

  test('PreflightChecker validates release notes and 3..5 screenshots', () async {
    final project = ProjectConfig.create(
      name: 'Notes App',
      packageName: 'com.notes.app',
    ).withChannel('huawei', const ChannelEntry(
      enabled: true,
      credentials: <String, String>{
        'appId': '1',
        'clientId': '2',
        'clientSecret': '3',
      },
    ));
    await repo.saveProject(project);

    final apk = File(p.join(tempDir.path, 'app.apk'));
    await apk.writeAsBytes(List<int>.filled(64, 1));

    final checker = PreflightChecker(
      paths: repo.paths,
      registry: ChannelRegistry(),
    );
    final now = DateTime.now().toUtc();

    PublishContext makeCtx(ReleaseNotes notes) => PublishContext(
          project: project,
          projectDir: repo.paths.projectDir(project.id),
          release: ReleaseRecord(
            versionCode: 10,
            versionName: '1.0',
            createdAt: now,
            updatedAt: now,
            apk: ApkMetadata(sourcePath: apk.path, packageName: 'com.notes.app'),
            notes: notes,
          ),
          releaseDir: repo.paths.releaseDir(project.id, 10),
          mode: PublishMode.publish,
          targetChannels: const <String>['huawei'],
          concurrency: 2,
          outputDir: '',
          outputNamingTemplate: '{name}.apk',
        );

    // Empty updateDesc -> error
    expect(
      checker.checkRun(context: makeCtx(const ReleaseNotes())).hasErrors,
      isTrue,
    );
    // 2 screenshots -> error
    expect(
      checker
          .checkRun(
            context: makeCtx(
              const ReleaseNotes(
                updateDesc: 'v1',
                screenshots: <String>['a.png', 'b.png'],
              ),
            ),
          )
          .hasErrors,
      isTrue,
    );
    // 3 screenshots + non-empty updateDesc -> valid
    expect(
      checker
          .checkRun(
            context: makeCtx(
              const ReleaseNotes(
                updateDesc: '修复已知问题',
                screenshots: <String>['1.png', '2.png', '3.png'],
              ),
            ),
          )
          .hasErrors,
      isFalse,
    );
  });

  test('ImageProcessor compresses >1MB screenshot and generates 5 logo sizes',
      () async {
    // Generate a real high-entropy PNG > 1MB
    final rng = Random(42);
    final big = img.Image(width: 1200, height: 1200);
    for (var y = 0; y < big.height; y++) {
      for (var x = 0; x < big.width; x++) {
        big.setPixelRgba(x, y, rng.nextInt(256), rng.nextInt(256), rng.nextInt(256), 255);
      }
    }
    final shotFile = File(p.join(tempDir.path, 'huge_shot.png'));
    await shotFile.writeAsBytes(img.encodePng(big));
    expect(await shotFile.length(), greaterThan(1024 * 1024));

    final compressed = await ImageProcessor.compressIfNeeded(
      shotFile,
      targetSizeKb: 512,
    );
    expect(await compressed.length(), lessThanOrEqualTo(512 * 1024));

    // Generate 5 logo sizes
    final logo = img.Image(width: 256, height: 256);
    final logoFile = File(p.join(tempDir.path, 'icon.png'));
    await logoFile.writeAsBytes(img.encodePng(logo));
    final generated = await ImageProcessor.generateLogoSizes(
      sourceFile: logoFile,
      targetDir: p.join(tempDir.path, 'logos'),
    );
    expect(generated.keys, containsAll(<int>[144, 192, 216, 256, 512]));
    for (final path in generated.values) {
      expect(await File(path).exists(), isTrue);
    }
  });

  test('ProjectStatusChangeReport detects partial approval, allApproved, and alerts',
      () {
    final project = ProjectConfig.create(
      name: 'Demo',
      packageName: 'com.demo.app',
    );
    final registry = ChannelRegistry();
    final monitored = const <String>['huawei', 'xiaomi'];

    final prev = <String, OnlineStatusSnapshot>{
      'huawei': const OnlineStatusSnapshot(
        channelId: 'huawei',
        queryState: QueryState.success,
        auditStatus: AuditStatus.auditing,
        versionName: '2.0.0',
      ),
      'xiaomi': const OnlineStatusSnapshot(
        channelId: 'xiaomi',
        queryState: QueryState.success,
        auditStatus: AuditStatus.auditing,
        versionName: '2.0.0',
      ),
    };

    // No change -> null
    expect(
      ProjectStatusChangeReport.diff(
        project: project,
        registry: registry,
        monitoredChannelIds: monitored,
        previous: prev,
        current: prev,
      ),
      isNull,
    );

    // Partial approval
    final partial = <String, OnlineStatusSnapshot>{
      'huawei': const OnlineStatusSnapshot(
        channelId: 'huawei',
        queryState: QueryState.success,
        auditStatus: AuditStatus.approved,
        onShelfVersionName: '2.0.0',
      ),
      'xiaomi': prev['xiaomi']!,
    };
    final partialReport = ProjectStatusChangeReport.diff(
      project: project,
      registry: registry,
      monitoredChannelIds: monitored,
      previous: prev,
      current: partial,
    )!;
    expect(partialReport.allApproved, isFalse);
    expect(partialReport.approvedCount, 1);
    expect(partialReport.auditingCount, 1);
    expect(partialReport.hasAlert, isFalse);

    // All approved
    final allDone = <String, OnlineStatusSnapshot>{
      'huawei': partial['huawei']!,
      'xiaomi': const OnlineStatusSnapshot(
        channelId: 'xiaomi',
        queryState: QueryState.success,
        auditStatus: AuditStatus.approved,
        onShelfVersionName: '2.0.0',
      ),
    };
    final allDoneReport = ProjectStatusChangeReport.diff(
      project: project,
      registry: registry,
      monitoredChannelIds: monitored,
      previous: partial,
      current: allDone,
    )!;
    expect(allDoneReport.allApproved, isTrue);
    expect(allDoneReport.title, contains('全部渠道审核通过 (2/2)'));

    // Off-shelf alert
    final offShelf = <String, OnlineStatusSnapshot>{
      'huawei': const OnlineStatusSnapshot(
        channelId: 'huawei',
        queryState: QueryState.success,
        auditStatus: AuditStatus.offShelf,
        message: '应用已下架',
      ),
      'xiaomi': allDone['xiaomi']!,
    };
    final alertReport = ProjectStatusChangeReport.diff(
      project: project,
      registry: registry,
      monitoredChannelIds: monitored,
      previous: allDone,
      current: offShelf,
    )!;
    expect(alertReport.hasAlert, isTrue);
    expect(alertReport.allApproved, isFalse);
    expect(alertReport.title, contains('审核异常提醒'));
  });
}
