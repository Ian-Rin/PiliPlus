import 'package:PiliPlus/utils/flight_log.dart';
import 'package:PiliPlus/utils/flight_mode.dart';
import 'package:dio/dio.dart';

/// The app's own requests, how long each took and whether the server
/// answered: for 弱网模式's record (FlightLog.api, while that is on), and
/// for telling a weak link by (FlightMode.auto; Bilibili's hosts only, a
/// third party's server that is down is not the link). Before the retries,
/// so that each try is one request.
class FlightInterceptor extends Interceptor {
  static const _sentAt = 'flightSentAt';

  @override
  void onRequest(RequestOptions options, RequestInterceptorHandler handler) {
    // Whatever goes wrong here must not be the request's failure.
    try {
      options.extra[_sentAt] = DateTime.now().millisecondsSinceEpoch;
    } catch (_) {}
    handler.next(options);
  }

  @override
  void onResponse(Response response, ResponseInterceptorHandler handler) {
    _note(response.requestOptions, answered: true);
    handler.next(response);
  }

  @override
  void onError(DioException err, ErrorInterceptorHandler handler) {
    // One the app called off says nothing of the link.
    if (err.type != DioExceptionType.cancel) {
      _note(err.requestOptions, answered: err.response != null);
    }
    handler.next(err);
  }

  void _note(RequestOptions options, {required bool answered}) {
    try {
      final sent = options.extra.remove(_sentAt);
      if (sent is! int) return;
      final ms = DateTime.now().millisecondsSinceEpoch - sent;
      if (options.uri.host.contains('bili')) {
        FlightMode.noteRequest(ms, answered: answered);
      }
      FlightLog.api(ms, answered: answered);
    } catch (_) {}
  }
}
