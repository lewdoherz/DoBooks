import 'package:flutter/material.dart';
import 'package:flutter/services.dart';

/// A focus outline shared by touch, keyboard and D-pad controls.
class RemoteFocusFrame extends StatefulWidget {
  const RemoteFocusFrame({super.key, required this.child});
  final Widget child;

  @override
  State<RemoteFocusFrame> createState() => _RemoteFocusFrameState();
}

class _RemoteFocusFrameState extends State<RemoteFocusFrame> {
  bool _focused = false;

  @override
  Widget build(BuildContext context) => Focus(
    canRequestFocus: false,
    skipTraversal: true,
    onFocusChange: (value) {
      setState(() => _focused = value);
      if (value) {
        WidgetsBinding.instance.addPostFrameCallback((_) {
          if (mounted) {
            Scrollable.ensureVisible(
              context,
              alignmentPolicy: ScrollPositionAlignmentPolicy.keepVisibleAtEnd,
            );
          }
        });
      }
    },
    child: Container(
      foregroundDecoration: BoxDecoration(
        borderRadius: BorderRadius.circular(8),
        border: Border.all(
          width: 3,
          color: _focused
              ? Theme.of(context).colorScheme.onSurface
              : Colors.transparent,
        ),
      ),
      child: widget.child,
    ),
  );
}

/// Does not open a system keyboard; every edit is possible with arrows/Select.
Future<String?> showRemoteInput(
  BuildContext context, {
  required String label,
  required String value,
  bool numeric = false,
}) => showDialog<String>(
  context: context,
  builder: (_) => _RemoteInput(label: label, value: value, numeric: numeric),
);

class _RemoteInput extends StatefulWidget {
  const _RemoteInput({
    required this.label,
    required this.value,
    required this.numeric,
  });
  final String label, value;
  final bool numeric;

  @override
  State<_RemoteInput> createState() => _RemoteInputState();
}

class _RemoteInputState extends State<_RemoteInput> {
  late String _value = widget.value;
  bool _uppercase = false;

  void _append(String text) {
    if (widget.numeric && _value.length + text.length > 6) return;
    setState(() => _value += text);
  }

  @override
  Widget build(BuildContext context) {
    final keys = widget.numeric
        ? '1234567890'.split('')
        : '${_uppercase ? 'ABCDEFGHIJKLMNOPQRSTUVWXYZ' : 'abcdefghijklmnopqrstuvwxyz'}0123456789.:/-[]'
              .split('');
    return Shortcuts(
      shortcuts: const {
        SingleActivator(LogicalKeyboardKey.select): ActivateIntent(),
        SingleActivator(LogicalKeyboardKey.enter): ActivateIntent(),
      },
      child: AlertDialog(
        title: Text(widget.label),
        content: SizedBox(
          width: 620,
          child: ConstrainedBox(
            constraints: BoxConstraints(
              maxHeight: MediaQuery.sizeOf(context).height * .62,
            ),
            child: SingleChildScrollView(
              child: Column(
                mainAxisSize: MainAxisSize.min,
                children: [
                  Semantics(
                    liveRegion: true,
                    child: Container(
                      width: double.infinity,
                      padding: const EdgeInsets.all(12),
                      color: Theme.of(context)
                          .colorScheme
                          .surfaceContainerHighest,
                      child: Text(
                        _value.isEmpty ? '—' : _value,
                        key: const ValueKey('remote-input-value'),
                        style: Theme.of(context).textTheme.titleLarge,
                        softWrap: true,
                      ),
                    ),
                  ),
                  const SizedBox(height: 12),
                  LayoutBuilder(
                    builder: (context, constraints) {
                      final columns = widget.numeric ? 5 : 10;
                      final width =
                          (constraints.maxWidth - (columns - 1) * 4) / columns;
                      return Wrap(
                        spacing: 4,
                        runSpacing: 4,
                        children: [
                          for (var i = 0; i < keys.length; i++)
                            SizedBox(
                              width: width,
                              height: width / 1.25,
                              child: RemoteFocusFrame(
                                child: OutlinedButton(
                                  key: ValueKey('remote-key-${keys[i]}'),
                                  autofocus: i == 0,
                                  style: OutlinedButton.styleFrom(
                                    padding: EdgeInsets.zero,
                                  ),
                                  onPressed: () => _append(keys[i]),
                                  child: Text(
                                    keys[i],
                                    style: const TextStyle(fontSize: 20),
                                  ),
                                ),
                              ),
                            ),
                        ],
                      );
                    },
                  ),
                  Wrap(
                    spacing: 8,
                    runSpacing: 8,
                    children: [
                      RemoteFocusFrame(
                        child: OutlinedButton(
                          onPressed: () => setState(() {
                            if (_value.isNotEmpty) {
                              _value = _value.substring(0, _value.length - 1);
                            }
                          }),
                          child: const Text('Delete last'),
                        ),
                      ),
                      RemoteFocusFrame(
                        child: OutlinedButton(
                          onPressed: () => setState(() => _value = ''),
                          child: const Text('Clear'),
                        ),
                      ),
                      if (!widget.numeric) ...[
                        RemoteFocusFrame(
                          child: OutlinedButton(
                            onPressed: () =>
                                setState(() => _uppercase = !_uppercase),
                            child: const Text('Shift'),
                          ),
                        ),
                        RemoteFocusFrame(
                          child: OutlinedButton(
                            onPressed: () => _append(' '),
                            child: const Text('Space'),
                          ),
                        ),
                        for (final prefix in ['https://', 'http://'])
                          RemoteFocusFrame(
                            child: OutlinedButton(
                              onPressed: () => _append(prefix),
                              child: Text(prefix),
                            ),
                          ),
                      ],
                    ],
                  ),
                  const SizedBox(height: 12),
                  Row(
                    mainAxisAlignment: MainAxisAlignment.end,
                    children: [
                      RemoteFocusFrame(
                        child: TextButton(
                          onPressed: () => Navigator.pop(context),
                          child: const Text('Cancel'),
                        ),
                      ),
                      RemoteFocusFrame(
                        child: FilledButton(
                          key: const ValueKey('remote-input-done'),
                          onPressed: () => Navigator.pop(context, _value),
                          child: const Text('Done'),
                        ),
                      ),
                    ],
                  ),
                ],
              ),
            ),
          ),
        ),
      ),
    );
  }
}
