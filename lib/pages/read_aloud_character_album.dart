import 'dart:typed_data';

import 'package:flutter_lucide/flutter_lucide.dart';
import 'package:material_ui/material_ui.dart';

import '../services/ai_reading/ai_client.dart';
import '../services/ai_reading/ai_settings.dart';
import '../services/read_aloud_character_art.dart';
import '../services/reader_ai_features.dart';
import '../widgets/ai_reading/ai_ui.dart';
import 'ai_reading/settings/ai_settings_page.dart';
import 'read_aloud_character_art.dart';
import 'read_aloud_surface.dart';

typedef CharacterPortraitGenerator =
    Future<Uint8List> Function(
      String prompt,
      bool confirmedOverBudget,
      ReaderAiRequestCancellation cancellation,
    );

class ReadAloudCharacterAlbum extends StatefulWidget {
  const ReadAloudCharacterAlbum({
    super.key,
    required this.draft,
    required this.name,
    required this.style,
    required this.eink,
    required this.isCurrent,
    required this.onImport,
    required this.onCrop,
    this.bookId,
    this.chapterId,
    this.onBusyChanged,
    this.generator,
    this.inputBusy = false,
  });
  final ReadAloudCharacterArtDraft draft;
  final String name;
  final CharacterSilhouetteStyle style;
  final bool eink;
  final bool Function() isCurrent;
  final VoidCallback onImport;
  final ValueChanged<String> onCrop;
  final String? bookId, chapterId;
  final ValueChanged<bool>? onBusyChanged;
  final CharacterPortraitGenerator? generator;
  final bool inputBusy;
  @override
  State<ReadAloudCharacterAlbum> createState() =>
      _ReadAloudCharacterAlbumState();
}

class _ReadAloudCharacterAlbumState extends State<ReadAloudCharacterAlbum> {
  ReaderAiRequestCancellation? _request;
  bool _busy = false;
  String? _error;
  bool get _current => mounted && widget.isCurrent();
  @override
  void dispose() {
    _request?.cancel();
    super.dispose();
  }

  void _working(bool value) {
    if (!mounted) return;
    setState(() => _busy = value);
    widget.onBusyChanged?.call(value);
  }

  Future<void> _edit(CharacterPortraitImage? image) async {
    if (_busy || widget.inputBusy || !_current) return;
    final title = TextEditingController(text: image?.title ?? '');
    final prompt = TextEditingController(
      text: image?.prompt ?? widget.draft[widget.name].imagePrompt,
    );
    var nextTitle = title.text, nextPrompt = prompt.text;
    final accepted = await showDialog<bool>(
      context: context,
      builder: (dialog) => AiDialogHost(
        onDispose: () {
          title.dispose();
          prompt.dispose();
        },
        builder: (dialog, _) => ReadAloudDialog(
          title: Text(image == null ? '人物立绘提示词' : '立绘资料'),
          content: Column(
            mainAxisSize: MainAxisSize.min,
            children: [
              if (image != null)
                TextField(
                  key: const ValueKey('read-aloud-portrait-title'),
                  controller: title,
                  maxLength: 80,
                  decoration: const InputDecoration(labelText: '图片标题'),
                ),
              TextField(
                key: const ValueKey('read-aloud-portrait-prompt'),
                controller: prompt,
                minLines: 3,
                maxLines: 8,
                maxLength: 8000,
                decoration: const InputDecoration(
                  labelText: '外貌与绘画提示词',
                  hintText: '描述年龄、外貌、服饰、姿态和画面风格',
                ),
              ),
            ],
          ),
          actions: [
            TextButton(
              onPressed: () => Navigator.pop(dialog, false),
              child: const Text('取消'),
            ),
            FilledButton(
              key: const ValueKey('read-aloud-portrait-edit-save'),
              onPressed: () {
                nextTitle = title.text;
                nextPrompt = prompt.text;
                Navigator.pop(dialog, true);
              },
              child: const Text('保存到草稿'),
            ),
          ],
        ),
      ),
    );
    if (_current && accepted == true) {
      if (image == null) {
        widget.draft.set(
          widget.name,
          widget.draft[widget.name].copyWith(imagePrompt: nextPrompt.trim()),
        );
      } else {
        widget.draft.updatePortrait(
          widget.name,
          image.id,
          title: nextTitle,
          prompt: nextPrompt,
        );
      }
    }
  }

  Future<void> _remove(CharacterPortraitImage image) async {
    final accepted = await showDialog<bool>(
      context: context,
      builder: (dialog) => ReadAloudDialog(
        title: const Text('从相册移除立绘？'),
        content: Text(
          '将移除“${image.title.isEmpty ? '未命名立绘' : image.title}”。角色管理取消时会保留原图片，应用配置后才删除不再使用的文件。',
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(dialog, false),
            child: const Text('取消'),
          ),
          FilledButton(
            onPressed: () => Navigator.pop(dialog, true),
            child: const Text('移除'),
          ),
        ],
      ),
    );
    if (_current && !_busy && accepted == true) {
      widget.draft.removePortrait(widget.name, image.id);
    }
  }

  Future<void> _preview(CharacterPortraitImage image) => showDialog<void>(
    context: context,
    builder: (dialog) => ReadAloudDialog(
      title: Text(image.title.isEmpty ? '人物立绘' : image.title),
      content: Column(
        mainAxisSize: MainAxisSize.min,
        children: [
          SizedBox(
            height: MediaQuery.sizeOf(dialog).height * .44,
            child: InteractiveViewer(
              minScale: 1,
              maxScale: 5,
              child: ReadAloudCharacterPortrait(
                art: ReadAloudCharacterArt(portraitPath: image.path),
                style: widget.style,
                eink: widget.eink,
              ),
            ),
          ),
          if (image.prompt.isNotEmpty)
            Padding(
              padding: const EdgeInsets.only(top: 12),
              child: SelectableText(image.prompt),
            ),
        ],
      ),
      actions: [
        TextButton(
          onPressed: () => Navigator.pop(dialog),
          child: const Text('关闭'),
        ),
      ],
    ),
  );

  Future<void> _configure() async {
    if (_busy || widget.inputBusy || !_current) return;
    try {
      final features = ReaderAiFeaturesStore.instance;
      await features.load();
      if (!mounted || !_current) return;
      final settings = AiSettingsStore.instance;
      final route = features.route(ReaderAiFeature.scene);
      var providerId = settings.provider(route.providerId)?.id;
      final model = TextEditingController(text: route.modelId);
      var nextModel = model.text;
      final action = await showDialog<String>(
        context: context,
        builder: (dialog) => AiDialogHost(
          onDispose: model.dispose,
          builder: (dialog, update) => ReadAloudDialog(
            title: const Text('立绘生成设置'),
            content: Column(
              mainAxisSize: MainAxisSize.min,
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: [
                const Text('复用场景插图的图像提供商与模型。API Key、上传授权和预算在 AI 设置中管理。'),
                const SizedBox(height: 12),
                DropdownButtonFormField<String>(
                  key: const ValueKey('read-aloud-portrait-provider'),
                  initialValue: providerId,
                  isExpanded: true,
                  decoration: const InputDecoration(labelText: '图像提供商'),
                  items: [
                    for (final provider in settings.providers)
                      DropdownMenuItem(
                        value: provider.id,
                        child: Text(
                          provider.label,
                          overflow: TextOverflow.ellipsis,
                        ),
                      ),
                  ],
                  onChanged: (value) => update(() => providerId = value),
                ),
                const SizedBox(height: 12),
                TextField(
                  key: const ValueKey('read-aloud-portrait-model'),
                  controller: model,
                  decoration: const InputDecoration(labelText: '图像模型 ID'),
                ),
                TextButton(
                  onPressed: () => Navigator.pop(dialog, 'settings'),
                  child: const Text('打开 AI 设置'),
                ),
              ],
            ),
            actions: [
              TextButton(
                onPressed: () => Navigator.pop(dialog),
                child: const Text('取消'),
              ),
              FilledButton(
                onPressed: providerId == null
                    ? null
                    : () {
                        nextModel = model.text.trim();
                        Navigator.pop(dialog, 'save');
                      },
                child: const Text('保存'),
              ),
            ],
          ),
        ),
      );
      if (_current && action == 'save') {
        if (nextModel.isEmpty) {
          setState(() => _error = '请填写支持图像生成的模型 ID。');
        } else {
          await features.saveRoute(
            ReaderAiFeature.scene,
            route.copyWith(providerId: providerId, modelId: nextModel),
          );
        }
      } else if (mounted && _current && action == 'settings') {
        await Navigator.of(
          context,
        ).push<void>(MaterialPageRoute(builder: (_) => const AiSettingsPage()));
      }
    } catch (_) {
      if (mounted) setState(() => _error = 'AI 配置未能读取或保存，请在 AI 设置中检查。');
    }
  }

  Future<void> _generate() async {
    if (_busy ||
        widget.inputBusy ||
        !_current ||
        widget.bookId == null ||
        widget.chapterId == null) {
      return;
    }
    final prompt = widget.draft[widget.name].imagePrompt.trim();
    if (prompt.isEmpty) {
      await _edit(null);
      return;
    }
    String destination = '已配置的图像服务';
    if (widget.generator == null) {
      try {
        await ReaderAiFeaturesStore.instance.load();
        if (!_current) return;
        final route = ReaderAiFeaturesStore.instance.route(
          ReaderAiFeature.scene,
        );
        final provider = AiSettingsStore.instance.provider(route.providerId);
        if (provider == null || route.modelId.trim().isEmpty) {
          await _configure();
          return;
        }
        destination = '${provider.host}，模型 ${route.modelId}';
      } catch (_) {
        if (mounted) setState(() => _error = 'AI 配置未能读取，请先配置图像服务。');
        return;
      }
    }
    if (!mounted || !_current) return;
    final confirmed = await showDialog<bool>(
      context: context,
      builder: (dialog) => ReadAloudDialog(
        title: const Text('生成角色立绘？'),
        content: Text(
          '将角色名“${widget.name}”、以下提示词和本书已选绘画风格发送至 $destination。不会附带章节原文。服务商可能收费，生成结果先存入本次角色草稿。\n\n$prompt',
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(dialog, false),
            child: const Text('取消'),
          ),
          FilledButton(
            key: const ValueKey('read-aloud-portrait-generate-confirm'),
            onPressed: () => Navigator.pop(dialog, true),
            child: const Text('确认生成'),
          ),
        ],
      ),
    );
    if (!_current || confirmed != true) return;
    final request = _request = ReaderAiRequestCancellation();
    _working(true);
    setState(() => _error = null);
    Future<Uint8List> generate(bool overBudget) =>
        widget.generator?.call(prompt, overBudget, request) ??
        ReaderAiFeaturesStore.instance.generateCharacterPortrait(
          bookId: widget.bookId!,
          chapterId: widget.chapterId!,
          name: widget.name,
          prompt: prompt,
          confirmedOverBudget: overBudget,
          cancellation: request,
        );
    try {
      Uint8List bytes;
      try {
        bytes = await generate(false);
      } on AiNetworkException catch (error) {
        if (error.code != 'BUDGET_CONFIRM' ||
            !mounted ||
            !_current ||
            request.isCancelled) {
          rethrow;
        }
        final accepted = await showAiBudgetDialog(context, error.message);
        if (!_current || !accepted || request.isCancelled) return;
        bytes = await generate(true);
      }
      if (!_current || request.isCancelled) return;
      await widget.draft.addPortrait(
        widget.name,
        bytes,
        title:
            '${widget.name}立绘 ${widget.draft[widget.name].portraits.length + 1}',
        prompt: prompt,
        shouldKeep: () => _current && !request.isCancelled,
      );
    } on AiNetworkException catch (error) {
      if (mounted && !request.isCancelled) {
        setState(() => _error = error.message);
      }
    } catch (_) {
      if (mounted && !request.isCancelled) {
        setState(() => _error = '立绘未能生成或保存，原有相册已保留。');
      }
    } finally {
      if (identical(_request, request)) _request = null;
      _working(false);
    }
  }

  @override
  Widget build(BuildContext context) => AnimatedBuilder(
    animation: widget.draft,
    builder: (context, _) {
      final art = widget.draft[widget.name];
      final enabled = !_busy && !widget.inputBusy && widget.isCurrent();
      return Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          const SizedBox(height: 12),
          Text(
            '立绘相册 · ${art.portraits.length} 张',
            style: Theme.of(context).textTheme.titleSmall,
          ),
          for (final image in art.portraits)
            Padding(
              padding: const EdgeInsets.only(top: 12),
              child: Row(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Semantics(
                    button: true,
                    label: '预览${image.title.isEmpty ? '人物立绘' : image.title}',
                    child: InkWell(
                      onTap: () => _preview(image),
                      child: SizedBox(
                        width: 72,
                        child: ReadAloudCharacterPortrait(
                          art: ReadAloudCharacterArt(portraitPath: image.path),
                          style: widget.style,
                          eink: widget.eink,
                        ),
                      ),
                    ),
                  ),
                  const SizedBox(width: 10),
                  Expanded(
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: [
                        Text(image.title.isEmpty ? '未命名立绘' : image.title),
                        if (image.path == art.portraitPath) const Text('当前封面'),
                        if (image.prompt.isNotEmpty)
                          Text(
                            image.prompt,
                            maxLines: 2,
                            overflow: TextOverflow.ellipsis,
                            style: Theme.of(context).textTheme.bodySmall,
                          ),
                        Wrap(
                          spacing: 4,
                          children: [
                            TextButton(
                              key: ValueKey(
                                'read-aloud-portrait-cover-${image.id}',
                              ),
                              onPressed:
                                  enabled && image.path != art.portraitPath
                                  ? () => widget.draft.selectPortrait(
                                      widget.name,
                                      image.id,
                                    )
                                  : null,
                              child: const Text('设为封面'),
                            ),
                            TextButton(
                              key: ValueKey(
                                'read-aloud-portrait-edit-${image.id}',
                              ),
                              onPressed: enabled ? () => _edit(image) : null,
                              child: const Text('资料'),
                            ),
                            TextButton(
                              onPressed: enabled
                                  ? () => widget.onCrop(image.path)
                                  : null,
                              child: const Text('裁剪头像'),
                            ),
                            TextButton(
                              key: ValueKey(
                                'read-aloud-portrait-remove-${image.id}',
                              ),
                              onPressed: enabled ? () => _remove(image) : null,
                              child: const Text('移除'),
                            ),
                          ],
                        ),
                      ],
                    ),
                  ),
                ],
              ),
            ),
          Wrap(
            spacing: 4,
            children: [
              TextButton.icon(
                onPressed: enabled ? widget.onImport : null,
                icon: const Icon(LucideIcons.image_plus, size: 16),
                label: const Text('添加立绘'),
              ),
              TextButton(
                key: const ValueKey('read-aloud-portrait-prompt-edit'),
                onPressed: enabled ? () => _edit(null) : null,
                child: Text(art.imagePrompt.isEmpty ? '编辑生成提示词' : '修改生成提示词'),
              ),
              if (widget.bookId != null && widget.chapterId != null) ...[
                TextButton(
                  onPressed: enabled ? _configure : null,
                  child: const Text('AI 生成设置'),
                ),
                TextButton.icon(
                  key: const ValueKey('read-aloud-portrait-generate'),
                  onPressed: enabled ? _generate : null,
                  icon: const Icon(LucideIcons.sparkles, size: 16),
                  label: const Text('AI 生成立绘'),
                ),
              ],
            ],
          ),
          if (_busy)
            Row(
              children: [
                const Expanded(child: Text('正在生成立绘…')),
                TextButton(
                  key: const ValueKey('read-aloud-portrait-generate-stop'),
                  onPressed: () => _request?.cancel(),
                  child: const Text('停止生成'),
                ),
              ],
            ),
          if (_error != null)
            Text(
              _error!,
              style: TextStyle(color: Theme.of(context).colorScheme.error),
            ),
        ],
      );
    },
  );
}
