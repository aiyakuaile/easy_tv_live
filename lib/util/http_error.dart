import 'package:dio/dio.dart';

import '../generated/l10n.dart';

/// HTTP 请求失败的统一分类：状态码是服务端明确答复，不能一律按
/// 网络错误处理——404/410 是资源不存在/已失效，401 是需要登录，
/// 403 多为防盗链/地区限制拒绝访问（不是没登录），
/// 5xx 是服务异常，只有超时/连接失败才是网络问题。
/// [code] 给界面层（vodFriendlyError）再分类，[message] 可直接展示。
({String code, String message}) httpStatusClassification(int? status) {
  if (status == 404 || status == 410) {
    return (code: 'NOT_FOUND', message: S.current.vodErrorResourceNotFound);
  }
  if (status == 401) {
    return (code: 'AUTH_REQUIRED', message: S.current.vodErrorLoginRequired);
  }
  if (status == 403) {
    return (code: 'FORBIDDEN', message: S.current.vodErrorForbidden);
  }
  if (status == 429) {
    return (code: 'RATE_LIMIT', message: S.current.vodErrorRateLimited);
  }
  if (status != null && status >= 500) {
    return (code: 'UPSTREAM_ERROR', message: S.current.vodErrorServer);
  }
  if (status != null && status >= 400) {
    return (code: 'SOURCE_UNAVAILABLE', message: S.current.vodErrorSourceUnavailable);
  }
  // 2xx/3xx 还判失败，说明是内容形态不对（HTML 错误页、纯文本报错等），
  // 不是网络问题，按内容解析失败处理。
  return (code: 'UPSTREAM_CHANGED', message: S.current.vodErrorParseFailed);
}

/// 只有状态码能定性的失败才返回文案，其余返回 null 交给调用方兜底。
String? httpStatusFriendlyError(int? status) {
  if (status == null || status < 400) return null;
  return httpStatusClassification(status).message;
}

/// Dio 异常分类：先看类型（超时/连接），badResponse 再看状态码。
({String code, String message}) dioErrorClassification(DioException e) {
  switch (e.type) {
    case DioExceptionType.connectionTimeout:
    case DioExceptionType.sendTimeout:
    case DioExceptionType.receiveTimeout:
    case DioExceptionType.transformTimeout:
      return (code: 'TIMEOUT', message: S.current.vodSourceTimeout);
    case DioExceptionType.badResponse:
      return httpStatusClassification(e.response?.statusCode);
    case DioExceptionType.cancel:
      return (code: 'CANCELLED', message: S.current.netCancel);
    case DioExceptionType.connectionError:
    case DioExceptionType.badCertificate:
    case DioExceptionType.unknown:
      // 连接不上、DNS、证书等才是真正的网络错误。
      // unknown 里也可能裹着带状态码的响应，有就按状态码定性。
      final status = e.response?.statusCode;
      if (status != null && status >= 400) return httpStatusClassification(status);
      return (code: 'NETWORK', message: S.current.vodNetworkError);
  }
}
