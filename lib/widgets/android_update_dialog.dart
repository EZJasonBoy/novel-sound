import 'dart:async';
import 'dart:io';

import 'package:flutter/services.dart';
import 'package:material_ui/material_ui.dart';
import 'package:shared_preferences/shared_preferences.dart';

import '../services/android_apk_cache.dart';
import '../services/android_apk_download.dart';
import '../services/android_update_check.dart';
import '../services/android_update_platform.dart';
import '../services/app_build_info.dart';
import '../services/app_update_models.dart';
import 'android_update_header.dart';
import 'external_url.dart';

const _previewKey = 'android_update_preview';
const _startupKey = 'android_update_on_start';
String _ignoredKey(bool preview) =>
    'android_update_ignored_${preview ? 'preview' : 'release'}';

bool _selectedPreview(SharedPreferences prefs, AndroidUpdateCheck check) =>
    prefs.getBool(_previewKey) ?? (check.channel == 'preview');

typedef AndroidStartupUpdate = ({bool preview, AndroidUpdateResult result});

/// Startup may prompt on the home route only. Never interrupt a reader,
/// a second dialog, or a background session while the request is in flight.
Future<void> showAndroidUpdate(
  BuildContext context, {
  AndroidUpdateCheck? check,
  bool startup = false,
}) async {
  if (!context.mounted) return;
  final route = ModalRoute.of(context);
  if (route?.isCurrent == false) return;
  final operation = check ?? AndroidUpdateCheck();
  AndroidStartupUpdate? initial;
  if (startup) {
    bool canPrompt() =>
        context.mounted &&
        route?.isCurrent == true &&
        WidgetsBinding.instance.lifecycleState == AppLifecycleState.resumed;
    if (!canPrompt()) return;
    try {
      final prefs = await SharedPreferences.getInstance();
      if (!canPrompt() || prefs.getBool(_startupKey) == false) return;
      final preview = _selectedPreview(prefs, operation);
      final result = await operation.check(preview, direct: true);
      if (!canPrompt() ||
          result.status != UpdateStatus.available ||
          result.apk == null ||
          prefs.getBool(_startupKey) == false ||
          _selectedPreview(prefs, operation) != preview ||
          prefs.getString(_ignoredKey(preview)) == result.apk!.digest) {
        return;
      }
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
    builder: (_) => AndroidUpdateDialog(check: operation, initial: initial),
  );
  if (url != null && context.mounted) await launchExternalUrl(context, url);
}

class AndroidUpdateDialog extends StatefulWidget {
  const AndroidUpdateDialog({
    super.key,
    this.check,
    this.createDownload,
    this.initial,
  });
  final AndroidStartupUpdate? initial;
  final AndroidUpdateCheck? check;
  final AndroidApkDownload Function()? createDownload;

  @override
  State<AndroidUpdateDialog> createState() => _AndroidUpdateDialogState();
}

class _AndroidUpdateDialogState extends State<AndroidUpdateDialog> {
  bool _onStartup = true;
  bool _details = false;
  late final _check = widget.check ?? AndroidUpdateCheck();
  late bool _preview = _check.channel == 'preview';
  AndroidUpdateResult? _result;
  AndroidApkDownload? _download;
  File? _file;
  double _progress = 0;
  bool _ready = false;
  int? _installId;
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
    final initial = widget.initial;
    if (initial != null) {
      _preview = initial.preview;
      _result = initial.result;
      _ready = true;
    } else {
      unawaited(_load());
    }
  }

  Future<void> _load() async {
    try {
      final prefs = await SharedPreferences.getInstance();
      _preview = _selectedPreview(prefs, _check);
      _onStartup = prefs.getBool(_startupKey) ?? true;
    } on Exception {
      /* Storage unavailable: use the installed channel. */
    }
    if (!mounted || _leaving) return;
    _ready = true;
    await _refresh();
  }

  Future<void> _toggle(bool value) async {
    setState(() {
      _preview = value;
      _ready = false;
    });
    final checking = _refresh();
    var saved = false;
    try {
      saved = await (await SharedPreferences.getInstance()).setBool(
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
      if (!saved) _notice = '无法保存更新提醒设置，请重试。';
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
  void dispose() {
    _cancel();
    super.dispose();
  }

  Future<void> _fetch(AndroidApk apk, {bool direct = false}) async {
    if (_download != null || _leaving) return;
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
      _notice = '安装包已校验。首次安装请允许本应用安装未知应用，授权后返回再点「安装更新」。';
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

  Future<void> _install(AndroidApk apk) async {
    if (_installing || _leaving) return;
    final file = _file;
    if (file == null) return;
    final id = AndroidUpdatePlatform.newOperationId();
    setState(() {
      _installId = id;
      _notice = '正在检查安装包并准备系统安装器…';
    });
    try {
      final opened = await AndroidUpdatePlatform.install(
        file.path,
        apk.version,
        apk.code,
        apk.abi,
        operationId: id,
        sha256: apk.digest,
        bytes: apk.bytes,
      );
      _notice = opened ? '已交给系统安装器，请按系统提示确认。' : '请允许安装来自本应用的更新，返回后再次点击安装。';
    } on PlatformException catch (error) {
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
      _notice = '安装准备超时，请重试。';
    } on Exception {
      _notice = '无法打开安装器，请查看发布页。';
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
    final startup = widget.initial != null;
    final colors = Theme.of(context).colorScheme;
    final title = _stale
        ? '更新包已变化'
        : apk == null
        ? '检查更新'
        : _preview
        ? '发现新预览版'
        : '发现新版本';
    final ignore = startup && !busy && apk != null && _file == null;
    return PopScope<String>(
      onPopInvokedWithResult: (popped, _) {
        if (popped) _cancel();
      },
      child: Dialog(
        backgroundColor: colors.surface,
        insetPadding: const EdgeInsets.symmetric(horizontal: 20, vertical: 16),
        constraints: const BoxConstraints(maxWidth: 400),
        shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(24)),
        clipBehavior: Clip.antiAlias,
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            Flexible(
              child: SingleChildScrollView(
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.stretch,
                  children: [
                    AndroidUpdateHeader(
                      title: title,
                      subtitle: apk == null
                          ? '当前版本 ${AppBuildInfo.version.split(' ').first}'
                          : 'v${apk.version}   ·   ${apk.sizeLabel}',
                    ),
                    _body(result, apk, rejected: rejected, busy: busy),
                  ],
                ),
              ),
            ),
            Padding(
              padding: EdgeInsets.fromLTRB(20, 12, 20, ignore ? 0 : 20),
              child: _actions(busy, apk),
            ),
            if (ignore)
              TextButton(
                style: TextButton.styleFrom(
                  foregroundColor: colors.onSurfaceVariant,
                ),
                onPressed: _ready
                    ? () => _saveStartup(
                        (prefs) =>
                            prefs.setString(_ignoredKey(_preview), apk.digest),
                        () => Navigator.pop(context),
                      )
                    : null,
                child: const Text('忽略此版本'),
              ),
          ],
        ),
      ),
    );
  }

  Widget _body(
    AndroidUpdateResult? result,
    AndroidApk? apk, {
    required bool rejected,
    required bool busy,
  }) {
    return Padding(
      padding: const EdgeInsets.fromLTRB(24, 4, 24, 0),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          if (result == null)
            const LinearProgressIndicator()
          else if (apk == null)
            Text(rejected ? '此安装包未通过系统校验，请直连重新检查或查看发布页。' : _message(result)),
          if (_download != null) ...[
            Text(
              _progress == 1 ? '正在校验文件…' : '下载中 ${(_progress * 100).floor()}%',
            ),
            const SizedBox(height: 10),
            LinearProgressIndicator(
              value: _progress,
              minHeight: 6,
              borderRadius: BorderRadius.circular(3),
            ),
          ],
          if (_notice != null)
            Semantics(liveRegion: true, child: Text(_notice!)),
          if (!busy && _retryDirect && _file == null && apk != null)
            TextButton(
              onPressed: () => _fetch(apk, direct: true),
              child: const Text('官方直连下载'),
            ),
          if (!busy &&
              apk != null &&
              _notice == null &&
              result!.notes.isNotEmpty)
            _UpdateNotes(key: ValueKey(apk.digest), notes: result.notes),
          if (!busy && result != null && apk == null) _links(result),
          if (!busy) ...[
            const SizedBox(height: 16),
            const Divider(height: 1),
            _settings(result, apk),
          ],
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
            onPressed: () => _refresh(direct: true),
            child: const Text('直连重新检查'),
          ),
        TextButton(
          onPressed: () =>
              Navigator.pop(context, AndroidUpdateCheck.releasePage(_preview)),
          child: const Text('查看发布页'),
        ),
      ],
    );
  }

  Widget _settings(AndroidUpdateResult? result, AndroidApk? apk) {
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
          button: true,
          expanded: _details,
          child: InkWell(
            onTap: () => setState(() => _details = !_details),
            child: Padding(
              padding: const EdgeInsets.symmetric(vertical: 14),
              child: Row(
                children: [
                  Icon(Icons.tune, size: 18, color: colors.onSurfaceVariant),
                  const SizedBox(width: 8),
                  const Expanded(child: Text('设置与详情')),
                  Text(_preview ? '预览版' : '正式版', style: caption),
                  const SizedBox(width: 4),
                  Icon(
                    _details ? Icons.expand_less : Icons.expand_more,
                    size: 20,
                    color: colors.onSurfaceVariant,
                  ),
                ],
              ),
            ),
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
              value: _onStartup,
              onChanged: !_ready
                  ? null
                  : (value) => _saveStartup(
                      (prefs) => prefs.setBool(_startupKey, value),
                      () => setState(() => _onStartup = value),
                    ),
            ),
          const SizedBox(height: 8),
          Text('当前版本：${AppBuildInfo.label}', style: caption),
          if (result != null && result.target.isNotEmpty)
            Text('发布版本：${result.target}', style: caption),
          if (apk != null) ...[
            Text(_message(result!), style: caption),
            _links(result),
          ],
        ],
      ],
    );
  }

  Widget _actions(bool busy, AndroidApk? apk) {
    final colors = Theme.of(context).colorScheme;
    final dismiss = _installing
        ? '取消校验'
        : _download != null
        ? '取消下载'
        : widget.initial == null
        ? '关闭'
        : '稍后';
    final primary = _file != null
        ? '安装更新'
        : _preferDirect
        ? '官方直连下载'
        : '下载 APK';
    final shape = RoundedRectangleBorder(
      borderRadius: BorderRadius.circular(14),
    );
    final compact =
        MediaQuery.textScalerOf(context).scale(14) > 18 ||
        MediaQuery.sizeOf(context).width < 350;
    return Row(
      children: [
        Expanded(
          flex: 2,
          child: TextButton(
            style: TextButton.styleFrom(
              backgroundColor: colors.brightness == Brightness.dark
                  ? colors.surfaceContainerHigh
                  : colors.surfaceContainer,
              foregroundColor: colors.onSurface,
              shape: shape,
              minimumSize: const Size(0, 48),
              padding: const EdgeInsets.symmetric(horizontal: 6, vertical: 10),
            ),
            onPressed: () => Navigator.pop(context),
            child: Text(dismiss, textAlign: TextAlign.center),
          ),
        ),
        if (!busy && apk != null) ...[
          const SizedBox(width: 12),
          Expanded(
            flex: 3,
            child: FilledButton.icon(
              style: FilledButton.styleFrom(
                shape: shape,
                minimumSize: const Size(0, 48),
                padding: const EdgeInsets.symmetric(
                  horizontal: 6,
                  vertical: 10,
                ),
              ),
              onPressed: () => _file == null
                  ? _fetch(apk, direct: _preferDirect)
                  : _install(apk),
              icon: compact
                  ? null
                  : Icon(
                      _file == null
                          ? Icons.download_outlined
                          : Icons.system_update,
                      size: 19,
                    ),
              label: Text(primary, textAlign: TextAlign.center),
            ),
          ),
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
    final theme = Theme.of(context);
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
        Text(
          '更新内容',
          style: theme.textTheme.titleSmall?.copyWith(
            fontWeight: FontWeight.w600,
          ),
        ),
        const SizedBox(height: 6),
        Text(
          shorten && !_expanded ? '$summary…' : notes,
          style: theme.textTheme.bodyMedium?.copyWith(
            color: theme.colorScheme.onSurfaceVariant,
            height: 1.6,
          ),
        ),
        if (shorten)
          TextButton(
            onPressed: () => setState(() => _expanded = !_expanded),
            child: Text(_expanded ? '收起' : '展开全文'),
          ),
      ],
    );
  }
}
