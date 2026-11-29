import 'dart:async';
import 'dart:io';

import 'package:supabase_flutter/supabase_flutter.dart' as sb;

import '../domain/profile_repository.dart';

class SupabaseProfileRepository implements ProfileRepository {
  SupabaseProfileRepository(this._client);

  final sb.SupabaseClient _client;

  static const _columns =
      'id, full_name, onboarding_completed, deletion_scheduled_for';

  @override
  Future<Profile?> fetch() async {
    try {
      // Row Level Security limits this to the caller's own row.
      final row = await _client.from('profiles').select(_columns).maybeSingle();
      if (row == null) return null;
      return Profile(
        id: row['id'] as String,
        fullName: (row['full_name'] as String?) ?? '',
        onboardingCompleted: row['onboarding_completed'] as bool? ?? false,
        deletionScheduledFor: _parseTime(row['deletion_scheduled_for']),
      );
    } catch (e) {
      throw _map(e);
    }
  }

  @override
  Future<void> completeOnboarding() async {
    final userId = _client.auth.currentUser?.id;
    if (userId == null) {
      throw const ProfileFailure('You are signed out. Sign in and try again.');
    }
    try {
      await _client
          .from('profiles')
          .update({'onboarding_completed': true})
          .eq('id', userId);
    } catch (e) {
      throw _map(e);
    }
  }

  @override
  Future<DateTime> requestDeletion() async {
    try {
      final result = await _client.rpc('request_account_deletion');
      final scheduled = _parseTime(result);
      if (scheduled == null) {
        throw const ProfileFailure(
          'Could not schedule deletion. Please try again.',
        );
      }
      return scheduled;
    } catch (e) {
      throw _map(e);
    }
  }

  @override
  Future<void> cancelDeletion() async {
    try {
      await _client.rpc('cancel_account_deletion');
    } catch (e) {
      throw _map(e);
    }
  }

  static DateTime? _parseTime(Object? value) =>
      value is String ? DateTime.tryParse(value)?.toLocal() : null;

  static ProfileFailure _map(Object error) {
    if (error is ProfileFailure) return error;
    if (error is SocketException ||
        error is TimeoutException ||
        error is sb.AuthRetryableFetchException) {
      return const ProfileFailure(
        'Cannot reach FinPilot. Check your connection and try again.',
      );
    }
    if (error is sb.PostgrestException) {
      final text = error.message;
      if (text.contains('DELETION_WINDOW_CLOSED')) {
        return const ProfileFailure(
          'The 30-day window has ended, so deletion can no longer be cancelled.',
        );
      }
      if (text.contains('NO_PENDING_DELETION')) {
        return const ProfileFailure('No deletion is pending for this account.');
      }
    }
    return const ProfileFailure('Something went wrong. Please try again.');
  }
}
