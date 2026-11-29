import 'package:grpc/grpc.dart';
import 'package:hiddify/core/http_client/native_http_client.dart';
import 'package:hiddify/core/localization/translations.dart';

typedef PresentableError = ({String type, String? message});

mixin Failure {
  ({String type, String? message}) present(TranslationsEn t);
}

/// failures that are not expected to happen but depending on [error] type might not be relevant (eg network errors)
mixin UnexpectedFailure {
  Object? get error;
  StackTrace? get stackTrace;
}

/// failures that are expected to happen and should be handled by the app
/// and should be logged, eg missing permissions
mixin ExpectedMeasuredFailure {}

/// failures ignored by analytics service etc.
mixin ExpectedFailure {}

extension ErrorPresenter on TranslationsEn {
  PresentableError errorToPair(Object error) => switch (error) {
    GrpcError(message: final nestedErr?) => errorToPair(nestedErr),
    UnexpectedFailure(error: final nestedErr?) => errorToPair(nestedErr),
    Failure() => error.present(this),
    NativeHttpException() => error.present(this),
    _ => (type: errors.unexpected, message: error.toString()),
  };

  PresentableError presentError(Object error, {String? action}) {
    final pair = errorToPair(error);
    if (action == null) return pair;
    return (type: action, message: pair.type + (pair.message == null ? "" : "\n${pair.message!}"));
  }

  String presentShortError(Object error, {String? action}) {
    final pair = errorToPair(error);
    if (action == null) return pair.type;
    return "$action: ${pair.type}";
  }
}

extension NativeHttpExceptionPresenter on NativeHttpException {
  PresentableError present(TranslationsEn t) => switch (type) {
    NativeHttpErrorType.timeout => (type: t.errors.connection.timeout, message: null),
    NativeHttpErrorType.badCertificate => (type: t.errors.connection.badCertificate, message: message),
    NativeHttpErrorType.badResponse => (type: t.errors.connection.badResponse, message: message),
    NativeHttpErrorType.connectionError => (type: t.errors.connection.connectionError, message: message),
    _ => (type: t.errors.connection.unexpected, message: message),
  };
}
