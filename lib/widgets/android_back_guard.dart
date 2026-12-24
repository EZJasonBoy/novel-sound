import 'package:flutter/services.dart';
import 'package:material_ui/material_ui.dart';

import '../services/app_log.dart';
import '../services/desktop_platform.dart';
import 'root_back_coordinator.dart';

/// Owns the Android exit confirmation on the home route. Pushed routes
/// continue to receive Back directly from Flutter's Navigator.
class AndroidBackGuard extends StatefulWidget {
  const AndroidBackGuard({
    super.key,
    required this.controller,
    required this.child,
    this.now,
    this.onExitApp,
  });

  final RootBackCoordinatorController controller;
  final Widget child;
  final DateTime Function()? now;
  final VoidCallback? onExitApp;

  @override
  State<AndroidBackGuard> createState() => _AndroidBackGuardState();
}

class _AndroidBackGuardState extends State<AndroidBackGuard>
    with WidgetsBindingObserver {
  static const _window = Duration(seconds: 2);
  DateTime? _firstBack;
  ScaffoldFeatureController<SnackBar, SnackBarClosedReason>? _prompt;
  bool _visible = false;

  @override
  void initState() {
    super.initState();
    widget.controller.onResetExit = _reset;
    WidgetsBinding.instance.addObserver(this);
  }

  @override
  void didUpdateWidget(AndroidBackGuard oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.controller != widget.controller) {
      oldWidget.controller.onResetExit = null;
      _reset();
      widget.controller.onResetExit = _reset;
    }
  }

  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    _reset();
  }

  @override
  void dispose() {
    WidgetsBinding.instance.removeObserver(this);
    widget.controller.onResetExit = null;
    super.dispose();
  }

  void _reset() {
    _firstBack = null;
    final prompt = _prompt;
    if (prompt == null || !_visible) return;
    // Navigation and startup changes can occur during build.
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (mounted && _prompt == prompt) {
        _prompt = null;
        prompt.close();
      }
    });
  }

  void _onBack(bool didPop, Object? result) {
    if (didPop) return;
    final route = ModalRoute.of(context);
    final coordinator = widget.controller;
    if (route == null ||
        !route.isCurrent ||
        !route.isFirst ||
        coordinator.isLeaving ||
        (route.secondaryAnimation?.isDismissed == false)) {
      _reset();
      AppLog.i('navigation', 'back ignored during route transition');
      return;
    }
    if (coordinator.shouldYield()) {
      _reset();
      AppLog.i('navigation', 'back handled by active tab');
      return;
    }
    final now = (widget.now ?? DateTime.now)();
    final elapsed = _firstBack == null ? null : now.difference(_firstBack!);
    if (elapsed != null && !elapsed.isNegative && elapsed <= _window) {
      _reset();
      AppLog.i(
        'navigation',
        'exit double_back elapsedMs=${elapsed.inMilliseconds}',
      );
      (widget.onExitApp ?? SystemNavigator.pop)();
      return;
    }

    _firstBack = now;
    AppLog.i('navigation', 'back root confirmation');
    final messenger = ScaffoldMessenger.of(context);
    messenger.removeCurrentSnackBar();
    _visible = false;
    late final ScaffoldFeatureController<SnackBar, SnackBarClosedReason> prompt;
    prompt = messenger.showSnackBar(
      SnackBar(
        key: const ValueKey('root-exit-confirm-snackbar'),
        content: const Text('再按一次退出应用'),
        duration: _window,
        onVisible: () {
          // Only close our own prompt after it has reached the front of the queue.
          if (_prompt != prompt) return;
          _visible = true;
          if (_firstBack == null) _reset();
        },
      ),
    );
    _prompt = prompt;
    prompt.closed.then((_) {
      if (_prompt == prompt) _prompt = null;
    });
  }

  @override
  Widget build(BuildContext context) {
    if (!isAndroidPlatform) return widget.child;
    return RootBackCoordinator(
      controller: widget.controller,
      child: PopScope<Object?>(
        canPop: false,
        onPopInvokedWithResult: _onBack,
        child: widget.child,
      ),
    );
  }
}
