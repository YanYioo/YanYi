import 'package:flutter/material.dart';
import 'package:localsend_app/provider/persistence_provider.dart';
import 'package:refena_flutter/refena_flutter.dart';

const _min = 80;
const _max = 150;
const _step = 5;

final _percentProvider = NotifierProvider<_TextPercent, int>((ref) => _TextPercent(ref.read(persistenceProvider)));

class _TextPercent extends PureNotifier<int> {
  final PersistenceService preferences;
  _TextPercent(this.preferences);

  @override
  int init() => preferences.getInterfaceTextPercent().clamp(_min, _max);

  void preview(double value) => state = value.round().clamp(_min, _max);

  Future<void> save(double value) async {
    preview(value);
    await preferences.setInterfaceTextPercent(state);
  }
}

// Apply the user's percentage to the OS curve, including Android nonlinear scaling.
class _RelativeScaler extends TextScaler {
  final TextScaler system;
  final int percent;
  const _RelativeScaler(this.system, this.percent);

  @override
  double scale(double fontSize) => system.scale(fontSize) * percent / 100;

  @override
  double get textScaleFactor => scale(14) / 14;

  @override
  bool operator ==(Object other) => other is _RelativeScaler && other.system == system && other.percent == percent;

  @override
  int get hashCode => Object.hash(system, percent);
}

class InterfaceTextSize extends StatelessWidget {
  final Widget child;
  const InterfaceTextSize({super.key, required this.child});

  @override
  Widget build(BuildContext context) {
    final media = MediaQuery.of(context);
    final percent = context.watch(_percentProvider);
    // Keep the same widget ancestry at 100% so changing size preserves routes and input.
    final scaler = percent == 100 ? media.textScaler : _RelativeScaler(media.textScaler, percent);
    return MediaQuery(
      data: media.copyWith(textScaler: scaler),
      child: child,
    );
  }
}

class InterfaceTextSetting extends StatelessWidget {
  const InterfaceTextSetting({super.key});

  @override
  Widget build(BuildContext context) {
    final percent = context.watch(_percentProvider);
    final controller = context.ref.notifier(_percentProvider);
    final theme = Theme.of(context);
    final desktop = theme.platform == TargetPlatform.windows;
    final label = Text('界面字号', style: theme.textTheme.titleSmall);
    final value = Text('$percent%', style: theme.textTheme.labelLarge?.copyWith(color: theme.colorScheme.primary));
    final reset = IconButton(
      tooltip: '恢复默认字号',
      onPressed: percent == 100 ? null : () => controller.save(100),
      icon: const Icon(Icons.restart_alt_rounded, size: 20),
    );
    final slider = Row(
      children: [
        IconButton(
          tooltip: '减小字号',
          icon: const Icon(Icons.remove_rounded, size: 20),
          onPressed: percent <= _min ? null : () => controller.save((percent - _step).toDouble()),
        ),
        Expanded(
          child: Slider(
            value: percent.toDouble(),
            min: _min.toDouble(),
            max: _max.toDouble(),
            divisions: (_max - _min) ~/ _step,
            semanticFormatterCallback: (n) => "${n.round()}%",
            onChanged: controller.preview,
            onChangeEnd: controller.save,
          ),
        ),
        IconButton(
          tooltip: '增大字号',
          icon: const Icon(Icons.add_rounded, size: 20),
          onPressed: percent >= _max ? null : () => controller.save((percent + _step).toDouble()),
        ),
      ],
    );
    return Card(
      child: Padding(
        padding: EdgeInsets.symmetric(horizontal: desktop ? 12 : 8, vertical: desktop ? 6 : 2),
        child: LayoutBuilder(
          builder: (context, size) {
            // Keep the slider in place throughout a drag across size thresholds.
            final scale = MediaQuery.textScalerOf(context);
            final baseSize = (scale is _RelativeScaler ? scale.system : scale).scale(14);
            if (size.maxWidth >= 265 + baseSize.ceil() * 14) {
              return Row(
                children: [
                  label,
                  const SizedBox(width: 12),
                  Expanded(child: slider),
                  const SizedBox(width: 10),
                  value,
                  reset,
                ],
              );
            }
            return Column(
              children: [
                Row(
                  children: [
                    Expanded(child: label),
                    value,
                    reset,
                  ],
                ),
                slider,
              ],
            );
          },
        ),
      ),
    );
  }
}
