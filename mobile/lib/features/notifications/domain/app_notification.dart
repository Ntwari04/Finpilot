import '../../bills/domain/recurring.dart' show parseDate;

enum NotificationKind {
  billDue('bill_due'),
  billOverdue('bill_overdue'),
  debtDue('debt_due'),
  goalDue('goal_due'),
  budgetWarning('budget_warning'),
  budgetOver('budget_over'),
  incomeDue('income_due'),
  cardDue('card_due');

  const NotificationKind(this.dbValue);

  final String dbValue;

  static NotificationKind fromDb(String? value) => NotificationKind.values
      .firstWhere((k) => k.dbValue == value, orElse: () => billDue);
}

/// A reminder the database created. It is the durable record; nothing here moves money.
class AppNotification {
  const AppNotification({
    required this.id,
    required this.kind,
    required this.title,
    required this.body,
    required this.entityType,
    required this.entityId,
    required this.createdAt,
    required this.isRead,
    this.dueOn,
  });

  final String id;
  final NotificationKind kind;
  final String title;
  final String body;

  /// `recurring_occurrence`, `debt`, `savings_goal` or `budget_allocation`.
  final String entityType;
  final String entityId;
  final DateTime? dueOn;
  final DateTime createdAt;
  final bool isRead;

  factory AppNotification.fromJson(Map<String, dynamic> json) =>
      AppNotification(
        id: json['id'] as String,
        kind: NotificationKind.fromDb(json['kind'] as String?),
        title: (json['title'] as String?) ?? '',
        body: (json['body'] as String?) ?? '',
        entityType: (json['entity_type'] as String?) ?? '',
        entityId: (json['entity_id'] as String?) ?? '',
        dueOn: json['due_on'] == null
            ? null
            : parseDate(json['due_on'] as String),
        createdAt: DateTime.parse(json['created_at'] as String).toLocal(),
        isRead: json['is_read'] as bool? ?? false,
      );
}

class NotificationInbox {
  const NotificationInbox({required this.unread, required this.items});

  final int unread;
  final List<AppNotification> items;

  factory NotificationInbox.fromJson(Map<String, dynamic> json) =>
      NotificationInbox(
        unread: (json['unread'] as num?)?.toInt() ?? 0,
        items: [
          for (final n in (json['items'] as List? ?? const []))
            AppNotification.fromJson(Map<String, dynamic>.from(n as Map)),
        ],
      );
}

/// Which reminders are created, how far ahead, and when push copies should stay quiet. Times are local
/// "HH:mm" strings in the profile's time zone.
class NotificationPreferences {
  const NotificationPreferences({
    this.billsEnabled = true,
    this.debtsEnabled = true,
    this.goalsEnabled = true,
    this.budgetsEnabled = true,
    this.incomeEnabled = true,
    this.leadDays = 3,
    this.quietHoursEnabled = false,
    this.quietStart = '21:00',
    this.quietEnd = '07:00',
  });

  final bool billsEnabled;
  final bool debtsEnabled;
  final bool goalsEnabled;
  final bool budgetsEnabled;
  final bool incomeEnabled;
  final int leadDays;
  final bool quietHoursEnabled;
  final String quietStart;
  final String quietEnd;

  NotificationPreferences copyWith({
    bool? billsEnabled,
    bool? debtsEnabled,
    bool? goalsEnabled,
    bool? budgetsEnabled,
    bool? incomeEnabled,
    int? leadDays,
    bool? quietHoursEnabled,
    String? quietStart,
    String? quietEnd,
  }) => NotificationPreferences(
    billsEnabled: billsEnabled ?? this.billsEnabled,
    debtsEnabled: debtsEnabled ?? this.debtsEnabled,
    goalsEnabled: goalsEnabled ?? this.goalsEnabled,
    budgetsEnabled: budgetsEnabled ?? this.budgetsEnabled,
    incomeEnabled: incomeEnabled ?? this.incomeEnabled,
    leadDays: leadDays ?? this.leadDays,
    quietHoursEnabled: quietHoursEnabled ?? this.quietHoursEnabled,
    quietStart: quietStart ?? this.quietStart,
    quietEnd: quietEnd ?? this.quietEnd,
  );

  factory NotificationPreferences.fromJson(Map<String, dynamic> json) =>
      NotificationPreferences(
        billsEnabled: json['bills_enabled'] as bool? ?? true,
        debtsEnabled: json['debts_enabled'] as bool? ?? true,
        goalsEnabled: json['goals_enabled'] as bool? ?? true,
        budgetsEnabled: json['budgets_enabled'] as bool? ?? true,
        incomeEnabled: json['income_enabled'] as bool? ?? true,
        leadDays: (json['lead_days'] as num?)?.toInt() ?? 3,
        quietHoursEnabled: json['quiet_hours_enabled'] as bool? ?? false,
        quietStart: (json['quiet_start'] as String?) ?? '21:00',
        quietEnd: (json['quiet_end'] as String?) ?? '07:00',
      );
}

abstract class NotificationsRepository {
  /// Creates any reminders that have become due (safe to repeat) and returns how many were new.
  Future<int> generate();

  Future<NotificationInbox> inbox();

  Future<void> markRead(String id);

  Future<void> markAllRead();

  Future<NotificationPreferences> preferences();

  Future<void> savePreferences(NotificationPreferences preferences);
}
