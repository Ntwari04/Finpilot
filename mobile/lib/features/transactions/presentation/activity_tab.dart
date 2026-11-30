import 'package:flutter/material.dart';

import 'activity_list.dart';

/// Activity across all accounts.
class ActivityTab extends StatelessWidget {
  const ActivityTab({super.key});

  @override
  Widget build(BuildContext context) {
    return const ActivityList(
      emptyMessage:
          'Nothing recorded yet. Add an account, then record your first transaction.',
    );
  }
}
