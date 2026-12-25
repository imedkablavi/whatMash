import 'package:flutter/material.dart';
import 'package:go_router/go_router.dart';

import '_recurring_widgets.dart';

class RecurringExpenseDetailScreen extends StatelessWidget {
  const RecurringExpenseDetailScreen({super.key, required this.ruleId});

  final int ruleId;

  @override
  Widget build(BuildContext context) {
    return RecurringRuleDetailView(
      kind: 'expense',
      ruleId: ruleId,
      onEdit: () => context.push('/expenses/recurring/$ruleId/edit'),
    );
  }
}
