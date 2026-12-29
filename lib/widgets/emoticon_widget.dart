import 'dart:collection';
import 'dart:math' as math;
import 'dart:typed_data';

import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../models/emoticon_catalog.dart';
import '../providers/image_bytes_provider.dart';
import '../providers/talker_provider.dart';

/// 显示 `[f:001]` / `f:001`：本地 asset 优先，失败再走带会话/ESA Cookie 的网络回退。
class EmoticonWidget extends StatelessWidget {
  const EmoticonWidget({
    super.key,
    required this.code,
    this.size = 24,
  });

  final String code;
  final double size;

  @override
  Widget build(BuildContext context) {
    final item = EmoticonCatalog.findByCode(code);
    final textTheme = Theme.of(context).textTheme;
    if (item == null) {
      return Text(code, style: textTheme.bodySmall);
    }
    return EmoticonImage(item: item, size: size);
  }
}

/// 面板与正文共用的表情图（asset → S1ImageBytesService 网络回退 → 实体文本）。
class EmoticonImage extends StatelessWidget {
  const EmoticonImage({
    super.key,
    required this.item,
    this.size = 32,
    this.onAssetError,
  });

  final EmoticonItem item;
  final double size;

  /// 本地 asset 读取失败时触发（供面板展示资源缺失提示）。
  final VoidCallback? onAssetError;

  static bool _loggedAssetFailure = false;

  static final LinkedHashMap<String, Uint8List> _memoryCache =
      LinkedHashMap<String, Uint8List>();
  static const int _maxMemoryEntries = 300;

  @visibleForTesting
  static void debugResetFallbackState() {
    _loggedAssetFailure = false;
    _memoryCache.clear();
  }

  static void _cacheBytes(String url, Uint8List bytes) {
    _memoryCache.remove(url);
    _memoryCache[url] = bytes;
    while (_memoryCache.length > _maxMemoryEntries) {
      _memoryCache.remove(_memoryCache.keys.first);
    }
  }

  @override
  Widget build(BuildContext context) {
    // 表情是正文的一部分，不是独立图片：不排除时整层文字会被并进
    // 一个 image 语义节点，读屏把整楼念成「图片」。
    return ExcludeSemantics(
      child: Image.asset(
        item.assetPath,
        width: size,
        height: size,
        fit: BoxFit.contain,
        errorBuilder: (context, error, stackTrace) {
          if (!_loggedAssetFailure) {
            _loggedAssetFailure = true;
            try {
              ProviderScope.containerOf(context, listen: false)
                  .read(talkerProvider)
                  .warning(
                    'Emoticon local asset load failed (${item.assetPath}): $error',
                  );
            } on StateError {
              // 无 ProviderScope 时仍走网络回退，只跳过日志。
            }
          }
          onAssetError?.call();
          return _EmoticonNetworkFallback(item: item, size: size);
        },
      ),
    );
  }
}

class _EmoticonNetworkFallback extends StatefulWidget {
  const _EmoticonNetworkFallback({
    required this.item,
    required this.size,
  });

  final EmoticonItem item;
  final double size;

  @override
  State<_EmoticonNetworkFallback> createState() =>
      _EmoticonNetworkFallbackState();
}

class _EmoticonNetworkFallbackState extends State<_EmoticonNetworkFallback> {
  Uint8List? _bytes;
  bool _loading = false;
  bool _failed = false;
  String? _loadedUrl;

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    _ensureLoaded();
  }

  @override
  void didUpdateWidget(covariant _EmoticonNetworkFallback oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.item.networkUrl != widget.item.networkUrl) {
      _loadedUrl = null;
      _bytes = null;
      _failed = false;
      _loading = false;
      _ensureLoaded();
    }
  }

  void _ensureLoaded() {
    final url = widget.item.networkUrl;
    if (_loadedUrl == url) return;
    _loadedUrl = url;

    final cached = EmoticonImage._memoryCache[url];
    if (cached != null) {
      _bytes = cached;
      _loading = false;
      _failed = false;
      return;
    }

    ProviderContainer? container;
    try {
      container = ProviderScope.containerOf(context, listen: false);
    } on StateError {
      container = null;
    }
    if (container == null) {
      _failed = true;
      _loading = false;
      return;
    }

    _loading = true;
    final service = container.read(s1ImageBytesServiceProvider);
    service.fetchBytes(url).then((data) {
      if (!mounted || widget.item.networkUrl != url) return;
      if (data != null && data.isNotEmpty) {
        EmoticonImage._cacheBytes(url, data);
        setState(() {
          _bytes = data;
          _loading = false;
          _failed = false;
        });
      } else {
        setState(() {
          _loading = false;
          _failed = true;
        });
      }
    }).catchError((Object _) {
      if (!mounted || widget.item.networkUrl != url) return;
      setState(() {
        _loading = false;
        _failed = true;
      });
    });
  }

  Widget _buildTextFallback(BuildContext context) {
    final textTheme = Theme.of(context).textTheme;
    return FittedBox(
      fit: BoxFit.scaleDown,
      child: Text(
        widget.item.entity,
        style: textTheme.bodySmall,
        maxLines: 1,
        softWrap: false,
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    final bytes = _bytes;
    if (bytes != null) {
      final cacheWidth = math.max(
        1,
        (widget.size * MediaQuery.devicePixelRatioOf(context)).round(),
      );
      return Image.memory(
        bytes,
        width: widget.size,
        height: widget.size,
        cacheWidth: cacheWidth,
        fit: BoxFit.contain,
        errorBuilder: (_, __, ___) => _buildTextFallback(context),
      );
    }
    if (_loading && !_failed) {
      return SizedBox(width: widget.size, height: widget.size);
    }
    return _buildTextFallback(context);
  }
}
