import 'dart:convert';

import 'dart:io';

import 'package:dio/dio.dart';
import 'package:easy_tv_live/util/github_proxy.dart';
import 'package:easy_tv_live/util/http_error.dart';
import 'package:easy_tv_live/util/log_util.dart';
import 'package:flutter/widgets.dart';
import 'package:flutter_easyloading_plus/flutter_easyloading_plus.dart';

import '../generated/l10n.dart';
import '../widget/app_toast.dart';

class HttpUtil {
  static final HttpUtil _instance = HttpUtil._();
  late Dio _dio;
  BaseOptions options = BaseOptions(connectTimeout: const Duration(seconds: 10), receiveTimeout: const Duration(seconds: 10));

  CancelToken cancelToken = CancelToken();

  factory HttpUtil() {
    return _instance;
  }

  HttpUtil._() {
    _dio = Dio(options)
      ..interceptors.add(LogInterceptor(requestBody: true, requestHeader: false, responseBody: false, logPrint: LogUtil.v));
  }

  Future<T?> postRequest<T>(
    String path, {
    Object? data,
    Options? options,
    CancelToken? cancelToken,
    ProgressCallback? onReceiveProgress,
    bool isShowLoading = true,
  }) async {
    LogUtil.v('PostRequest::::::$path');
    if (isShowLoading) EasyLoading.show();
    try {
      final response = await _dio.post<T>(
        path,
        data: data,
        options: options,
        cancelToken: cancelToken,
        onReceiveProgress: onReceiveProgress,
      );
      return response.data;
    } on DioException catch (e) {
      formatError(e, isShowLoading);
      return null;
    } catch (e) {
      // 非 DioException（如类型转换/解析抛错）也不能让 loading 卡住或异常穿透。
      LogUtil.v('PostRequest failed: $e');
      if (isShowLoading) AppToast.error(S.current.vodNetworkError);
      return null;
    } finally {
      if (isShowLoading) EasyLoading.dismiss();
    }
  }

  /// GET 请求。GitHub 地址按数据代理设置走一条线路：默认关闭直连，
  /// 用户手动选了代理线路才走那一条，失败不自动换线。
  /// [validator] 可进一步判定内容是否有效（如版本文件必须含 latest_version），
  /// 不合格视为失败；非 GitHub 地址同样校验。
  Future<T?> getRequest<T>(
    String path, {
    Map<String, dynamic>? queryParameters,
    Options? options,
    CancelToken? cancelToken,
    ProgressCallback? onReceiveProgress,
    bool isShowLoading = true,
    bool Function(dynamic data)? validator,
  }) async {
    if (isShowLoading) EasyLoading.show();
    try {
      final data = await _getWithRoutes<T>(
        path,
        queryParameters: queryParameters,
        options: options,
        cancelToken: cancelToken,
        onReceiveProgress: onReceiveProgress,
        validator: validator,
      );
      return data;
    } on DioException catch (e) {
      formatError(e, isShowLoading);
      return null;
    } catch (e) {
      LogUtil.v('GetRequest failed: $e');
      if (isShowLoading) AppToast.error(S.current.vodNetworkError);
      return null;
    } finally {
      // 非 DioException 异常（如校验/解析抛错）也不能让 loading 卡住。
      if (isShowLoading) EasyLoading.dismiss();
    }
  }

  /// 同 [getRequest] 但失败抛 [DioException]（不弹提示、不吞状态码），
  /// 调用方按状态码分类：404 资源不存在、403 无权限、5xx 服务异常，
  /// 不要一律按网络错误处理。
  Future<T?> getRequestStrict<T>(
    String path, {
    Map<String, dynamic>? queryParameters,
    Options? options,
    CancelToken? cancelToken,
    ProgressCallback? onReceiveProgress,
    bool Function(dynamic data)? validator,
  }) {
    return _getWithRoutes<T>(
      path,
      queryParameters: queryParameters,
      options: options,
      cancelToken: cancelToken,
      onReceiveProgress: onReceiveProgress,
      validator: validator,
    );
  }

  Future<T?> _getWithRoutes<T>(
    String path, {
    Map<String, dynamic>? queryParameters,
    Options? options,
    CancelToken? cancelToken,
    ProgressCallback? onReceiveProgress,
    bool Function(dynamic data)? validator,
  }) async {
    if (!GithubProxy.isGithubUrl(path)) {
      final response = await _dio.get<T>(
        path,
        queryParameters: queryParameters,
        options: options,
        cancelToken: cancelToken,
        onReceiveProgress: onReceiveProgress,
      );
      final data = response.data;
      // 带 validator 的请求（如影视插件订阅）非 GitHub 地址也校验内容，
      // HTML 错误页不放行；没带 validator 的老调用方行为不变。
      if (validator != null && (data == null || _looksLikeHtmlErrorPage(data) || !validator(data))) {
        throw DioException(
          requestOptions: response.requestOptions,
          type: DioExceptionType.badResponse,
          response: response,
          error: S.current.invalidResponseContent,
        );
      }
      return data;
    }

    final candidate = GithubProxy.candidateFor(path);
    // GitHub 小文件统一按纯文本收，避免各线路 content-type 不同导致
    // Dio 一会儿解成 Map 一会儿给 String，调用方解析不一致。
    final plainOptions = (options ?? Options()).copyWith(responseType: options?.responseType ?? ResponseType.plain);
    final response = await _dio.get<T>(
      candidate.url,
      queryParameters: queryParameters,
      options: plainOptions,
      cancelToken: cancelToken,
      onReceiveProgress: onReceiveProgress,
    );
    final data = response.data;
    if (data == null || _looksLikeHtmlErrorPage(data) || (validator != null && !validator(data))) {
      throw DioException(
        requestOptions: response.requestOptions,
        type: DioExceptionType.badResponse,
        response: response,
        error: S.current.routeInvalidResponseContent(candidate.route.label),
      );
    }
    return data;
  }

  /// 代理挂了时常返回 200 的 HTML 错误页，识别出来当失败处理。
  bool _looksLikeHtmlErrorPage(dynamic data) {
    if (data is! String) return false;
    final head = data.trimLeft().toLowerCase();
    return head.startsWith('<!doctype html') || head.startsWith('<html');
  }

  /// 下载文件。GitHub 地址按数据代理设置走一条线路（默认直连，
  /// 手动选了代理才走代理），失败不自动换线；.part 断点保留，
  /// 用户重试时用 Range 续下，不从头再来。
  Future<int?> downloadFile(String url, String savePath, {ValueChanged<double>? progressCallback}) async {
    final candidate = GithubProxy.isGithubUrl(url) ? GithubProxy.candidateFor(url) : ProxyCandidate(GithubProxy.directRoute, url);
    // 断点续下写 .part 文件，全部完成才改名到目标路径，
    // 避免残文件被当成完整字体/APK 直接使用。
    final partPath = '$savePath.part';
    try {
      await _downloadOnce(candidate.url, partPath, progressCallback: progressCallback);
      final target = File(savePath);
      if (await target.exists()) await target.delete();
      await File(partPath).rename(savePath);
      LogUtil.v('下载完成，线路：${candidate.route.label} $url');
      return 200;
    } on DioException catch (e) {
      LogUtil.v('下载失败：${candidate.route.label} $e');
      formatError(e, true);
      return 500;
    }
  }

  Future<void> _downloadOnce(String url, String savePath, {ValueChanged<double>? progressCallback}) async {
    final file = File(savePath);
    await file.parent.create(recursive: true);
    var existing = await file.exists() ? await file.length() : 0;

    final response = await _dio.get<ResponseBody>(
      url,
      options: Options(
        responseType: ResponseType.stream,
        receiveTimeout: const Duration(seconds: 30),
        validateStatus: (status) => status == 200 || status == 206,
        headers: {
          HttpHeaders.acceptEncodingHeader: '*',
          HttpHeaders.userAgentHeader:
              'Mozilla/5.0 (Macintosh; Intel Mac OS X 10_15_7) AppleWebKit/537.36 (KHTML, like Gecko) Chrome/128.0.0.0 Safari/537.36',
          if (existing > 0) HttpHeaders.rangeHeader: 'bytes=$existing-',
        },
      ),
    );

    // 代理错误页是 HTML，不能写进目标文件（更不能截断已有断点）。
    final contentType = response.headers.value(Headers.contentTypeHeader) ?? '';
    if (contentType.contains('text/html')) {
      await response.data?.stream.drain<void>().catchError((_) {});
      throw DioException(
        requestOptions: response.requestOptions,
        type: DioExceptionType.badResponse,
        response: response,
        error: S.current.routeHtmlErrorPage,
      );
    }

    final append = existing > 0 && response.statusCode == 206;
    if (!append) existing = 0;
    final contentLength = int.tryParse(response.headers.value(Headers.contentLengthHeader) ?? '') ?? -1;
    final total = contentLength > 0 ? existing + contentLength : -1;

    final sink = file.openWrite(mode: append ? FileMode.append : FileMode.write);
    var received = existing;
    try {
      await for (final chunk in response.data!.stream) {
        sink.add(chunk);
        received += chunk.length;
        if (total > 0) progressCallback?.call(received / total);
      }
      await sink.flush();
    } finally {
      await sink.close();
    }
    if (total > 0 && received < total) {
      throw DioException(
        requestOptions: response.requestOptions,
        type: DioExceptionType.receiveTimeout,
        error: S.current.downloadInterrupted(received, total),
      );
    }
    progressCallback?.call(1.0);
  }
}

String extractCredentials(String url, Options? options) {
  final uri = Uri.parse(url);
  if (uri.hasAuthority && uri.userInfo.isNotEmpty) {
    final base64Us = base64Encode(utf8.encode(uri.userInfo));
    options = options ?? Options();
    options.headers ??= {};
    options.headers![HttpHeaders.authorizationHeader] = 'Basic $base64Us';
    return url.replaceFirst('${uri.userInfo}@', '');
  }
  return url;
}

void formatError(DioException e, bool isShowLoading) {
  LogUtil.v('DioException>>>>>$e');
  if (!isShowLoading) return;
  if (e.type == DioExceptionType.connectionTimeout) {
    AppToast.show(S.current.netTimeOut);
  } else if (e.type == DioExceptionType.sendTimeout) {
    AppToast.show(S.current.netSendTimeout);
  } else if (e.type == DioExceptionType.receiveTimeout) {
    AppToast.show(S.current.netReceiveTimeout);
  } else if (e.type == DioExceptionType.badResponse) {
    // 按状态码定性：404 资源不存在、403 无权限、5xx 服务异常，
    // 不能一律报服务异常，更不能报网络错误。
    AppToast.error(dioErrorClassification(e).message);
  } else if (e.type == DioExceptionType.cancel) {
    AppToast.show(S.current.netCancel);
  } else {
    AppToast.error(S.current.vodNetworkError);
  }
}
