import 'dart:convert';

import 'dart:io';

import 'package:dio/dio.dart';
import 'package:easy_tv_live/util/github_proxy.dart';
import 'package:easy_tv_live/util/http_error.dart';
import 'package:easy_tv_live/util/log_util.dart';
import 'package:flutter/widgets.dart';

import '../generated/l10n.dart';
import '../widget/app_loading.dart';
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
    if (isShowLoading) AppLoading.show();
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
      if (isShowLoading) AppLoading.dismiss();
    }
  }

  /// GET 请求。GitHub 地址按数据代理设置：自动+中文先走自建代理、
  /// 失败回退原始直连；关或非中文直连。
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
    if (isShowLoading) AppLoading.show();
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
      if (isShowLoading) AppLoading.dismiss();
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

    // queryParameters 并入原始地址再签名，保证 Worker 验签的目标 URL 一致。
    var target = GithubProxy.normalize(path);
    if (queryParameters != null && queryParameters.isNotEmpty) {
      final uri = Uri.parse(target);
      target = uri.replace(queryParameters: {...uri.queryParameters, ...queryParameters.map((k, v) => MapEntry(k, '$v'))}).toString();
    }
    DioException? lastError;
    for (final candidate in GithubProxy.candidatesFor(target)) {
      try {
        // GitHub 小文件统一按纯文本收，避免 content-type 不同导致解析不一致。
        final plainOptions = (options ?? Options()).copyWith(
          responseType: options?.responseType ?? ResponseType.plain,
          headers: {...?options?.headers, ...candidate.headers},
          connectTimeout: candidate.connectTimeout,
        );
        final response = await _dio.get<T>(
          candidate.url,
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
            error: S.current.routeInvalidResponseContent(candidate.label),
          );
        }
        return data;
      } on DioException catch (e) {
        if (e.type == DioExceptionType.cancel) rethrow;
        lastError = e;
        LogUtil.v('GitHub 请求失败（${candidate.label}），尝试下一候选: $e');
      }
    }
    throw lastError!;
  }

  /// 代理挂了时常返回 200 的 HTML 错误页，识别出来当失败处理。
  bool _looksLikeHtmlErrorPage(dynamic data) {
    if (data is! String) return false;
    final head = data.trimLeft().toLowerCase();
    return head.startsWith('<!doctype html') || head.startsWith('<html');
  }

  /// 下载文件。GitHub 地址自动+中文先走自建代理、失败删 .part 回退直连重下；
  /// 关或非中文直连，.part 断点保留供重试续下。
  Future<int?> downloadFile(String url, String savePath, {ValueChanged<double>? progressCallback}) async {
    final candidates = GithubProxy.isGithubUrl(url)
        ? GithubProxy.candidatesFor(url)
        : [ProxyCandidate(url: url, originalUrl: url, viaProxy: false)];
    final partPath = '$savePath.part';
    DioException? lastError;
    for (var i = 0; i < candidates.length; i++) {
      final candidate = candidates[i];
      try {
        await _downloadOnce(candidate, partPath, progressCallback: progressCallback);
        final target = File(savePath);
        if (await target.exists()) await target.delete();
        await File(partPath).rename(savePath);
        LogUtil.v('下载完成，线路：${candidate.label} $url');
        return 200;
      } on DioException catch (e) {
        lastError = e;
        LogUtil.v('下载失败：${candidate.label} $e');
        if (i < candidates.length - 1) {
          // 换线重下：删掉代理线路的 .part，避免截断/错误页污染直连续下。
          final part = File(partPath);
          if (await part.exists()) await part.delete();
        }
      }
    }
    formatError(lastError!, true);
    return 500;
  }

  Future<void> _downloadOnce(ProxyCandidate candidate, String savePath, {ValueChanged<double>? progressCallback}) async {
    final url = candidate.url;
    final file = File(savePath);
    await file.parent.create(recursive: true);
    var existing = await file.exists() ? await file.length() : 0;

    final response = await _dio.get<ResponseBody>(
      url,
      options: Options(
        responseType: ResponseType.stream,
        receiveTimeout: const Duration(seconds: 30),
        connectTimeout: candidate.connectTimeout,
        validateStatus: (status) => status == 200 || status == 206,
        headers: {
          HttpHeaders.acceptEncodingHeader: '*',
          HttpHeaders.userAgentHeader:
              'Mozilla/5.0 (Macintosh; Intel Mac OS X 10_15_7) AppleWebKit/537.36 (KHTML, like Gecko) Chrome/128.0.0.0 Safari/537.36',
          if (existing > 0) HttpHeaders.rangeHeader: 'bytes=$existing-',
          ...candidate.headers,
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
