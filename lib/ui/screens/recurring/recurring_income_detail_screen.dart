import 'package:flutter/material.dart';
import 'package:go_router/go_router.dart';

import '_recurring_widgets.dart';

class RecurringIncomeDetailScreen extends StatelessWidget {
  const RecurringIncomeDetailScreen({super.key, required this.ruleId});

  final int ruleId;

  @override
  Widget build(BuildContext context) {
    return RecurringRuleDetailView(
      kind: 'income',
      ruleId: ruleId,
      onEdit: () => context.push('/income/recurring/$ruleId/edit'),
    );
  }
}
