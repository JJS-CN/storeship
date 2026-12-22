import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:dio/dio.dart';
import 'package:path/path.dart' as p;
import 'package:storeship_core/storeship_core.dart';
import 'package:storeship_mcp/storeship_mcp.dart';
import 'package:test/test.dart';

enum _FakeBehavior { success, error, slowCancel }

class _FakePlugin extends ChannelPlugin {
  _FakePlugin(
    this.id, {
    this.behavior = _FakeBehavior.success,
    this.errorMessage = 'boom',
    this.auditStatus = AuditStatus.approved,
    this.message = '',
    this.publishCounter,
  });

  @override
  final String id;
  final _FakeBehavior behavior;
  final String errorMessage;
  @override
  List<ChannelFieldSchema> get fieldSchemas => const <ChannelFieldSchema>[];
  final AuditStatus auditStatus;
  final String message;
  final List<String>? publishCounter;
  final Completer<void> started = Completer<void>();

  @override
  String get displayName => 'Fake $id';

  @override
  String get docsUrl => 'https://example.invalid/$id';

  @override
  Future<OnlineStatusSnapshot> queryOnlineStatus({
    required ProjectConfig project,
    required String projectDir,
    required ChannelEntry entry,
    required ChannelTokenStore tokenStore,
    int? referenceVersionCode,
    CancelToken? cancelToken,
  }) async {
    return OnlineStatusSnapshot(
      channelId: id,
      queryState: QueryState.success,
      auditStatus: auditStatus,
      versionName: '1.0.0',
      onShelfVersionName: '1.0.0',
      onShelfVersionCode: 1,
      message: message,
      queriedAtMs: DateTime.now().millisecondsSinceEpoch,
    );
  }

  @override
  Future<String> publish(ChannelExecutionContext ctx) async {
    publishCounter?.add(id);
    switch (behavior) {
      case _FakeBehavior.success:
        ctx.reporter.reportUpload(
          ChannelPhase.uploadingApk,
          sent: 100,
          total: 100,
        );
        return 'receipt-$id';
      case _FakeBehavior.error:
        throw StateError(errorMessage);
      case _FakeBehavior.slowCancel:
        if (!started.isCompleted) started.complete();
        await ctx.cancelToken.whenCancel;
        throw ChannelException(
          channelId: id,
          type: ChannelErrorType.cancelled,
          message: '任务已取消',
        );
    }
  }
}

class _FakeToolchain extends ApkToolchain {
  _FakeToolchain(this.metadata) : super(ToolLocator());

  final ApkMetadata metadata;
  final List<String> generatedChannels = <String>[];

  @override
  Future<ApkMetadata> inspectApk(
    String apkPath, {
    String? iconOutputPath,
  }) async {
    return metadata.copyWith(sourcePath: apkPath);
  }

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
    for (final channel in channels) {
      generatedChannels.add(channel);
      final path = p.join(outDir, 'app_$channel.apk');
      await File(inputApkPath).copy(path);
      result[channel] = path;
    }
    return result;
  }
}

class _Harness {
  _Harness({
    required this.tempDir,
    required this.repo,
    required this.service,
    required this.server,
  });

  final Directory tempDir;
  final ProjectRepository repo;
  final StoreshipMcpService service;
  final StoreshipMcpServer server;
  final List<Map<String, dynamic>> messages = <Map<String, dynamic>>[];
  int _nextId = 0;

  void write(String line) {
    messages.add(
      Map<String, dynamic>.from(jsonDecode(line) as Map),
    );
  }

  Future<Map<String, dynamic>> rpc(
    String method,
    Object? params, {
    bool notification = false,
  }) async {
    final id = notification ? null : ++_nextId;
    final message = <String, dynamic>{
      'jsonrpc': '2.0',
      'method': method,
      if (params != null) 'params': params,
      if (!notification) 'id': id,
    };
    await server.handleLine(jsonEncode(message), write);
    if (notification) return const <String, dynamic>{};
    for (final entry in messages.reversed) {
      if (entry['id'] == id && !entry.containsKey('method')) {
        return entry;
      }
    }
    throw StateError('No response for request $method');
  }

  Future<Map<String, dynamic>> tool(
    String name,
    Map<String, dynamic> args, {
    Object? progressToken,
  }) async {
    final response = await rpc('tools/call', <String, dynamic>{
      'name': name,
      'arguments': args,
      if (progressToken != null)
        '_meta': <String, dynamic>{'progressToken': progressToken},
    });
    final result = Map<String, dynamic>.from(response['result'] as Map);
    return <String, dynamic>{
      'isError': result['isError'],
      'data': result['structuredContent'],
      'text': (result['content'] as List).first['text'],
    };
  }

  Future<Map<String, dynamic>> callAndExpectSuccess(
    String name,
    Map<String, dynamic> args, {
    Object? progressToken,
  }) async {
    final res = await tool(name, args, progressToken: progressToken);
    expect(res['isError'], isFalse, reason: '${res['data']}');
    return Map<String, dynamic>.from(res['data'] as Map);
  }

  Future<Map<String, dynamic>> callAndExpectError(
    String name,
    Map<String, dynamic> args, {
    String? code,
  }) async {
    final res = await tool(name, args);
    expect(res['isError'], isTrue, reason: 'expected tool error');
    final data = Map<String, dynamic>.from(res['data'] as Map);
    final error = Map<String, dynamic>.from(data['error'] as Map);
    if (code != null) {
      expect(error['code'], code, reason: '${res['data']}');
    }
    return error;
  }
}

void main() {
  late Directory tempDir;
  late ProjectRepository repo;

  Future<_Harness> createHarness({
    required List<ChannelPlugin> pluginList,
    ApkMetadata? metadata,
    Future<DoctorReport> Function(AppSettings)? doctorRunner,
  }) async {
    final hRepo =
        ProjectRepository(paths: StoreShipPaths(rootDir: tempDir.path));
    final tc = _FakeToolchain(
      metadata ??
          const ApkMetadata(
            packageName: 'com.demo.app',
            versionName: '1.0.0',
            versionCode: 10,
            label: 'Demo',
            sha256: 'abc123',
            fileSize: 1024,
            abis: <String>['arm64-v8a'],
            iconMd5: 'icon-md5',
          ),
    );
    final svc = StoreshipMcpService(
      repository: hRepo,
      registry: ChannelRegistry(plugins: pluginList),
      toolchainFactory: (_) => tc,
      doctorRunner: doctorRunner,
    );
    return _Harness(
      tempDir: tempDir,
      repo: hRepo,
      service: svc,
      server: StoreshipMcpServer(svc),
    );
  }

  Future<File> writeApk(String name) async {
    final file = File(p.join(tempDir.path, name));
    await file.writeAsBytes(List<int>.filled(256, 7));
    return file;
  }

  setUp(() async {
    tempDir = await Directory.systemTemp.createTemp('storeship_mcp_test_');
    repo = ProjectRepository(paths: StoreShipPaths(rootDir: tempDir.path));
  });

  tearDown(() async {
    if (await tempDir.exists()) {
      await tempDir.delete(recursive: true);
    }
  });

  group('MCP protocol', () {
    test('initialize, tools/list and unknown method/tool semantics', () async {
      final h = await createHarness(pluginList: <ChannelPlugin>[]);
      final init = await h.rpc('initialize', <String, dynamic>{
        'protocolVersion': '2025-03-26',
        'capabilities': <String, dynamic>{},
        'clientInfo': <String, dynamic>{'name': 'test', 'version': '1'},
      });
      expect(init['result']['protocolVersion'], '2025-03-26');
      expect(init['result']['capabilities']['tools'], isNotNull);
      expect(init['result']['serverInfo']['name'], 'storeship-mcp');

      final list = await h.rpc('tools/list', null);
      final tools = (list['result']['tools'] as List)
          .map((e) => (e as Map)['name'])
          .toList();
      expect(
        tools,
        containsAll(<String>[
          'doctor',
          'projects_list',
          'projects_get',
          'apk_inspect',
          'preflight_check',
          'status_query',
          'package_channels',
          'publish',
          'job_status',
          'job_cancel',
          'releases_list',
          'releases_get',
        ]),
      );
      expect(tools.length, 12);

      final unknownMethod = await h.rpc('does/not/exist', null);
      expect(unknownMethod['error']['code'], -32601);

      final unknownTool = await h.rpc('tools/call', <String, dynamic>{
        'name': 'nope',
        'arguments': <String, dynamic>{},
      });
      expect(unknownTool['error']['code'], -32602);

      await h.server.handleLine('{not json', h.write);
      final parseError = h.messages.last;
      expect(parseError['error']['code'], -32700);
    });
  });

  group('input validation', () {
    test('schema and semantic validation', () async {
      final h = await createHarness(pluginList: <ChannelPlugin>[
        _FakePlugin('go'),
      ]);
      final apk = await writeApk('app.apk');

      final missingProject =
          await h.callAndExpectError('projects_get', <String, dynamic>{});
      expect(missingProject['code'], 'invalid_input');

      final extraArg = await h.callAndExpectError(
        'projects_list',
        <String, dynamic>{'unknown': true},
      );
      expect(extraArg['code'], 'invalid_input');

      final notFound = await h.callAndExpectError(
        'projects_get',
        <String, dynamic>{'project': 'missing'},
      );
      expect(notFound['code'], 'project_not_found');

      final missingApk = await h.callAndExpectError(
        'apk_inspect',
        <String, dynamic>{'apkPath': p.join(tempDir.path, 'nope.apk')},
      );
      expect(missingApk['code'], 'invalid_input');

      final badChannel = await h.callAndExpectError(
        'status_query',
        <String, dynamic>{
          'project': 'missing',
          'channels': <String>['nope']
        },
      );
      expect(badChannel['code'], 'project_not_found');

      final project = ProjectConfig.create(
        name: 'Demo',
        packageName: 'com.demo.app',
      );
      await h.repo.saveProject(project);

      final badChannel2 = await h.callAndExpectError(
        'status_query',
        <String, dynamic>{
          'project': project.id,
          'channels': <String>['nope'],
        },
      );
      expect(badChannel2['code'], 'invalid_input');

      final preflightMissingTarget = await h.callAndExpectError(
        'preflight_check',
        <String, dynamic>{'project': project.id},
      );
      expect(preflightMissingTarget['code'], 'invalid_input');
      expect(preflightMissingTarget['message'], contains('versionCode'));

      final preflightBoth = await h.callAndExpectError(
        'preflight_check',
        <String, dynamic>{
          'project': project.id,
          'apkPath': apk.path,
          'versionCode': 1,
        },
      );
      expect(preflightBoth['code'], 'invalid_input');

      final badMode = await h.callAndExpectError(
        'publish',
        <String, dynamic>{
          'project': project.id,
          'apkPath': apk.path,
          'mode': 'package_only',
        },
      );
      expect(badMode['code'], 'invalid_input');

      final noConfirm = await h.callAndExpectError(
        'publish',
        <String, dynamic>{
          'project': project.id,
          'apkPath': apk.path,
          'dryRun': false,
        },
      );
      expect(noConfirm['code'], 'confirmation_required');

      final badJob = await h.callAndExpectError(
        'job_status',
        <String, dynamic>{'jobId': 'job_missing'},
      );
      expect(badJob['code'], 'job_not_found');
    });
  });

  group('redaction', () {
    test('never echoes secrets, passwords, tokens or keystore contents',
        () async {
      const clientSecret = 'super-secret-client-value';
      const storePassword = 'store-pass-secret';
      const keyPassword = 'key-pass-secret';
      const accessToken = 'runtime-token-value';
      const keystoreContent = 'KEYSTORE-CONTENT-BYTES';

      final project = ProjectConfig.create(
        name: 'Secret App',
        packageName: 'com.secret.app',
      )
          .copyWith(
            signing: const SigningConfig(
              keystoreFile: 'assets/release.jks',
              keyAlias: 'release',
              storePassword: storePassword,
              keyPassword: keyPassword,
            ),
          )
          .withChannel(
            'huawei',
            const ChannelEntry(
              enabled: true,
              credentials: <String, String>{
                'appId': 'app-id-12345',
                'clientId': 'client-id-12345',
                'clientSecret': clientSecret,
              },
            ),
          )
          .withChannel(
            'honor',
            const ChannelEntry(
              enabled: true,
              credentials: <String, String>{
                'appId': 'app-id-12345',
                'clientId': 'client-id-12345',
              },
            ),
          );
      await repo.saveProject(project);
      final ksFile = File(
        repo.paths.resolveProjectPath(project.id, 'assets/release.jks'),
      );
      await ksFile.parent.create(recursive: true);
      await ksFile.writeAsString(keystoreContent);
      await repo.saveChannelToken(
        project.id,
        'huawei',
        const ChannelTokenCache(
          accessToken: accessToken,
          expireAtMs: 9999999999999,
        ),
      );
      final now = DateTime.now().toUtc();
      await repo.saveRelease(
        project.id,
        ReleaseRecord(
          versionCode: 10,
          versionName: '1.0.0',
          createdAt: now,
          updatedAt: now,
          apk: const ApkMetadata(
            packageName: 'com.secret.app',
            versionCode: 10,
            versionName: '1.0.0',
          ),
          notes: const ReleaseNotes(updateDesc: '修复问题'),
          channelResults: <String, ChannelReleaseRecord>{
            'huawei': const ChannelReleaseRecord(
              channelId: 'huawei',
              status: ChannelReleaseStatus.failed,
              errorMessage:
                  'failed $clientSecret $storePassword Bearer abcdef123456 password=topsecret',
              remoteReceipt: 'token=$accessToken',
            ),
          },
        ),
      );

      final h = await createHarness(pluginList: ChannelRegistry.defaultPlugins);
      final list = await h.callAndExpectSuccess(
        'projects_list',
        <String, dynamic>{},
      );
      final get = await h.callAndExpectSuccess(
        'projects_get',
        <String, dynamic>{'project': project.id},
      );
      final releases = await h.callAndExpectSuccess(
        'releases_list',
        <String, dynamic>{'project': project.id},
      );
      final release = await h.callAndExpectSuccess(
        'releases_get',
        <String, dynamic>{'project': project.id, 'versionCode': 10},
      );

      final combined = jsonEncode(<String, dynamic>{
        'projects_list': list,
        'projects_get': get,
        'releases_list': releases,
        'releases_get': release,
      });
      expect(combined.contains(clientSecret), isFalse);
      expect(combined.contains(storePassword), isFalse);
      expect(combined.contains(keyPassword), isFalse);
      expect(combined.contains(accessToken), isFalse);
      expect(combined.contains(keystoreContent), isFalse);
      expect(combined.contains('abcdef123456'), isFalse);
      expect(combined.contains('topsecret'), isFalse);

      final huawei = Map<String, dynamic>.from(
        (get['channels'] as Map)['huawei'] as Map,
      );
      final fields = (huawei['fields'] as List)
          .cast<Map>()
          .map((e) => Map<String, dynamic>.from(e))
          .toList();
      final secretField =
          fields.firstWhere((field) => field['key'] == 'clientSecret');
      expect(secretField['status'], 'configured');
      expect(secretField.containsKey('value'), isFalse);
      final honor = Map<String, dynamic>.from(
        (get['channels'] as Map)['honor'] as Map,
      );
      final honorFields = (honor['fields'] as List)
          .cast<Map>()
          .map((e) => Map<String, dynamic>.from(e))
          .toList();
      expect(
        honorFields.firstWhere((f) => f['key'] == 'clientSecret')['status'],
        'missing',
      );
      expect(huawei['ready'], isTrue);
      expect(honor['ready'], isFalse);
      final signing = Map<String, dynamic>.from(get['signing'] as Map);
      expect(signing['storePasswordConfigured'], isTrue);
      expect(signing['keystoreExists'], isTrue);
      expect(signing.containsKey('storePassword'), isFalse);

      final releaseMessage =
          jsonEncode((release['channelResults'] as Map)['huawei']);
      expect(releaseMessage, contains('[REDACTED]'));
      expect(releaseMessage.contains(clientSecret), isFalse);
    });
  });

  group('read-only tools', () {
    test(
        'doctor uses injected runner and apk_inspect validates project package',
        () async {
      final h = await createHarness(
        pluginList: <ChannelPlugin>[],
        doctorRunner: (settings) async => const DoctorReport(
          platform: 'test',
          items: <DoctorCheckItem>[
            DoctorCheckItem(
              name: 'Java',
              ok: true,
              required: true,
              version: '21',
            ),
          ],
        ),
      );
      final doctor = await h.callAndExpectSuccess(
        'doctor',
        <String, dynamic>{},
      );
      expect(doctor['healthy'], isTrue);
      expect(doctor['platform'], 'test');

      final project = ProjectConfig.create(
        name: 'Demo',
        packageName: 'com.demo.app',
      );
      await h.repo.saveProject(project);
      final apk = await writeApk('demo.apk');
      final inspect = await h.callAndExpectSuccess(
        'apk_inspect',
        <String, dynamic>{'apkPath': apk.path, 'project': project.id},
      );
      expect(inspect['packageName'], 'com.demo.app');
      expect(inspect['versionCode'], 10);
      expect(inspect['packageMatches'], isTrue);
    });

    test('preflight_check reports missing credentials and clean dry-run',
        () async {
      final apk = await writeApk('release.apk');
      final project = ProjectConfig.create(
        name: 'Demo',
        packageName: 'com.demo.app',
      ).withChannel('huawei', const ChannelEntry(enabled: true));
      await repo.saveProject(project);
      final h = await createHarness(
        pluginList: ChannelRegistry.defaultPlugins,
      );

      final missingCreds = await h.callAndExpectSuccess(
        'preflight_check',
        <String, dynamic>{
          'project': project.id,
          'apkPath': apk.path,
          'channels': <String>['huawei'],
          'updateDesc': '修复问题',
        },
      );
      expect(missingCreds['hasErrors'], isTrue);
      expect(
        jsonEncode(missingCreds['issues']),
        contains('缺少必填项'),
      );
      // Preflight with apkPath must not persist a release record.
      expect(repo.listReleases(project.id), isEmpty);

      final fakeProject = ProjectConfig.create(
        name: 'Fake',
        packageName: 'com.demo.app',
      ).withChannel('go', const ChannelEntry(enabled: true));
      await repo.saveProject(fakeProject);
      final h2 = await createHarness(pluginList: <ChannelPlugin>[
        _FakePlugin('go'),
      ]);
      final clean = await h2.callAndExpectSuccess(
        'preflight_check',
        <String, dynamic>{
          'project': fakeProject.id,
          'apkPath': apk.path,
          'updateDesc': '修复问题',
        },
      );
      expect(clean['hasErrors'], isFalse);
      expect(clean['versionCode'], 10);
      expect(clean['dryRun'], isTrue);
    });

    test('status_query returns structured status with channel limitations',
        () async {
      final plugin = _FakePlugin(
        'xiaomi',
        auditStatus: AuditStatus.auditing,
        message: '审核中',
      );
      final project = ProjectConfig.create(
        name: 'Demo',
        packageName: 'com.demo.app',
      ).withChannel('xiaomi', const ChannelEntry(enabled: true));
      await repo.saveProject(project);
      final h = await createHarness(pluginList: <ChannelPlugin>[plugin]);
      final status = await h.callAndExpectSuccess(
        'status_query',
        <String, dynamic>{'project': project.id, 'refresh': true},
      );
      final xiaomi = Map<String, dynamic>.from(
        (status['channels'] as Map)['xiaomi'] as Map,
      );
      expect(xiaomi['auditStatus'], 'auditing');
      expect(xiaomi['queryState'], 'success');
      expect(xiaomi['limitations'], isNotEmpty);
      expect(
        jsonEncode(xiaomi['limitations']),
        contains('无法区分驳回或下架'),
      );
      expect(xiaomi.containsKey('rawResponse'), isFalse);
    });

    test('package_channels builds and exports without credentials', () async {
      final project = ProjectConfig.create(
        name: 'Pack App',
        packageName: 'com.demo.app',
      )
          .withChannel('ch_a', const ChannelEntry(enabled: true))
          .withChannel('ch_b', const ChannelEntry(enabled: true));
      await repo.saveProject(project);
      final apk = await writeApk('input.apk');
      final originalBytes = await apk.readAsBytes();
      final outDir = p.join(tempDir.path, 'dist');
      final pluginList = <ChannelPlugin>[
        _FakePlugin('ch_a'),
        _FakePlugin('ch_b'),
      ];
      final h = await createHarness(pluginList: pluginList);
      final result = await h.callAndExpectSuccess(
        'package_channels',
        <String, dynamic>{
          'project': project.id,
          'apkPath': apk.path,
          'channels': <String>['ch_a', 'ch_b'],
          'outputDir': outDir,
          'namingTemplate': '{name}_{channel}.apk',
        },
      );
      expect(result['ok'], isTrue);
      final channels = (result['channels'] as List)
          .cast<Map>()
          .map((e) => Map<String, dynamic>.from(e))
          .toList();
      expect(channels.map((e) => e['channelId']),
          containsAll(<String>['ch_a', 'ch_b']));
      for (final channel in channels) {
        expect(channel['status'], 'submitted');
        final exported = channel['exportedApkPath'] as String;
        expect(await File(exported).exists(), isTrue);
        expect(p.basename(exported), endsWith('_${channel['channelId']}.apk'));
      }
      expect(await apk.readAsBytes(), originalBytes);
    });

    test('releases_list / releases_get summaries and not found', () async {
      final project = ProjectConfig.create(
        name: 'Demo',
        packageName: 'com.demo.app',
      );
      await repo.saveProject(project);
      final now = DateTime.now().toUtc();
      await repo.saveRelease(
        project.id,
        ReleaseRecord(
          versionCode: 10,
          versionName: '1.0.0',
          createdAt: now,
          updatedAt: now,
          apk: const ApkMetadata(
            packageName: 'com.demo.app',
            versionCode: 10,
            versionName: '1.0.0',
          ),
          notes: const ReleaseNotes(updateDesc: '更新'),
          channelResults: <String, ChannelReleaseRecord>{
            'ch_a': const ChannelReleaseRecord(
              channelId: 'ch_a',
              status: ChannelReleaseStatus.submitted,
              remoteReceipt: 'ok',
            ),
          },
        ),
      );
      final h = await createHarness(pluginList: <ChannelPlugin>[]);
      final list = await h.callAndExpectSuccess(
        'releases_list',
        <String, dynamic>{'project': project.id},
      );
      expect(list['total'], 1);
      expect((list['releases'] as List).length, 1);
      final get = await h.callAndExpectSuccess(
        'releases_get',
        <String, dynamic>{'project': project.id, 'versionCode': 10},
      );
      expect(get['versionCode'], 10);
      expect(get['packageName'], 'com.demo.app');
      final missing = await h.callAndExpectError(
        'releases_get',
        <String, dynamic>{'project': project.id, 'versionCode': 99},
      );
      expect(missing['code'], 'release_not_found');
    });
  });

  group('publish job lifecycle', () {
    test('publish defaults to dryRun and succeeds without uploading', () async {
      final project = ProjectConfig.create(
        name: 'Demo',
        packageName: 'com.demo.app',
      ).withChannel('go', const ChannelEntry(enabled: true));
      await repo.saveProject(project);
      final apk = await writeApk('app.apk');
      final calls = <String>[];
      final h = await createHarness(pluginList: <ChannelPlugin>[
        _FakePlugin('go', publishCounter: calls),
      ]);

      final launch = await h.callAndExpectSuccess(
        'publish',
        <String, dynamic>{
          'project': project.id,
          'apkPath': apk.path,
          'updateDesc': '修复问题',
        },
        progressToken: 'tok-dry',
      );
      expect(launch['jobId'], isA<String>());
      expect(launch['state'], 'queued');
      expect(launch['dryRun'], isTrue);
      final snapshot = await h.service.waitForJob(launch['jobId'] as String);
      expect(snapshot['state'], 'succeeded');
      expect(snapshot['dryRun'], isTrue);
      expect(calls, isEmpty);
      expect(snapshot['result']['isAllSuccess'], isTrue);

      final progress = h.messages
          .where((m) => m['method'] == 'notifications/progress')
          .toList();
      expect(progress, isNotEmpty);
      expect(progress.first['params']['progressToken'], 'tok-dry');
      final numbers = progress
          .map((m) => (m['params']['progress'] as num).toInt())
          .toList();
      for (var i = 1; i < numbers.length; i++) {
        expect(numbers[i], greaterThan(numbers[i - 1]));
      }
    });

    test('real publish requires confirm and records channel receipts',
        () async {
      final project = ProjectConfig.create(
        name: 'Demo',
        packageName: 'com.demo.app',
      ).withChannel('go', const ChannelEntry(enabled: true));
      await repo.saveProject(project);
      final apk = await writeApk('app.apk');
      final calls = <String>[];
      final h = await createHarness(pluginList: <ChannelPlugin>[
        _FakePlugin('go', publishCounter: calls),
      ]);

      final noConfirm = await h.callAndExpectError(
        'publish',
        <String, dynamic>{
          'project': project.id,
          'apkPath': apk.path,
          'dryRun': false,
          'updateDesc': '修复问题',
        },
      );
      expect(noConfirm['code'], 'confirmation_required');
      expect(calls, isEmpty);

      final launch = await h.callAndExpectSuccess(
        'publish',
        <String, dynamic>{
          'project': project.id,
          'apkPath': apk.path,
          'dryRun': false,
          'confirm': true,
          'updateDesc': '修复问题',
        },
      );
      final snapshot = await h.service.waitForJob(launch['jobId'] as String);
      expect(snapshot['state'], 'succeeded');
      expect(calls, <String>['go']);
      final result = Map<String, dynamic>.from(snapshot['result'] as Map);
      expect(result['succeededChannels'], <String>['go']);
      final channel = Map<String, dynamic>.from(
        (result['channelResults'] as Map)['go'] as Map,
      );
      expect(channel['status'], 'submitted');
      expect(channel['remoteReceipt'], 'receipt-go');

      final status = await h.callAndExpectSuccess(
        'job_status',
        <String, dynamic>{'jobId': launch['jobId']},
      );
      expect(status['state'], 'succeeded');
      expect(status['result']['dryRun'], isFalse);

      final cancelFinished = await h.callAndExpectSuccess(
        'job_cancel',
        <String, dynamic>{'jobId': launch['jobId']},
      );
      expect(cancelFinished['cancelRequested'], isFalse);
      expect(cancelFinished['alreadyFinished'], isTrue);
    });

    test(
        'failed publish job redacts secrets in logs, status and release output',
        () async {
      const secret = 'super-secret-client-value';
      final project = ProjectConfig.create(
        name: 'Demo',
        packageName: 'com.demo.app',
      ).withChannel(
        'go',
        const ChannelEntry(
          enabled: true,
          credentials: <String, String>{'clientSecret': secret},
        ),
      );
      await repo.saveProject(project);
      final apk = await writeApk('app.apk');
      final h = await createHarness(pluginList: <ChannelPlugin>[
        _FakePlugin(
          'go',
          behavior: _FakeBehavior.error,
          errorMessage: 'boom $secret Bearer abcdef12345',
        ),
      ]);
      final launch = await h.callAndExpectSuccess(
        'publish',
        <String, dynamic>{
          'project': project.id,
          'apkPath': apk.path,
          'dryRun': false,
          'confirm': true,
          'updateDesc': '修复问题',
        },
      );
      final snapshot = await h.service.waitForJob(launch['jobId'] as String);
      expect(snapshot['state'], 'failed');
      final snapshotJson = jsonEncode(snapshot);
      expect(snapshotJson.contains(secret), isFalse);
      expect(snapshotJson.contains('abcdef12345'), isFalse);
      expect(snapshotJson.contains('[REDACTED]'), isTrue);

      final release = await h.callAndExpectSuccess(
        'releases_get',
        <String, dynamic>{'project': project.id, 'versionCode': 10},
      );
      final releaseJson = jsonEncode(release);
      expect(releaseJson.contains(secret), isFalse);
      expect(releaseJson.contains('abcdef12345'), isFalse);
    });

    test('job_cancel cancels running job and duplicate active job is rejected',
        () async {
      final project = ProjectConfig.create(
        name: 'Demo',
        packageName: 'com.demo.app',
      ).withChannel('go', const ChannelEntry(enabled: true));
      await repo.saveProject(project);
      final apk = await writeApk('app.apk');
      final slowPlugin = _FakePlugin('go', behavior: _FakeBehavior.slowCancel);
      final h = await createHarness(pluginList: <ChannelPlugin>[slowPlugin]);

      final launch = await h.callAndExpectSuccess(
        'publish',
        <String, dynamic>{
          'project': project.id,
          'apkPath': apk.path,
          'dryRun': false,
          'confirm': true,
          'updateDesc': '修复问题',
        },
      );
      final jobId = launch['jobId'] as String;
      await slowPlugin.started.future.timeout(const Duration(seconds: 5));

      final duplicate = await h.callAndExpectError(
        'publish',
        <String, dynamic>{
          'project': project.id,
          'apkPath': apk.path,
          'dryRun': true,
        },
      );
      expect(duplicate['code'], 'already_running');

      final running = await h.callAndExpectSuccess(
        'job_status',
        <String, dynamic>{'jobId': jobId},
      );
      expect(running['state'], 'running');

      final cancel = await h.callAndExpectSuccess(
        'job_cancel',
        <String, dynamic>{'jobId': jobId},
      );
      expect(cancel['cancelRequested'], isTrue);
      expect(cancel['alreadyFinished'], isFalse);

      final snapshot = await h.service.waitForJob(jobId);
      expect(snapshot['state'], 'cancelled');
      expect(snapshot['cancelRequested'], isTrue);
      expect(snapshot['result']['cancelled'], isTrue);
    });
  });

  group('redactor unit', () {
    test('redacts key/value patterns and known secrets', () {
      final redactor = Redactor(secrets: <String>['my-secret-value']);
      final text = redactor.redactText(
        'Bearer abc.def clientSecret="raw-secret" password=pw my-secret-value',
      );
      expect(text.contains('abc.def'), isFalse);
      expect(text.contains('raw-secret'), isFalse);
      expect(text.contains('pw'), isFalse);
      expect(text.contains('my-secret-value'), isFalse);
      expect(text, contains('[REDACTED]'));

      final map = redactor.sanitizeMap(<String, dynamic>{
        'accessToken': 'abc',
        'nested': <String, dynamic>{'password': 'pw'},
        'storePasswordConfigured': true,
      });
      expect(map['accessToken'], '[REDACTED]');
      expect((map['nested'] as Map)['password'], '[REDACTED]');
      expect(map['storePasswordConfigured'], isTrue);
    });
  });
}
