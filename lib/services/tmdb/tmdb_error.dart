import 'dart:async';
import 'dart:io';

import 'package:dio/dio.dart';

const tmdbNotFoundMessage = '未找到对应的作品或季度资料';
const tmdbIncompleteSeasonMessage = '当前季度资料不完整，请选择其他季度';

bool isTmdbNotFound(Object error) =>
    error is DioException && error.response?.statusCode == 404;

bool isRetryableTmdbError(Object error) {
  if (error is! DioException) return true;
  final code = error.response?.statusCode;
  return code == null || code == 408 || code == 429 || code >= 500;
}

// 只放行业务文案中使用的词和标点，避免把嵌套异常、路径或请求参数带到界面。
final _businessMessage = RegExp(
  r'^(?:[\u3400-\u9fff，。、“”《》（）！？ ]|TMDB|API Key|AI|ID| / |'
  r'HTTP [1-5]\d{2}：|JSON|choices|Chat Completions|超过 \d{1,6} [层个])+$',
);

/// 网络错误只依据类型与状态码生成提示，避免把请求地址、密钥或响应正文显示给用户。
String tmdbErrorMessage(
  Object error, {
  String fallback = 'TMDB 请求失败，请检查网络后重试',
}) {
  const timeout = '连接超时，请检查网络后重试';
  const connectionFailure = '连接失败，请检查网络后重试';
  if (error is TimeoutException) return timeout;
  if (error is SocketException) return connectionFailure;
  if (error is DioException) {
    return switch (error.response?.statusCode ?? 0) {
      401 || 403 => 'TMDB 授权无效，请检查设置',
      404 => tmdbNotFoundMessage,
      408 => timeout,
      429 => '请求过于频繁，请稍后重试',
      >= 500 && < 600 => 'TMDB 服务暂时不可用',
      _ => switch (error.type) {
          DioExceptionType.connectionTimeout ||
          DioExceptionType.sendTimeout ||
          DioExceptionType.receiveTimeout =>
            timeout,
          DioExceptionType.connectionError => connectionFailure,
          DioExceptionType.cancel => '请求已取消',
          _ when error.error is SocketException => connectionFailure,
          _ => fallback,
        },
    };
  }
  if (error is StateError) {
    final message = error.message.trim();
    if (message.length <= 160 &&
        RegExp(r'[\u3400-\u9fff]').hasMatch(message) &&
        _businessMessage.hasMatch(message)) {
      return message;
    }
  }
  return fallback;
}
