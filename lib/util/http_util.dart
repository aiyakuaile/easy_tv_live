import 'dart:async';
import 'dart:convert';

import 'dart:io';

import 'package:dio/dio.dart';
import 'package:easy_tv_live/util/github_proxy.dart';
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
    Response? response;
    try {
      response = await _dio.post<T>(path, data: data, options: options, cancelToken: cancelToken, onReceiveProgress: onReceiveProgress);
      if (isShowLoading) EasyLoading.dismiss();
    } on DioException catch (e) {
      if (isShowLoading) EasyLoading.dismiss();
      formatError(e, isShowLoading);
    }
    return response?.data;
  }

  /// GET 请求。GitHub 地址按数据代理模式展开线路：
  /// 自动模式多线路竞速，谁先返回有效内容用谁并取消其余，
  /// 记住最快线路下次优先；直连/手动只有一条线路。
  /// [validator] 可进一步判定内容是否有效（如版本文件必须含 latest_version），
  /// 不合格的线路视为失败，不会抢先胜出；非 GitHub 地址同样校验。
  /// [allowJsDelivr] 为 false 时自动模式不走 jsDelivr 缓存线路（要最新版的文件）。
  Future<T?> getRequest<T>(
    String path, {
    Map<String, dynamic>? queryParameters,
    Options? options,
    CancelToken? cancelToken,
    ProgressCallback? onReceiveProgress,
    bool isShowLoading = true,
    bool Function(dynamic data)? validator,
    bool allowJsDelivr = true,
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
        allowJsDelivr: allowJsDelivr,
      );
      if (isShowLoading) EasyLoading.dismiss();
      return data;
    } on DioException catch (e) {
      if (isShowLoading) EasyLoading.dismiss();
      formatError(e, isShowLoading);
      return null;
    }
  }

  Future<T?> _getWithRoutes<T>(
    String path, {
    Map<String, dynamic>? queryParameters,
    Options? options,
    CancelToken? cancelToken,
    ProgressCallback? onReceiveProgress,
    bool Function(dynamic data)? validator,
    bool allowJsDelivr = true,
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

    final candidates = GithubProxy.candidatesFor(path, allowJsDelivr: allowJsDelivr);
    // GitHub 小文件统一按纯文本收，避免各线路 content-type 不同导致
    // Dio 一会儿解成 Map 一会儿给 String，调用方解析不一致。
    final plainOptions = (options ?? Options()).copyWith(responseType: options?.responseType ?? ResponseType.plain);

    Future<T?> attempt(ProxyCandidate candidate, CancelToken token) async {
      final response = await _dio.get<T>(
        candidate.url,
        queryParameters: queryParameters,
        options: plainOptions,
        cancelToken: token,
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

    if (candidates.length == 1) {
      return attempt(candidates.single, cancelToken ?? CancelToken());
    }

    // 自动模式竞速：全部线路同时发，首个成功胜出，其余取消。
    final completer = Completer<T?>();
    final tokens = [for (final _ in candidates) CancelToken()];
    var failures = 0;
    DioException? lastError;
    for (var i = 0; i < candidates.length; i++) {
      final candidate = candidates[i];
      unawaited(
        attempt(candidate, tokens[i]).then((data) {
          if (completer.isCompleted) return;
          GithubProxy.rememberFastest(candidate.route.id);
          LogUtil.v('GitHub 请求线路胜出：${candidate.route.label} $path');
          completer.complete(data);
          for (final token in tokens) {
            if (!token.isCancelled) token.cancel('已有线路胜出');
          }
        }).catchError((Object e) {
          if (completer.isCompleted) return;
          failures++;
          if (e is DioException && e.type != DioExceptionType.cancel) lastError = e;
          LogUtil.v('GitHub 请求线路失败：${candidate.route.label} $e');
          if (failures >= candidates.length) {
            completer.completeError(
              lastError ??
                  DioException(requestOptions: RequestOptions(path: path), error: S.current.allRoutesUnavailable),
            );
          }
        }),
      );
    }
    if (cancelToken != null) {
      unawaited(
        cancelToken.whenCancel.then((_) {
          for (final token in tokens) {
            if (!token.isCancelled) token.cancel('外部取消');
          }
          if (!completer.isCompleted) {
            completer.completeError(
              DioException(requestOptions: RequestOptions(path: path), type: DioExceptionType.cancel),
            );
          }
        }),
      );
    }
    return completer.future;
  }

  /// 代理挂了时常返回 200 的 HTML 错误页，识别出来当失败处理。
  bool _looksLikeHtmlErrorPage(dynamic data) {
    if (data is! String) return false;
    final head = data.trimLeft().toLowerCase();
    return head.startsWith('<!doctype html') || head.startsWith('<html');
  }

  /// 下载文件。GitHub 地址在自动模式下按线路顺序尝试（最快优先），
  /// 中途失败换下一条线路用 Range 断点续下，不从头再来。
  Future<int?> downloadFile(String url, String savePath, {ValueChanged<double>? progressCallback}) async {
    final candidates = GithubProxy.isGithubUrl(url)
        ? GithubProxy.candidatesFor(url)
        : [ProxyCandidate(GithubProxy.directRoute, url)];
    DioException? lastError;
    // 断点续下写 .part 文件，全部完成才改名到目标路径，
    // 避免残文件被当成完整字体/APK 直接使用。
    final partPath = '$savePath.part';
    // 进度只进不退：换线路续下时新线路若不支持 Range 从头下，
    // 进度条不回跳，等追上原进度再继续涨。
    var maxProgress = 0.0;
    void monotonicProgress(double progress) {
      if (progress <= maxProgress) return;
      maxProgress = progress;
      progressCallback?.call(progress);
    }

    for (final candidate in candidates) {
      try {
        await _downloadOnce(candidate.url, partPath, progressCallback: monotonicProgress);
        final target = File(savePath);
        if (await target.exists()) await target.delete();
        await File(partPath).rename(savePath);
        if (candidates.length > 1) GithubProxy.rememberFastest(candidate.route.id);
        LogUtil.v('下载完成，线路：${candidate.route.label} $url');
        return 200;
      } on DioException catch (e) {
        lastError = e;
        LogUtil.v('下载线路失败：${candidate.route.label} $e，换下一条');
      }
    }
    if (lastError != null) formatError(lastError, true);
    return 500;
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
    AppToast.show(S.current.netBadResponse(e.response?.statusCode ?? ''));
  } else if (e.type == DioExceptionType.cancel) {
    AppToast.show(S.current.netCancel);
  } else {
    AppToast.show(e.message.toString());
  }
}
