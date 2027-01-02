import 'dart:async';
import 'dart:io';

import 'package:dio/dio.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:kanyingyin/services/tmdb/tmdb_error.dart';

void main() {
  final request = RequestOptions(
    path: 'https://example.invalid/season/3?api_key=private-key',
    headers: {'Authorization': 'Bearer private-token'},
  );

  test('按状态码显示中文提示，网络异常不带出请求地址、密钥、响应正文或调用栈', () {
    for (final (code, expected, retryable) in [
      (401, 'TMDB 授权无效，请检查设置', false),
      (403, 'TMDB 授权无效，请检查设置', false),
      (404, tmdbNotFoundMessage, false),
      (408, '连接超时，请检查网络后重试', true),
      (429, '请求过于频繁，请稍后重试', true),
      (503, 'TMDB 服务暂时不可用', true),
    ]) {
      final error = DioException.badResponse(
        statusCode: code,
        requestOptions: request,
        response: Response<String>(
            requestOptions: request, statusCode: code, data: 'private-body'),
      );
      expect(tmdbErrorMessage(error), expected);
      expect(isTmdbNotFound(error), code == 404);
      expect(isRetryableTmdbError(error), retryable);
    }
    for (final error in [
      TimeoutException('private'),
      DioException(
          requestOptions: request, type: DioExceptionType.receiveTimeout),
    ]) {
      expect(tmdbErrorMessage(error), '连接超时，请检查网络后重试');
    }
    for (final error in [
      const SocketException('private'),
      DioException(
          requestOptions: request, error: const SocketException('private')),
    ]) {
      expect(tmdbErrorMessage(error), '连接失败，请检查网络后重试');
      expect(isRetryableTmdbError(error), isTrue);
    }
  });

  test('保留面向用户的业务提示，包装后的原始诊断统一回退', () {
    const fallback = '无法加载剧集，请重试';
    for (final message in [
      '剧目已变化，请重新选择',
      '请先在设置中填写 TMDB API Key',
      '按 TMDB ID 搜索时请先选择电影或电视剧 / 综艺',
      'AI 服务返回 HTTP 401：请检查密钥与模型权限',
      'AI 返回格式不是有效 JSON，未采用结果',
      '自动整理目录深度超过 12 层',
    ]) {
      expect(tmdbErrorMessage(StateError(message)), message);
    }
    for (final error in [
      StateError('请求失败，DioException [bad response]'),
      StateError('读写失败，Bad state: private'),
      StateError(r'保存失败，D:\private\server.log'),
      StateError('请求地址为 https://example.invalid/?api_key=private'),
      StateError('密钥读取失败，API Key: private'),
      StateError('请求失败，ConnectionError [private]'),
      StateError('保存失败\n#0 private'),
      const FormatException('响应正文 private'),
    ]) {
      expect(tmdbErrorMessage(error, fallback: fallback), fallback);
    }
  });
}
