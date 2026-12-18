import 'package:dio/dio.dart';
import 'package:easy_tv_live/generated/l10n.dart';
import 'package:easy_tv_live/util/http_error.dart';
import 'package:flutter/widgets.dart';
import 'package:flutter_test/flutter_test.dart';

DioException _dio(DioExceptionType type, {int? status}) {
  final options = RequestOptions(path: 'https://example.com/x');
  return DioException(
    requestOptions: options,
    type: type,
    response: status == null ? null : Response(requestOptions: options, statusCode: status),
  );
}

void main() {
  setUpAll(() async {
    await S.load(const Locale('zh', 'CN'));
  });

  group('dioErrorClassification', () {
    test('404/410 资源不存在，不是网络错误', () {
      for (final status in [404, 410]) {
        final c = dioErrorClassification(_dio(DioExceptionType.badResponse, status: status));
        expect(c.code, 'NOT_FOUND');
        expect(c.message, '资源不存在或已失效，请切换其他源');
      }
    });

    test('403 无权限、429 限流、5xx 服务异常', () {
      expect(dioErrorClassification(_dio(DioExceptionType.badResponse, status: 403)).code, 'FORBIDDEN');
      expect(dioErrorClassification(_dio(DioExceptionType.badResponse, status: 429)).code, 'RATE_LIMIT');
      expect(dioErrorClassification(_dio(DioExceptionType.badResponse, status: 503)).code, 'UPSTREAM_ERROR');
      expect(dioErrorClassification(_dio(DioExceptionType.badResponse, status: 400)).code, 'SOURCE_UNAVAILABLE');
    });

    test('超时与连接失败才归网络类', () {
      expect(dioErrorClassification(_dio(DioExceptionType.receiveTimeout)).code, 'TIMEOUT');
      expect(dioErrorClassification(_dio(DioExceptionType.connectionError)).code, 'NETWORK');
      expect(dioErrorClassification(_dio(DioExceptionType.unknown)).code, 'NETWORK');
    });

    test('2xx 内容不合格是解析失败，不是网络错误', () {
      expect(dioErrorClassification(_dio(DioExceptionType.badResponse, status: 200)).code, 'UPSTREAM_CHANGED');
    });
  });

  test('httpStatusFriendlyError 只定性 4xx/5xx', () {
    expect(httpStatusFriendlyError(404), '资源不存在或已失效，请切换其他源');
    expect(httpStatusFriendlyError(200), isNull);
    expect(httpStatusFriendlyError(null), isNull);
  });
}
