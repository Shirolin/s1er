class LoginRequiredException implements Exception {
  @override
  String toString() => 'LoginRequiredException';
}

class ServerMaintenanceException implements Exception {
  ServerMaintenanceException([this.message = '服务器维护中']);

  final String message;

  @override
  String toString() => message;
}

/// Discuz Mobile API 在无业务数据时返回的 `Message` 业务拦截
/// （如阅读权限不足 `thread_nopermission`、版块无权访问、主题不存在等）。
///
/// 与 [ServerMaintenanceException]（整站维护公告）区分，避免权限不足等正常
/// 业务拦截被误标为「论坛维护中」。
class DiscuzMessageException implements Exception {
  const DiscuzMessageException({
    required this.message,
    this.messageVal,
    this.requiresLogin = false,
  });

  final String message;
  final String? messageVal;

  /// 服务端以访客态（`member_uid == 0`）或登录类权限码拦截时为 `true`，
  /// 展示层可在保留服务端原文的同时提供「去登录」入口。
  final bool requiresLogin;

  bool get isPermissionDenied {
    final val = messageVal ?? '';
    return val.contains('nopermission') || val.endsWith('_denied');
  }

  @override
  String toString() => message;
}

/// 服务端 5xx（Discuz System Error / 网关错误 / 安全校验拒绝）。
///
/// 与 [ServerMaintenanceException] 区分：后者是服务器主动给出的公告原文，
/// 这里只是把 5xx 的响应体压成一句可展示的原因。原因**不进主文案**，
/// 只作为 [diagnosticDetail] 供错误页的「查看详情」折叠区展示。
class ServerBusyException implements Exception {
  const ServerBusyException({
    required this.statusCode,
    this.detail = '',
    this.securityRejected = false,
  });

  final int statusCode;

  /// 压缩后的响应体摘要（可能为空）。
  final String detail;

  /// 是否被 Discuz 安全校验拦截（非普通网关错误）。
  final bool securityRejected;

  /// 用户可见文案：不暴露服务端实现细节。
  String get message {
    if (securityRejected) return '论坛拒绝了本次请求，请稍后重试';
    return '服务器暂时不可用，请稍后再试';
  }

  /// 折叠区里的技术细节（HTTP 状态 + 服务端原文）。
  String get diagnosticDetail {
    final buffer = StringBuffer('HTTP $statusCode');
    if (securityRejected) {
      buffer.write('\nDiscuz 安全校验拒绝（请求含非法字符）');
    }
    if (detail.isNotEmpty) buffer.write('\n$detail');
    return buffer.toString();
  }

  @override
  String toString() => message;
}

class UpdateCheckException implements Exception {
  const UpdateCheckException(this.message, [this.cause]);

  final String message;
  final Object? cause;

  @override
  String toString() => message;
}

class HumanVerificationRequiredException implements Exception {
  const HumanVerificationRequiredException({
    this.requestUri,
    this.message = 'Stage1st 需要进行人机安全验证',
  });

  final Uri? requestUri;
  final String message;

  @override
  String toString() => message;
}
