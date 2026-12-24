import 'dart:async';
import 'dart:ffi' show Abi;

import 'package:http/http.dart' as http;

import 'android_update_api.dart';
import 'android_update_platform.dart';
import 'android_update_release.dart';
import 'app_build_info.dart';
import 'app_update_models.dart';

export 'android_update_release.dart' show AndroidApk;

// Isolated #922 device build. Pin an existing stable release. Its API
// response still supplies all asset data, sizes, URLs and GitHub digests.
const _phone922 =
    r'<!-- fqapp-android-v2 {"version":"1.0.208","tag":"v1.0.208","revision":"3657e3ec59fa78a126865c64257a7e47b37cbce5","run":"51337417590","parents":["4364ad7b11b158a8be7885a58fb28a6941575460","84f65ffa5cdfde4f752d5899567444f87076dadd","fa76393cc992090b1ad8e0dacc80f4478c4236f7","8218337be2951393c305810dc24177528a6b54c1","19b3db0e9082c3ab4eb75e29ec1aa9e9ac62e191","a53b83a2ef46c09c07a13eae12ca41ef9f0c3b3d","d4494562000c96cbe17eead022ee7e13c97c052a","e4b08726457ac9f5f1ce53eff81d2fd035588113","99a3cc1a4c84f86efc20ea8348a2af6827e9b39f","6b45b7f38e1b0e7e39ae03d654c720df62fea6ba","9e90926d2ad94afbe4033a4f09fc11088ff92be8","05a8f927fd2bf08cd74ff06cd47eb09790a1affb","29a07063222ef71c4c25caa61222bcbf3ae8a35e","4f93cbe414ef0365a90eb272ff2fff2c8815af6b","1863631df0fb43d869d2f5ce4ab7089d0fef10ad","2a29fb497c7507c51fd4ee0f3620ece29e2b2342","9a4da60b38d6f7528348a31ff9620e603606123d","16be84f69f723420580f1604d633b895009737ac","09f860b0c6422626419d7875bb0ee88e02632f15","e8583c042ec2babaa07739cdf110a1215b9ebed6","d9031eedaede82e2377953e9713b38d8b9156f54","af910b4755148542e90ecc57948a25a6c2cc4a03","e20421c653f9656ce98a19e46008175f99ebdee7","e95b7e1ae9e5ddf53fe60f007b51fd8d6629998e","026b44e2862ce52e38469c221c0212655531100e","acf5bcb0aead46bb0f5dd7afcb020a24aa29319e","2f8d913b1413868021e070e3394495198ae070de","8dcbfbd772e731e21223a29d38f6735f7456aba4","1d5708d9d87310ddd274d49821174d68320766ea","137379231600bd77415ab3949060f383495a9e44","7cc4bcd9684ac7409d70c044a354e3278791f9ff","ce770327a1fefb337dba45887edd3c833af685a5","8ef7116bf795952953b2ccede883ce2885653598","4f33431518f3ee1e81568b34f25e58b9dd5ea2d0","fe53856715003266dbe9356dfdc1a71ff7d6304c","7915ec9b866b7ef19ed7aaa70b7d7a58bca9891a","260c5083f77007011579c45c957e09bf619a7f29","b7ed2d1e047c5ff32c9485d983c191d37a872a82","2a7dc7ed776d33bd0b5ef79e04f579b75e0ee9c6","54de99051fcc858afd2339420a69d7f1e6a63fe1","cfe2608c7e5119ce8b08f5fec799eb879a637c3c","9374d9b58d3a0cadbcf6dbab36519303f7c8b794","b203c35e069a0cdcee837be66fdbf4778605d4a4","5988d7c604214f0ee3b0d93fe518f10ee0a57c73","58dd7af6f2c8c41311a0d8632ccb881580d4ca45","ad6d5985fca61bb1055da00be502527b6cbfa444","95d35dec4adef244f040acfd615dc6eff5dd3d95","850d553d8cd61f9a1f4991a7316597d6e74648ac","1618fd01b38cabebde6485d9778f3fb709dd695c","407bd8396236ee41c06b732dc43a7329ef42ea33","6405fde668f2f17b3a9505aec10058fcb3fd7ed5","8da054d2a528f7d051311258a3cabb1f8154ee69","6fb88d2d0a0d277771b7f57590c7d0b3e595698e","c559c7d0a970f37b3faa61aa398f85cbf5baee27","a8ea877aca8269f881cdfe55ecc4ef137707140c","4091cf4463d31c1ccab15d5aa5aa13952ef25525","649848b8de0dc38698a3c1f5887bee74857fb909","17bbd078946de80b66787d3e587d4c1804e562f5","19c99c76aa11a8b93f8884fe11f6bd62fdd7b61f","379ba44d83322fe524c0f4784c6b2bbccb390b76","a2927d4289e14a8764fb8dcd3056c936c1ae9674","dc3460ba5dcc63d462ddfacfd8ccc8e7f5d03924","fe5df9780bc696adc286bdd907d1e195ffd6deea","cd73419220ead6b2c288cac37fb0b07ea545738e"],"assets":{"arm64-v8a":{"code":2223,"sha256":"8ea442641de0093193ea2b75b5ee397950c68edd258f192fec2136d86f002e20"},"armeabi-v7a":{"code":1223,"sha256":"69ebdaa5c4fa024dec74f1071b8a68f0f17998f864e7e53e83c4e60bdae8e792"}}} -->';

class AndroidUpdateResult {
  const AndroidUpdateResult(
    this.status, {
    this.target = '',
    this.notes = '',
    this.apk,
    this.retryAt,
    this.freshnessUnknown = false,
  });
  final UpdateStatus status;
  final String target;
  final String notes;
  final AndroidApk? apk;
  final DateTime? retryAt;
  final bool freshnessUnknown;
}

/// One operation per dialog. Closing the dialog aborts both the transport and
/// the fallback sequence, even if the first request is still waiting for DNS.
class AndroidUpdateCheck {
  AndroidUpdateCheck({
    this.channel = AppBuildInfo.channel,
    this.repository = AppBuildInfo.repository,
    this.revision = AppBuildInfo.revision,
    this.installation,
    Abi? abi,
    http.Client Function()? clientFactory,
  }) : _clientFactory = clientFactory ?? http.Client.new,
       _abi = abi ?? Abi.current();

  final String channel;
  final String repository;
  final String revision;
  final AndroidInstallation? installation;
  final Abi _abi;
  final http.Client Function() _clientFactory;
  http.Client? _client;
  Future<AndroidUpdateResult>? _pending;
  bool? _pendingPreview;
  bool _direct = false;
  Completer<void>? _stop;

  static String releasePage(bool preview) =>
      '$androidReleases/${preview ? 'tag/preview' : 'latest'}';

  void cancel() {
    _stop?.complete();
    _stop = null;
    _client?.close();
    _client = null;
    _pending = null;
  }

  Future<AndroidUpdateResult> check(bool preview, {bool direct = false}) {
    if (_pending != null && preview == _pendingPreview && direct == _direct) {
      return _pending!;
    }
    cancel();
    _direct = direct;
    _pendingPreview = preview;
    final client = _client = _clientFactory();
    final stop = _stop = Completer<void>();
    return _pending = _run(preview, client, stop).whenComplete(() {
      if (_stop == stop) cancel();
    });
  }

  Future<AndroidUpdateResult> _run(
    bool preview,
    http.Client client,
    Completer<void> stop,
  ) async {
    const failed = AndroidUpdateResult(UpdateStatus.unavailable);
    var target = '';
    try {
      return await Future.any([
        _check(
          preview,
          AndroidUpdateApi(client, stop, _direct),
          (value) => target = value,
        ),
        stop.future.then((_) => failed),
      ]).timeout(
        const Duration(seconds: 15),
        onTimeout: () => target.isEmpty
            ? failed
            : AndroidUpdateResult(
                UpdateStatus.unverified,
                target: target,
                freshnessUnknown: true,
              ),
      );
    } on AndroidRateLimited catch (error) {
      return AndroidUpdateResult(
        UpdateStatus.rateLimited,
        target: target,
        retryAt: error.retryAt,
      );
    } on FormatException {
      return const AndroidUpdateResult(UpdateStatus.unverified);
    } on Exception {
      return target.isEmpty
          ? failed
          : AndroidUpdateResult(UpdateStatus.unverified, target: target);
    }
  }

  Future<AndroidUpdateResult> _check(
    bool preview,
    AndroidUpdateApi api,
    void Function(String) onTarget,
  ) async {
    const unsupported = AndroidUpdateResult(UpdateStatus.unsupported);
    if (repository != androidRepository ||
        !{'preview', 'release'}.contains(channel) ||
        !androidShaPattern.hasMatch(revision)) {
      return unsupported;
    }
    final arch = switch (_abi) {
      Abi.androidArm64 => 'arm64-v8a',
      Abi.androidArm => 'armeabi-v7a',
      _ => null,
    };
    if (arch == null) return unsupported;
    final local = installation ?? await AndroidUpdatePlatform.identity();
    if (!local.official ||
        local.code < 1 ||
        !androidVersionPattern.hasMatch(local.version)) {
      return unsupported;
    }
    final first = await api.get(
      'releases/tags/${preview ? 'preview' : 'v1.0.208'}',
      (data) {
        if (preview || data['tag_name'] != 'v1.0.208') {
          throw const FormatException();
        }
        final body = data['body'];
        if (body is! String || body.contains('<!-- fqapp-android-')) {
          throw const FormatException();
        }
        return AndroidRelease.parse(
          {
            ...data,
            'body':
                '$_phone922\n## 更新内容\n#922 真机验收 · 目标为现有官方 1.0.208，安装后结束验收。请只在备用机测试。',
          },
          false,
          arch,
        );
      },
      reserveCompare: preview || channel == 'preview',
      release: true,
    );
    final release = first.data;
    final target = '${release.version} · ${release.ref.substring(0, 7)}';
    onTarget(target);
    if (first.fromProxy) {
      return AndroidUpdateResult(
        UpdateStatus.unverified,
        target: target,
        freshnessUnknown: true,
      );
    }
    final order = _compare(release.version, local.version);
    UpdateStatus status;
    final code = release.apk.code;
    // Version ordering alone is sufficient only between stable releases.
    // Any transition involving a preview also requires proven ancestry.
    if (order < 0 || code < local.code) {
      status = UpdateStatus.behind;
    } else if (!preview && channel == 'release') {
      status = order > 0 || code > local.code
          ? UpdateStatus.available
          : UpdateStatus.current;
    } else if (release.ref == revision) {
      // A rebuild of the same commit is an update only with a higher ABI code.
      status = code > local.code
          ? UpdateStatus.available
          : UpdateStatus.current;
    } else if (release.ancestors.contains(revision)) {
      // Run IDs identify builds but do not prove Git ancestry.
      status = UpdateStatus.available;
    } else {
      try {
        status = (await api.get(
          'compare/$revision...${release.ref}?per_page=1&page=2',
          (data) => switch (data['status']) {
            'ahead' => UpdateStatus.available,
            'behind' => UpdateStatus.behind,
            'identical' => UpdateStatus.current,
            'diverged' => UpdateStatus.unverified,
            _ => throw const FormatException(),
          },
        )).data;
      } on AndroidRateLimited catch (error) {
        return AndroidUpdateResult(
          UpdateStatus.rateLimited,
          target: target,
          retryAt: error.retryAt,
        );
      } on Exception {
        status = UpdateStatus.unverified;
      }
    }
    return AndroidUpdateResult(
      status,
      target: target,
      notes: release.notes,
      apk: status == UpdateStatus.available ? release.apk : null,
    );
  }
}

int _compare(String remote, String local) {
  final left = remote.split('.');
  final right = local.split('.');
  for (var i = 0; i < 3; i++) {
    final order = int.parse(left[i]).compareTo(int.parse(right[i]));
    if (order != 0) return order;
  }
  return 0;
}
