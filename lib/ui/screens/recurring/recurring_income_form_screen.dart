import 'package:flutter/material.dart';

import '_recurring_widgets.dart';

class RecurringIncomeFormScreen extends StatelessWidget {
  const RecurringIncomeFormScreen({super.key, this.ruleId});

  final int? ruleId;

  @override
  Widget build(BuildContext context) {
    return RecurringRuleFormView(kind: 'income', ruleId: ruleId);
  }
}
