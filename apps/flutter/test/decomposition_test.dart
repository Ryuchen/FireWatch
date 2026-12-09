import 'dart:io';

import 'package:flutter_test/flutter_test.dart';

/// G007 (Q2: moderate decomposition) split the _Desk god-widget out of
/// main.dart into workspace part-files. These budgets are a ratchet: future
/// changes may grow main.dart a little, but not silently re-grow it into the
/// ~1978-LOC god-widget it was before C1-C3.
void main() {
  const workspaces = [
    'research_workspace.dart',
    'money_workspace.dart',
    'account_workspace.dart',
  ];

  test('main.dart stays within the post-G007 orchestrator budget', () {
    final lines = File('lib/main.dart').readAsLinesSync();
    expect(lines.length, lessThan(900),
        reason: 'G007 moderate decomposition left main.dart at 806 LOC; '
            'the orchestrator budget is 900. If this fires, the god-widget '
            'is re-growing — move the new behavior into a workspace '
            'part-file or raise the budget deliberately.');
  });

  test('desk behavior lives in workspace part-files', () {
    for (final name in workspaces) {
      final src = File('lib/$name').readAsStringSync();
      expect(src, startsWith("part of 'main.dart';"),
          reason: '$name must stay a part-file of main.dart');
    }
  });

  test('main.dart wires every workspace part-file', () {
    final src = File('lib/main.dart').readAsStringSync();
    for (final name in workspaces) {
      expect(src, contains("part '$name';"),
          reason: "main.dart must declare part '$name'");
    }
  });
}
