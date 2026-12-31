import 'package:finpilot/shared/validation/validators.dart';
import 'package:flutter_test/flutter_test.dart';

void main() {
  group('email', () {
    test('accepts ordinary addresses', () {
      for (final ok in [
        'a@b.co',
        'aline.uwase@example.rw',
        ' padded@example.com ',
        'a+tag@sub.example.org',
      ]) {
        expect(Validators.email(ok), isNull, reason: ok);
      }
    });

    test('rejects empty and malformed input', () {
      expect(Validators.email(null), isNotNull);
      expect(Validators.email(''), isNotNull);
      for (final bad in [
        'plain',
        '@example.com',
        'a@',
        'a@b',
        'a b@example.com',
        'a@@example.com',
        'a@b.c',
      ]) {
        expect(Validators.email(bad), isNotNull, reason: bad);
      }
    });

    test('rejects absurdly long addresses', () {
      expect(Validators.email('${'a' * 250}@example.com'), isNotNull);
    });
  });

  group('passwords', () {
    test('sign-in only requires something to be typed', () {
      expect(Validators.passwordPresent(''), isNotNull);
      expect(Validators.passwordPresent(null), isNotNull);
      expect(Validators.passwordPresent('x'), isNull);
    });

    test('new passwords need the minimum length and real characters', () {
      expect(Validators.newPassword(''), isNotNull);
      expect(Validators.newPassword('123456789'), isNotNull);
      expect(Validators.newPassword('1234567890'), isNull);
      expect(Validators.newPassword('          '), isNotNull);
      expect(Validators.newPassword('a long passphrase with spaces'), isNull);
    });
  });

  group('fullName', () {
    test('requires a name of reasonable length', () {
      expect(Validators.fullName(''), isNotNull);
      expect(Validators.fullName('   '), isNotNull);
      expect(Validators.fullName('Aline Uwase'), isNull);
      expect(Validators.fullName('x' * 81), isNotNull);
      expect(Validators.fullName('x' * 80), isNull);
    });
  });
}
