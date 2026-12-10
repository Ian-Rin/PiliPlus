import 'package:flutter/material.dart';
import 'package:flutter_smart_dialog/flutter_smart_dialog.dart';

/// 弱网模式: a video's picture keeps playback waiting on its lowest
/// quality, and the viewer is asked whether to go on with its sound alone
/// (PlPlayerController's watch). A bar at the foot of the screen, over the
/// player and not in its way: what is beside it is touched as before, and
/// it goes by itself when it is not answered.
abstract final class FlightAsk {
  static const _tag = 'flightAsk';
  static const _shownFor = Duration(seconds: 20);

  /// [onClosed]: with true when the viewer took the sound alone; with false
  /// when they went on waiting, did not answer, or it was taken down
  /// ([dismiss]).
  static void show({
    required String text,
    required void Function(bool soundOnly) onClosed,
  }) {
    dismiss();
    var closed = false;
    void close(bool soundOnly) {
      if (closed) return;
      closed = true;
      _close = null;
      // The dialog of this tag and nothing else (a loading, say, which
      // SmartStatus.smart would take down where there is no dialog).
      SmartDialog.dismiss(status: SmartStatus.dialog, tag: _tag);
      onClosed(soundOnly);
    }

    _close = close;

    SmartDialog.show(
      tag: _tag,
      keepSingle: true,
      alignment: Alignment.bottomCenter,
      maskColor: Colors.transparent,
      usePenetrate: true,
      clickMaskDismiss: false,
      backType: SmartBackType.ignore,
      displayTime: _shownFor,
      onDismiss: () => close(false),
      builder: (context) {
        final theme = Theme.of(context);
        return SafeArea(
          child: Card(
            margin: const EdgeInsets.all(12),
            color: theme.colorScheme.inverseSurface,
            child: Padding(
              padding: const EdgeInsets.fromLTRB(16, 4, 4, 4),
              child: Row(
                mainAxisSize: MainAxisSize.min,
                children: [
                  Flexible(
                    child: Text(
                      text,
                      style: TextStyle(
                        color: theme.colorScheme.onInverseSurface,
                      ),
                    ),
                  ),
                  const SizedBox(width: 8),
                  TextButton(
                    onPressed: () => close(true),
                    child: Text(
                      '只听声音',
                      style: TextStyle(color: theme.colorScheme.inversePrimary),
                    ),
                  ),
                  TextButton(
                    onPressed: () => close(false),
                    child: Text(
                      '继续等',
                      style: TextStyle(color: theme.colorScheme.inversePrimary),
                    ),
                  ),
                ],
              ),
            ),
          ),
        );
      },
    );
  }

  static void Function(bool soundOnly)? _close;

  /// Taken down unanswered, if it is shown.
  static void dismiss() => _close?.call(false);
}
