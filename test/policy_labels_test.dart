import 'package:agentkib_client/agentkib_client.dart';
import 'package:agentkib_remote/conversations/policy_labels.dart';
import 'package:flutter/widgets.dart';
import 'package:flutter_test/flutter_test.dart';

const _hant = Locale.fromSubtags(languageCode: 'zh', scriptCode: 'Hant');

void main() {
  test('Codex policies use the wording of its own app', () {
    expect(
      policyLabel('workspace-write-on-request', const Locale('en'))?.name,
      'Ask for approval',
    );
    expect(
      policyLabel('workspace-write-auto-review', const Locale('zh'))?.name,
      '帮我批准',
    );
    expect(policyLabel('full-access-on-request', _hant)?.name, '完整存取權');
    expect(
      policyLabel('workspace-write-on-request', const Locale('ja'))?.name,
      '承認を求める',
    );
  });

  test('DeepSeek Harness policies are localized by id', () {
    expect(policyLabel('read-only', const Locale('zh'))?.name, '仅可查看');
    expect(policyLabel('auto', const Locale('en'))?.name, 'Auto review');
    expect(
      policyLabel('danger-full-access', const Locale('ja'))?.name,
      'フルアクセス',
    );
    expect(policyLabel('workspace-write', _hant)?.name, '工作區內修改');
  });

  test('an unknown id keeps the host text', () {
    final host = NamedOption.fromJson({
      'id': 'future-policy',
      'name': 'Future',
      'description': 'From the host',
    });
    final known = NamedOption.fromJson({
      'id': 'read-only',
      'name': 'Read only',
    });
    final out = localizedPolicies([host, known], const Locale('zh'));
    expect(out.first.name, 'Future');
    expect(out.first.description, 'From the host');
    expect(out.last.name, '仅可查看');
    expect(policyLabel('future-policy', const Locale('zh')), isNull);
  });
}
