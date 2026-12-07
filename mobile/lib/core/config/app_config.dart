import 'dart:convert';

/// Build-time configuration, supplied with `--dart-define`:
///
///   flutter run \
///     --dart-define=SUPABASE_URL=http://10.0.2.2:54321 \
///     --dart-define=SUPABASE_ANON_KEY=ANON_OR_PUBLISHABLE_KEY
///
/// Only the public (anon / publishable) key may ever be shipped in the app. A service-role or secret key
/// bypasses Row Level Security, so [AppConfig] refuses to start with one.
class AppConfig {
  const AppConfig({required this.supabaseUrl, required this.supabaseAnonKey});

  factory AppConfig.fromEnvironment() => const AppConfig(
    supabaseUrl: String.fromEnvironment('SUPABASE_URL'),
    supabaseAnonKey: String.fromEnvironment('SUPABASE_ANON_KEY'),
  );

  final String supabaseUrl;
  final String supabaseAnonKey;

  /// Whether the sign-in screen offers "Create an account". Set `SIGNUP_OPEN=false` for a project where sign-up is
  /// closed (the hosted personal project). It only hides the button; the server decides who may sign up.
  static const bool signupOpen = bool.fromEnvironment(
    'SIGNUP_OPEN',
    defaultValue: true,
  );

  /// Human-readable problems that stop the app from starting. Empty when the config is usable.
  List<String> get problems {
    final found = <String>[];

    final uri = Uri.tryParse(supabaseUrl);
    if (supabaseUrl.isEmpty) {
      found.add('SUPABASE_URL is not set.');
    } else if (uri == null ||
        !uri.hasScheme ||
        uri.host.isEmpty ||
        !(uri.scheme == 'https' || uri.scheme == 'http')) {
      found.add('SUPABASE_URL is not a valid http(s) URL.');
    }

    if (supabaseAnonKey.isEmpty) {
      found.add('SUPABASE_ANON_KEY is not set.');
    } else if (_isPrivilegedKey(supabaseAnonKey)) {
      found.add(
        'SUPABASE_ANON_KEY is a privileged key (service role or secret). '
        'Never ship it in the app: use the anon or publishable key.',
      );
    }
    return found;
  }

  bool get isValid => problems.isEmpty;

  /// True for Supabase secret keys and for legacy JWT keys whose `role` claim is `service_role`.
  static bool _isPrivilegedKey(String key) {
    if (key.startsWith('sb_secret_')) return true;
    final parts = key.split('.');
    if (parts.length != 3) return false;
    try {
      final payload = utf8.decode(
        base64Url.decode(base64Url.normalize(parts[1])),
      );
      final claims = jsonDecode(payload);
      return claims is Map && claims['role'] == 'service_role';
    } catch (_) {
      return false;
    }
  }
}
