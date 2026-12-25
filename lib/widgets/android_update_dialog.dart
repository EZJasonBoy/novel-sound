import 'dart:async';
import 'dart:io';

import 'package:flutter/services.dart';
import 'package:material_ui/material_ui.dart';
import 'package:shared_preferences/shared_preferences.dart';

import '../services/android_apk_cache.dart';
import '../services/android_apk_download.dart';
import '../services/android_update_check.dart';
import '../services/android_update_platform.dart';
import '../services/android_update_preferences.dart';
import '../services/app_build_info.dart';
import '../services/app_lock_service.dart';
import '../services/app_update_models.dart';
import 'external_url.dart';

const _previewKey = 'android_update_preview';
const _startupKey = 'android_update_on_start';

bool _selectedPreview(SharedPreferences prefs, AndroidUpdateCheck check) =>
    prefs.getBool(_previewKey) ?? (check.channel == 'preview');

typedef AndroidStartupUpdate = ({bool preview, AndroidUpdateResult result});

/// Startup may prompt on the home route only. Never interrupt a reader,
/// a second dialog, or a background session while the request is in flight.
Future<void> showAndroidUpdate(
  BuildContext context, {
  AndroidUpdateCheck? check,
  bool startup = false,
  AndroidReturnedInstall? returnedInstall,
  bool autoInstall = false,
  DateTime Function()? now,
}) async {
  if (!context.mounted) return;
  final route = ModalRoute.of(context);
  if (route?.isCurrent == false) return;
  final operation = check ?? AndroidUpdateCheck();
  AndroidStartupUpdate? initial;
  File? returnedFile;
  VoidCallback? onShown;
  if (returnedInstall != null) {
    // AppLockGate covers the navigator until unlock. Keep the verified file
    // available for a manual tap even when automatic handoff is prohibited.
    returnedFile = File(returnedInstall.path);
    initial = (
      preview: returnedInstall.preview,
      result: AndroidUpdateResult(
        UpdateStatus.available,
        apk: returnedInstall.apk,
      ),
    );
  } else if (startup) {
    bool canPrompt() =>
        context.mounted &&
        route?.isCurrent == true &&
        WidgetsBinding.instance.lifecycleState == AppLifecycleState.resumed;
    if (!canPrompt()) return;
    try {
      final prefs = await SharedPreferences.getInstance();
      await AndroidUpdatePreferences.settle();
      if (!canPrompt() || prefs.getBool(_startupKey) == false) return;
      final preview = _selectedPreview(prefs, operation);
      final feed = AndroidUpdatePreferences(prefs, preview);
      final clock = now ?? DateTime.now;
      if (!feed.isDue(clock())) return;
      final result = await operation.check(preview, direct: true);
      // Non-actionable responses (including rate limits) belong to the
      // original feed even if the user has since left the home screen.
      if (result.status != UpdateStatus.available ||
          result.apk == null ||
          feed.ignored?.digest == result.apk!.digest) {
        await feed.recordCheck(clock(), result);
        return;
      }
      if (!canPrompt() ||
          prefs.getBool(_startupKey) == false ||
          _selectedPreview(prefs, operation) != preview) {
        return;
      }
      // No storage await between the last route check and pushing the dialog.
      // Only start the normal reminder interval once its first frame is shown.
      onShown = () => unawaited(feed.recordCheck(clock(), result));
      initial = (preview: preview, result: result);
    } on Exception {
      // Manual checks remain available even when startup storage or I/O fails.
      return;
    }
  }
  if (!context.mounted) return;
  final url = await showDialog<String>(
    context: context,
    barrierDismissible: false,
    builder: (_) => AndroidUpdateDialog(
      check: operation,
      initial: initial,
      returnedFile: returnedFile,
      autoInstall: autoInstall,
      onShown: onShown,
    ),
  );
  if (url != null && context.mounted) await launchExternalUrl(context, url);
}

class AndroidUpdateDialog extends StatefulWidget {
  const AndroidUpdateDialog({
    super.key,
    this.check,
    this.createDownload,
    this.initial,
    this.returnedFile,
    this.autoInstall = false,
    this.onShown,
  });
  final AndroidStartupUpdate? initial;
  final File? returnedFile;
  final bool autoInstall;
  final VoidCallback? onShown;
  final AndroidUpdateCheck? check;
  final AndroidApkDownload Function()? createDownload;

  @override
  State<AndroidUpdateDialog> createState() => _AndroidUpdateDialogState();
}

class _AndroidUpdateDialogState extends State<AndroidUpdateDialog>
    with WidgetsBindingObserver {
  bool _onStartup = true;
  bool _details = false;
  late final _check = widget.check ?? AndroidUpdateCheck();
  late bool _preview = _check.channel == 'preview';
  AndroidUpdateResult? _result;
  AndroidApkDownload? _download;
  File? _file;
  double _progress = 0;
  bool _ready = false;
  bool _startupSaveFailed = false;
  ({String digest, String? version})? _ignored;
  int? _installId;
  bool _awaitingSettings = false;
  bool get _installing => _installId != null;
  bool _retryDirect = false;
  bool _preferDirect = false;
  bool _stale = false;
  String? _rejectedDigest;
  bool _leaving = false;
  String? _notice;
  int _generation = 0;

  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addObserver(this);
    final initial = widget.initial;
    if (initial != null) {
      _preview = initial.preview;
      _result = initial.result;
      _ready = true;
      _file = widget.returnedFile;
      WidgetsBinding.instance.addPostFrameCallback((_) {
        if (!mounted ||
            _leaving ||
            ModalRoute.of(context)?.isCurrent != true ||
            WidgetsBinding.instance.lifecycleState !=
                AppLifecycleState.resumed) {
          return;
        }
        widget.onShown?.call();
        if (_file != null &&
            widget.autoInstall &&
            AppLockService.instance.status == AppLockStatus.disabled) {
          unawaited(_install(initial.result.apk!, afterPermission: true));
        }
      });
    } else {
      unawaited(_load());
    }
  }

  Future<void> _load() async {
    try {
      final prefs = await SharedPreferences.getInstance();
      await AndroidUpdatePreferences.settle();
      _preview = _selectedPreview(prefs, _check);
      _ignored = AndroidUpdatePreferences(prefs, _preview).ignored;
      _onStartup = prefs.getBool(_startupKey) ?? true;
    } on Exception {
      /* Storage unavailable: use the installed channel. */
    }
    if (!mounted || _leaving) return;
    _ready = true;
    await _refresh();
  }

  Future<void> _toggle(bool value) async {
    if (!_ready || _leaving) return;
    setState(() {
      _preview = value;
      _ignored = null;
      _ready = false;
    });
    final checking = _refresh();
    var saved = false;
    try {
      final prefs = await SharedPreferences.getInstance();
      await AndroidUpdatePreferences.settle();
      if (widget.initial == null) {
        _ignored = AndroidUpdatePreferences(prefs, value).ignored;
      }
      saved = await AndroidUpdatePreferences.saveBool(
        prefs,
        _previewKey,
        value,
      );
    } on Exception {
      saved = false;
    }
    if (!mounted || _leaving) return;
    setState(() {
      _ready = true;
      if (!saved) _notice = '无法保存渠道选择，本次仍可检查。';
    });
    await checking;
  }

  Future<void> _saveStartup(
    Future<bool> Function(SharedPreferences) save,
    VoidCallback onSaved,
  ) async {
    if (!_ready || _leaving) return;
    setState(() => _ready = false);
    var saved = false;
    try {
      saved = await save(await SharedPreferences.getInstance());
    } on Exception {
      saved = false;
    }
    if (!mounted || _leaving) return;
    setState(() {
      _ready = true;
      _startupSaveFailed = !saved;
    });
    if (saved) onSaved();
  }

  Future<void> _refresh({bool direct = false}) async {
    final id = ++_generation;
    setState(() {
      _result = null;
      _notice = null;
      _file = null;
      _retryDirect = false;
      _preferDirect = direct;
      _stale = false;
    });
    final result = await _check.check(_preview, direct: direct);
    if (mounted && id == _generation) setState(() => _result = result);
  }

  void _cancel() {
    _leaving = true;
    ++_generation;
    _check.cancel();
    _download?.cancel();
    final id = _installId;
    _installId = null;
    if (id != null) unawaited(AndroidUpdatePlatform.cancelInstall(id));
  }

  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    final id = _installId;
    if (id == null || _awaitingSettings || _leaving) return;
    if (state != AppLifecycleState.hidden &&
        state != AppLifecycleState.paused &&
        state != AppLifecycleState.detached) {
      return;
    }
    // AppLockGate keeps the old route mounted behind the PIN screen. Invalidate
    // the request even if the native result is already on its way back.
    setState(() {
      _installId = null;
      _notice = '已暂停安装，请重新点「安装更新」。';
    });
    unawaited(AndroidUpdatePlatform.cancelInstall(id));
  }

  @override
  void dispose() {
    WidgetsBinding.instance.removeObserver(this);
    _cancel();
    super.dispose();
  }

  Future<void> _fetch(AndroidApk apk, {bool direct = false}) async {
    if (!_ready || _download != null || _leaving) return;
    final task = widget.createDownload?.call() ?? AndroidApkDownload();
    setState(() {
      _details = false;
      _download = task;
      _preferDirect = direct;
      _progress = 0;
      _notice = null;
    });
    try {
      final file = await task.download(
        apk,
        direct: direct,
        progress: (value) {
          if (mounted && !_leaving && task == _download) {
            setState(() => _progress = value);
          }
        },
      );
      if (!mounted || _leaving || task != _download) return;
      _file = file;
      _notice = '安装包已校验。首次更新需允许本应用安装未知应用，授权返回后将继续校验并打开系统安装确认。';
    } on Exception catch (error) {
      if (!mounted || _leaving || task != _download) return;
      final reason = AndroidDownloadFailure.from(error);
      _stale = {
        AndroidDownloadFailure.integrity,
        AndroidDownloadFailure.assetChanged,
      }.contains(reason);
      _retryDirect =
          !direct &&
          {
            AndroidDownloadFailure.network,
            AndroidDownloadFailure.timeout,
          }.contains(reason);
      _notice = switch (reason) {
        AndroidDownloadFailure.busy => '上次下载或安装尚未结束，请稍后重试。',
        AndroidDownloadFailure.timeout =>
          direct ? '直连下载超时，请重试。' : '下载超时，请重试或使用官方直连。',
        AndroidDownloadFailure.network =>
          direct ? '直连下载失败，请检查网络。' : '下载失败，请检查网络或尝试官方直连。',
        AndroidDownloadFailure.integrity => '文件校验失败，请直连重新检查。',
        AndroidDownloadFailure.assetChanged => '安装包已移除或更新，请直连重新检查。',
        AndroidDownloadFailure.insufficientStorage => '可用空间不足，请清理存储或等待上次安装结束。',
        AndroidDownloadFailure.fileSystem => '无法写入缓存，请稍后重试。',
        AndroidDownloadFailure.cancelled => '下载已取消。',
        AndroidDownloadFailure.unexpected => '下载任务异常结束，请重试。',
      };
    } finally {
      if (mounted && !_leaving && task == _download) {
        setState(() => _download = null);
      }
    }
  }

  // Android delivers onActivityResult before Flutter has necessarily resumed.
  // Only a successful Settings result can enter this short foreground wait.
  Future<bool> _readyAfterPermission(int id) async {
    if (!mounted || _leaving || _installId != id) return false;
    if (WidgetsBinding.instance.lifecycleState != AppLifecycleState.resumed) {
      final resumed = Completer<void>();
      final listener = AppLifecycleListener(
        onResume: () {
          if (!resumed.isCompleted) resumed.complete();
        },
      );
      try {
        await resumed.future.timeout(const Duration(seconds: 5));
      } on TimeoutException {
        return false;
      } finally {
        listener.dispose();
      }
    }
    return mounted &&
        !_leaving &&
        _installId == id &&
        ModalRoute.of(context)?.isCurrent == true &&
        WidgetsBinding.instance.lifecycleState == AppLifecycleState.resumed &&
        AppLockService.instance.status == AppLockStatus.disabled;
  }

  Future<void> _install(AndroidApk apk, {bool afterPermission = false}) async {
    if (_installing || _leaving) return;
    final file = _file;
    if (file == null) return;
    final id = AndroidUpdatePlatform.newOperationId();
    setState(() {
      _installId = id;
      _notice = '正在检查安装包并准备系统安装器…';
    });
    try {
      Future<bool> handoff() => AndroidUpdatePlatform.install(
        file.path,
        apk.version,
        apk.code,
        apk.abi,
        operationId: id,
        sha256: apk.digest,
        bytes: apk.bytes,
        preview: _preview,
      );
      var opened = await handoff();
      if (!mounted || _leaving || _installId != id) return;
      if (!opened &&
          !afterPermission &&
          ModalRoute.of(context)?.isCurrent == true) {
        setState(() => _notice = '请允许本应用安装更新，授权后返回即可继续。');
        _awaitingSettings = true;
        final bool granted;
        final bool ready;
        try {
          granted = await AndroidUpdatePlatform.requestInstallPermission(id);
          // Android can deliver the result before the hidden → resumed
          // transition. Keep the request in the Settings phase until then.
          ready = granted && await _readyAfterPermission(id);
        } finally {
          _awaitingSettings = false;
        }
        if (!mounted || _leaving || _installId != id) return;
        if (granted) {
          if (!ready) {
            _notice = '请回到更新弹窗，再点「安装更新」。';
            return;
          }
          // Reuse the original file, digest and version. Never loop back to
          // Settings if the permission was revoked during verification.
          setState(() => _notice = '正在重新校验安装包…');
          opened = await handoff();
          if (_installId != id) return;
        }
      }
      _notice = opened ? '已交给系统安装器，请按系统提示确认。' : '请允许安装来自本应用的更新后，再点「安装更新」。';
    } on PlatformException catch (error) {
      if (_installId != id) return;
      _notice = error.message ?? '安装失败，请查看发布页。';
      if (error.code == 'MISSING') _file = null;
      const incompatible = {'SIGNATURE', 'PACKAGE', 'ABI'};
      if (incompatible.contains(error.code) ||
          {'PARSE', 'IO', 'VERSION', 'INTEGRITY'}.contains(error.code)) {
        _file = null;
        _rejectedDigest = incompatible.contains(error.code) ? apk.digest : null;
        _stale = error.code == 'VERSION';
        _retryDirect = !_preferDirect && _rejectedDigest == null && !_stale;
        if (!_stale) {
          final cleared = await AndroidApkCache.invalidate(file);
          if (_installId != id) return;
          if (error.code != 'INTEGRITY' &&
              _rejectedDigest == null &&
              (cleared == ApkInvalidation.protected ||
                  cleared == ApkInvalidation.failed)) {
            _retryDirect = false;
            _file = file;
            _notice = cleared == ApkInvalidation.protected
                ? '安装包正在使用，请稍后重试安装。'
                : '无法清理缓存，请重试安装或清理应用缓存。';
          }
        }
      }
    } on TimeoutException {
      if (_installId == id) _notice = '安装准备超时，请重试。';
    } on Exception {
      if (_installId == id) _notice = '无法打开安装器，请查看发布页。';
    } finally {
      if (mounted && !_leaving && _installId == id) {
        setState(() => _installId = null);
      }
    }
  }

  String _message(AndroidUpdateResult result) {
    if (_stale) return '请重新检查当前发布版本。';
    if (result.freshnessUnknown) return '无法直连确认最新版本，请稍后重试。';
    final apk = result.apk;
    final retry = result.retryAt;
    return switch (result.status) {
      UpdateStatus.available =>
        apk == null
            ? '没有可验证的匹配安装包，请查看发布页。'
            : '${apk.abi} · ${apk.sizeLabel}\n${_preferDirect ? '通过 GitHub 直连下载。' : '默认通过 v6.gh-proxy.org 下载。'}',
      UpdateStatus.current => '已是最新版本',
      UpdateStatus.behind => '当前构建较新，建议保留当前版本。',
      UpdateStatus.unverified =>
        result.target.isEmpty ? '没有可验证的更新清单，请查看发布页。' : '无法确认提交先后，请查看发布页。',
      UpdateStatus.rateLimited =>
        retry == null
            ? '请求过于频繁，请稍后再试。'
            : '请求受限，请于 ${retry.toString().split('.').first} 后重试。',
      UpdateStatus.unsupported => '当前安装包的渠道、签名或架构不支持官方覆盖更新。请使用原发布渠道。',
      UpdateStatus.unavailable => '无法获取更新信息，请检查网络或查看发布页。',
    };
  }

  @override
  Widget build(BuildContext context) {
    final result = _result;
    final rejected =
        _rejectedDigest != null && _rejectedDigest == result?.apk?.digest;
    final apk = rejected || _stale ? null : result?.apk;
    final busy = _download != null || _installing;
    final title = _stale
        ? '更新包已变化'
        : apk == null
        ? '检查更新'
        : _preview
        ? '发现新预览版'
        : '发现新版本';
    return PopScope<String>(
      onPopInvokedWithResult: (popped, _) {
        if (popped) _cancel();
      },
      child: AlertDialog(
        scrollable: true,
        title: Text(title),
        contentPadding: const EdgeInsets.fromLTRB(24, 12, 24, 8),
        content: Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            if (result == null)
              const LinearProgressIndicator()
            else if (apk == null)
              Text(rejected ? '此安装包未通过系统校验，请直连重新检查或查看发布页。' : _message(result))
            else ...[
              Text('v${apk.version}  ·  ${apk.sizeLabel}'),
              if (busy || _notice != null || result.notes.isNotEmpty)
                const SizedBox(height: 12),
              if (!busy && _notice == null && result.notes.isNotEmpty)
                _UpdateNotes(key: ValueKey(apk.digest), notes: result.notes),
            ],
            if (_download != null) ...[
              LinearProgressIndicator(value: _progress),
              const SizedBox(height: 8),
              Text(
                _progress == 1
                    ? '正在校验文件…'
                    : '下载中 ${(_progress * 100).floor()}%',
              ),
            ],
            if (_notice != null) ...[
              if (apk == null) const SizedBox(height: 8),
              Semantics(liveRegion: true, child: Text(_notice!)),
            ],
            if (!busy && _retryDirect && _file == null && apk != null)
              TextButton(
                onPressed: _ready ? () => _fetch(apk, direct: true) : null,
                child: const Text('官方直连下载'),
              ),
            if (!busy && result != null && apk == null) _links(result),
            if (!busy) ...[
              const SizedBox(height: 12),
              const Divider(height: 1),
              _settings(result, apk),
            ],
          ],
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(context),
            child: Text(
              _download != null
                  ? '取消下载'
                  : _installing
                  ? '取消校验'
                  : widget.initial == null
                  ? '关闭'
                  : '稍后',
            ),
          ),
          if (!busy && apk != null)
            FilledButton(
              onPressed: !_ready
                  ? null
                  : () => _file == null
                        ? _fetch(apk, direct: _preferDirect)
                        : _install(apk),
              child: Text(
                _file != null
                    ? '安装更新'
                    : _preferDirect
                    ? '官方直连下载'
                    : '下载 APK',
              ),
            ),
        ],
      ),
    );
  }

  Widget _links(AndroidUpdateResult result) {
    return Wrap(
      alignment: WrapAlignment.spaceBetween,
      children: [
        if (result.status != UpdateStatus.unsupported)
          TextButton(
            onPressed: _ready ? () => _refresh(direct: true) : null,
            child: const Text('直连重新检查'),
          ),
        TextButton(
          onPressed: _ready
              ? () => Navigator.pop(
                  context,
                  AndroidUpdateCheck.releasePage(_preview),
                )
              : null,
          child: const Text('查看发布页'),
        ),
      ],
    );
  }

  Widget _settings(AndroidUpdateResult? result, AndroidApk? apk) {
    final ignored = _ignored;
    final version =
        ignored?.version ??
        (ignored?.digest == apk?.digest ? apk?.version : null);
    final theme = Theme.of(context);
    final colors = theme.colorScheme;
    final caption = theme.textTheme.bodySmall?.copyWith(
      color: colors.onSurfaceVariant,
      height: 1.6,
    );
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        Semantics(
          expanded: _details,
          child: ListTile(
            contentPadding: EdgeInsets.zero,
            title: const Text('设置与详情'),
            trailing: Icon(_details ? Icons.expand_less : Icons.expand_more),
            onTap: () => setState(() => _details = !_details),
          ),
        ),
        if (_details) ...[
          if (_check.channel == 'preview' && !_preview)
            const Text('当前安装的是预览版。关闭后只检查后续正式版，不会自动切换或降级。'),
          SwitchListTile.adaptive(
            contentPadding: EdgeInsets.zero,
            title: const Text('接收预览版'),
            subtitle: Text(_preview ? '检查滚动预览版，可能不稳定' : '只检查正式版'),
            value: _preview,
            onChanged: _ready ? _toggle : null,
          ),
          if (widget.initial == null &&
              result?.status != UpdateStatus.unsupported)
            SwitchListTile.adaptive(
              contentPadding: EdgeInsets.zero,
              title: const Text('启动时检查更新'),
              subtitle: Text(_preview ? '预览版每 6 小时检查一次' : '正式版每 24 小时检查一次'),
              value: _onStartup,
              onChanged: !_ready
                  ? null
                  : (value) => _saveStartup(
                      (prefs) => AndroidUpdatePreferences.saveBool(
                        prefs,
                        _startupKey,
                        value,
                      ),
                      () => setState(() => _onStartup = value),
                    ),
            ),
          if (ignored != null)
            ListTile(
              contentPadding: EdgeInsets.zero,
              title: Text(version == null ? '已忽略一个版本' : '已忽略 v$version'),
              subtitle: const Text('恢复更新提醒'),
              trailing: const Icon(Icons.notifications_active_outlined),
              onTap: _ready
                  ? () => _saveStartup(
                      (prefs) =>
                          AndroidUpdatePreferences(prefs, _preview).restore(),
                      () => setState(() => _ignored = null),
                    )
                  : null,
            ),
          const SizedBox(height: 8),
          Text('当前版本：${AppBuildInfo.label}', style: caption),
          if (result != null && result.target.isNotEmpty)
            Text('发布版本：${result.target}', style: caption),
          if (apk != null) ...[
            Text(_message(result!), style: caption),
            _links(result),
            if (widget.initial != null && _file == null)
              TextButton(
                onPressed: _ready
                    ? () => _saveStartup(
                        (prefs) => AndroidUpdatePreferences(
                          prefs,
                          _preview,
                        ).ignore(apk),
                        () => Navigator.pop(context),
                      )
                    : null,
                child: const Text('忽略此版本'),
              ),
          ],
          if (_startupSaveFailed)
            Semantics(liveRegion: true, child: const Text('无法保存更新提醒设置，请重试。')),
        ],
      ],
    );
  }
}

class _UpdateNotes extends StatefulWidget {
  const _UpdateNotes({required super.key, required this.notes});
  final String notes;
  @override
  State<_UpdateNotes> createState() => _UpdateNotesState();
}

class _UpdateNotesState extends State<_UpdateNotes> {
  bool _expanded = false;
  @override
  Widget build(BuildContext context) {
    final notes = widget.notes;
    final summary = notes.characters
        .take(100)
        .toString()
        .split('\n')
        .take(4)
        .join('\n')
        .trimRight();
    final shorten = summary != notes;
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Text(shorten && !_expanded ? '$summary…' : notes),
        if (shorten)
          TextButton(
            onPressed: () => setState(() => _expanded = !_expanded),
            child: Text(_expanded ? '收起' : '展开全文'),
          ),
      ],
    );
  }
}
