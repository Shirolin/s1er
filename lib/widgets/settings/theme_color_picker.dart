import 'package:flutter/material.dart';

import '../../theme/app_theme.dart';
import '../../theme/s1_haptics.dart';
import '../s1_ink_well.dart';

class ThemeColorPicker extends StatelessWidget {
  const ThemeColorPicker({
    super.key,
    required this.selectedKey,
    required this.onChanged,
  });

  final String selectedKey;
  final ValueChanged<String>? onChanged;

  static const _columns = 4;

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    final textTheme = Theme.of(context).textTheme;
    const presets = AppTheme.themePresets;
    final rowCount = (presets.length + _columns - 1) ~/ _columns;

    return Column(
      mainAxisSize: MainAxisSize.min,
      children: [
        for (var row = 0; row < rowCount; row++) ...[
          if (row > 0) const SizedBox(height: 12),
          Row(
            children: [
              for (var col = 0; col < _columns; col++)
                if (row * _columns + col < presets.length)
                  Expanded(
                    child: _ThemeColorOption(
                      preset: presets[row * _columns + col],
                      isSelected:
                          selectedKey == presets[row * _columns + col].key,
                      scheme: scheme,
                      textTheme: textTheme,
                      onTap: onChanged != null
                          ? () {
                              S1Haptics.selection();
                              onChanged!(presets[row * _columns + col].key);
                            }
                          : null,
                    ),
                  )
                else
                  const Spacer(),
            ],
          ),
        ],
      ],
    );
  }
}

class _ThemeColorOption extends StatelessWidget {
  const _ThemeColorOption({
    required this.preset,
    required this.isSelected,
    required this.scheme,
    required this.textTheme,
    required this.onTap,
  });

  final S1ThemeColorPreset preset;
  final bool isSelected;
  final ColorScheme scheme;
  final TextTheme textTheme;
  final VoidCallback? onTap;

  @override
  Widget build(BuildContext context) {
    final preview = AppTheme.colorSchemeFor(preset.key, scheme.brightness);

    return Semantics(
      label: '${preset.label}主题',
      selected: isSelected,
      button: onTap != null,
      // 内层 Tooltip 与下方标签会重复播报名称，上方 label 已完整，直接排除子树。
      excludeSemantics: true,
      child: Tooltip(
        message: preset.label,
        child: S1InkWell(
          onTap: onTap,
          borderRadius: S1Shape.medium,
          child: ConstrainedBox(
            constraints: const BoxConstraints(minWidth: 48, minHeight: 48),
            child: Padding(
              padding: const EdgeInsets.symmetric(horizontal: 2, vertical: 6),
              child: Column(
                mainAxisSize: MainAxisSize.min,
                children: [
                  _ThemeSwatchDisc(
                    preview: preview,
                    outerScheme: scheme,
                    isSelected: isSelected,
                  ),
                  const SizedBox(height: 6),
                  Text(
                    preset.label,
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                    style: textTheme.labelMedium?.copyWith(
                      color:
                          isSelected ? scheme.primary : scheme.onSurfaceVariant,
                      fontWeight: isSelected ? FontWeight.bold : null,
                    ),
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

/// M3 三色拼盘圆点：上半圆 primary、左下 secondaryContainer、右下当前模式画布 page。
class _ThemeSwatchDisc extends StatelessWidget {
  const _ThemeSwatchDisc({
    required this.preview,
    required this.outerScheme,
    required this.isSelected,
  });

  final ColorScheme preview;
  final ColorScheme outerScheme;
  final bool isSelected;

  static const _size = 44.0;

  @override
  Widget build(BuildContext context) {
    return Stack(
      alignment: Alignment.center,
      children: [
        AnimatedContainer(
          duration: S1Motion.short,
          width: _size,
          height: _size,
          decoration: BoxDecoration(
            shape: BoxShape.circle,
            border: Border.all(
              color: isSelected ? preview.primary : outerScheme.outlineVariant,
              width: isSelected ? 2 : 1,
            ),
            boxShadow: isSelected
                ? [
                    BoxShadow(
                      color: preview.primary.withValues(
                        alpha: S1Alpha.cardOverlay,
                      ),
                      blurRadius: 8,
                      spreadRadius: 2,
                    ),
                  ]
                : null,
          ),
          child: ClipOval(
            child: Column(
              children: [
                Expanded(
                  child: ColoredBox(
                    color: preview.primary,
                    child: const SizedBox.expand(),
                  ),
                ),
                Expanded(
                  child: Row(
                    children: [
                      Expanded(
                        child: ColoredBox(
                          color: preview.secondaryContainer,
                          child: const SizedBox.expand(),
                        ),
                      ),
                      Expanded(
                        child: ColoredBox(
                          color: S1Surface.page(preview),
                          child: const SizedBox.expand(),
                        ),
                      ),
                    ],
                  ),
                ),
              ],
            ),
          ),
        ),
        if (isSelected)
          AnimatedContainer(
            duration: S1Motion.short,
            width: 22,
            height: 22,
            decoration: BoxDecoration(
              color: preview.onPrimary,
              shape: BoxShape.circle,
            ),
            child: Icon(
              Icons.check,
              color: preview.primary,
              size: 15,
            ),
          ),
      ],
    );
  }
}
