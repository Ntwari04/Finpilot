import 'package:finpilot/core/config/app_config.dart';
import 'package:finpilot/features/auth/data/supabase_auth_repository.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:supabase_flutter/supabase_flutter.dart' as sb;

void main() {
  test('closed sign-up is explained in plain words', () {
    final failure = mapAuthError(
      const sb.AuthApiException(
        'Signups not allowed for this instance',
        statusCode: '422',
        code: 'signup_disabled',
      ),
    );
    expect(failure.message, 'Sign-ups are closed. Use Sign in.');
  });

  test('sign-up is offered unless the build turns it off', () {
    expect(AppConfig.signupOpen, isTrue);
  });
}
