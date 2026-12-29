// ignore_for_file: deprecated_member_use, avoid_web_libraries_in_flutter, undefined_prefixed_name
import 'dart:math' as math;

import 'package:flutter/material.dart';

import 'avatar_fallback.dart';

Widget buildHtmlAvatar(
  BuildContext context,
  String url,
  double radius,
  String fallback,
) {
  final size = radius * 2;
  final cacheWidth = math.max(
    1,
    (size * MediaQuery.devicePixelRatioOf(context)).round(),
  );
  return ClipOval(
    child: Image.network(
      url,
      width: size,
      height: size,
      cacheWidth: cacheWidth,
      fit: BoxFit.cover,
      errorBuilder: (_, __, ___) => AvatarFallbackLetter(
        radius: radius,
        letter: fallback,
      ),
    ),
  );
}
