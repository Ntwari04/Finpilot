import 'dart:convert';

import 'package:finpilot/core/config/app_config.dart';
import 'package:flutter_test/flutter_test.dart';

String _jwt(Map<String, Object?> claims) {
  String enc(Object o) =>
      base64Url.encode(utf8.encode(jsonEncode(o))).replaceAll('=', '');
  return '${enc({'alg': 'HS256', 'typ': 'JWT'})}.${enc(claims)}.signature';
}

void main() {
  group('AppConfig', () {
    test('accepts a URL with an anon JWT', () {
      final c = AppConfig(
        supabaseUrl: 'http://10.0.2.2:54321',
        supabaseAnonKey: _jwt({'role': 'anon'}),
      );
      expect(c.isValid, isTrue);
      expect(c.problems, isEmpty);
    });

    test('accepts a publishable key that is not a JWT', () {
      const c = AppConfig(
        supabaseUrl: 'https://abc.supabase.co',
        supabaseAnonKey: 'sb_publishable_abc123',
      );
      expect(c.isValid, isTrue);
    });

    test('reports missing values', () {
      const c = AppConfig(supabaseUrl: '', supabaseAnonKey: '');
      expect(c.isValid, isFalse);
      expect(c.problems, hasLength(2));
    });

    test('rejects URLs that are not http(s)', () {
      for (final bad in [
        'not a url',
        'ftp://example.com',
        'example.com',
        'https://',
      ]) {
        final c = AppConfig(
          supabaseUrl: bad,
          supabaseAnonKey: 'sb_publishable_x',
        );
        expect(c.isValid, isFalse, reason: bad);
      }
    });

    test('refuses a service-role JWT', () {
      final c = AppConfig(
        supabaseUrl: 'https://abc.supabase.co',
        supabaseAnonKey: _jwt({'role': 'service_role'}),
      );
      expect(c.isValid, isFalse);
      expect(c.problems.single, contains('privileged'));
    });

    test('refuses a Supabase secret key', () {
      const c = AppConfig(
        supabaseUrl: 'https://abc.supabase.co',
        supabaseAnonKey: 'sb_secret_abc',
      );
      expect(c.isValid, isFalse);
    });

    test('does not treat garbage keys as privileged, and does not throw', () {
      for (final key in ['a.b.c', 'x.%%%.y', 'one.two']) {
        final c = AppConfig(
          supabaseUrl: 'https://abc.supabase.co',
          supabaseAnonKey: key,
        );
        expect(
          c.problems.where((p) => p.contains('privileged')),
          isEmpty,
          reason: key,
        );
      }
    });

    test('never echoes the key in its messages', () {
      final key = _jwt({'role': 'service_role'});
      final c = AppConfig(
        supabaseUrl: 'https://abc.supabase.co',
        supabaseAnonKey: key,
      );
      expect(c.problems.join(' '), isNot(contains(key)));
    });
  });
}
