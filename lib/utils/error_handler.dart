import 'dart:async';
import 'package:dio/dio.dart';
import '../models/app_exceptions.dart';
import '../services/talker.dart';

/// 将技术异常转换为用户友好消息，同时通过 Talker 记录完整错误细节。
///
/// 设计原则：
/// - 用户看到的：可操作的提示（如"网络连接失败，请检查网络"）
/// - 开发者看到的：完整异常栈（通过 Talker 日志）
String friendlyError(Object error, [String? context, StackTrace? stackTrace]) {
  final label = context != null ? '[$context] ' : '';
  talker.handle(error, stackTrace, '$label 原始错误');

  return userFacingError(error);
}

/// [S1HttpClient] 会把错误体内可提取的服务器公告包成
/// `DioException(error: ServerMaintenanceException)`，5xx 无公告时包成
/// `DioException(error: ServerBusyException)`，ESA 拦截时包成
/// `DioException(error: HumanVerificationRequiredException)`；展示层统一先解包。
Object unwrapServerNotice(Object error) {
  if (error is DioException) {
    final inner = error.error;
    if (inner is ServerMaintenanceException ||
        inner is ServerBusyException ||
        inner is HumanVerificationRequiredException) {
      return inner!;
    }
  }
  return error;
}

/// 将异常转换为可直接展示给用户的文案，不记录日志。
String userFacingError(Object error) {
  final effective = unwrapServerNotice(error);
  if (effective is HumanVerificationRequiredException) {
    return effective.message;
  }
  if (effective is ServerMaintenanceException) {
    return effective.message;
  }
  if (effective is DiscuzMessageException) {
    return effective.message;
  }
  if (effective is ServerBusyException) {
    return effective.message;
  }

  if (effective is DioException) {
    return _mapDioError(effective);
  }

  if (effective is FormatException) {
    return '数据解析失败，请重试';
  }

  if (effective is TimeoutException) {
    return '请求超时，请检查网络后重试';
  }

  return '操作失败，请重试';
}

/// 这些属于服务端明确的业务/权限/维护/人机拦截，自动指数退避重试只会白耗
/// S1 限速配额并把页面拖在骨架屏；应直接落入错误态由用户手动操作。
bool shouldSkipProviderAutoRetry(Object error) {
  final effective = unwrapServerNotice(error);
  return effective is DiscuzMessageException ||
      effective is LoginRequiredException ||
      effective is ServerMaintenanceException ||
      effective is HumanVerificationRequiredException;
}

/// 发帖/回帖等写操作在超时或连接中断时不应一律视为明确失败。
bool isTransportUncertainError(Object error) {
  if (error is TimeoutException) return true;
  if (error is DioException) {
    switch (error.type) {
      case DioExceptionType.connectionTimeout:
      case DioExceptionType.sendTimeout:
      case DioExceptionType.receiveTimeout:
      case DioExceptionType.connectionError:
        return true;
      default:
        return false;
    }
  }
  return false;
}

String _mapDioError(DioException e) {
  switch (e.type) {
    case DioExceptionType.connectionTimeout:
    case DioExceptionType.sendTimeout:
    case DioExceptionType.receiveTimeout:
      return '连接超时，请检查网络后重试';
    case DioExceptionType.connectionError:
      return '无法连接到服务器，请检查网络';
    case DioExceptionType.badResponse:
      return _mapBadResponse(e.response?.statusCode);
    case DioExceptionType.cancel:
      return '请求已取消';
    case DioExceptionType.unknown:
      if (e.message?.contains('XMLHttpRequest') == true) {
        return '网络请求失败，请检查网络连接';
      }
      return '网络异常，请重试';
    default:
      return '网络异常，请重试';
  }
}

String _mapBadResponse(int? statusCode) {
  if (statusCode == null) return '服务器响应异常';
  switch (statusCode) {
    case 400:
      return '请求格式错误';
    case 401:
    case 403:
      return '登录已过期，请重新登录';
    case 404:
      return '请求的资源不存在';
    case 500:
    case 502:
    case 503:
      return '服务器暂时不可用，请稍后再试';
    default:
      return '服务器响应异常 ($statusCode)';
  }
}
