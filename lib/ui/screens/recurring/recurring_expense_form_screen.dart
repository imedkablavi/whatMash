import 'package:flutter/material.dart';

import '_recurring_widgets.dart';

class RecurringExpenseFormScreen extends StatelessWidget {
  const RecurringExpenseFormScreen({super.key, this.ruleId});

  final int? ruleId;

  @override
  Widget build(BuildContext context) {
    return RecurringRuleFormView(kind: 'expense', ruleId: ruleId);
  }
}
