import 'package:material_ui/material_ui.dart';

import 'common.dart';

/// 登录 / 注册。设置页里用，网页端没登录时也单独占一整页。
class AccountForm extends StatefulWidget {
  const AccountForm({super.key});

  @override
  State<AccountForm> createState() => _AccountFormState();
}

class _AccountFormState extends State<AccountForm> {
  TextEditingController? _server, _name;
  final _password = TextEditingController(), _invite = TextEditingController();
  var _register = false, _busy = false;
  String? _error;

  @override
  void dispose() {
    _server?.dispose();
    _name?.dispose();
    _password.dispose();
    _invite.dispose();
    super.dispose();
  }

  Future<void> _submit() async {
    final model = Scope.read(context);
    setState(() {
      _busy = true;
      _error = null;
    });
    final error = await model.signIn(url: _server!.text, name: _name!.text, password: _password.text, register: _register, invite: _invite.text);
    if (!mounted) return;
    if (error == null) _password.clear();
    setState(() {
      _busy = false;
      _error = error;
    });
  }

  @override
  Widget build(BuildContext context) {
    final model = Scope.of(context), scheme = Theme.of(context).colorScheme;
    _server ??= TextEditingController(text: model.serverUrl);
    _name ??= TextEditingController(text: model.account);
    const gap = SizedBox(height: 12);
    return AutofillGroup(
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        mainAxisSize: MainAxisSize.min,
        children: [
          SegmentedButton<bool>(
            segments: const [ButtonSegment(value: false, label: Text('登录')), ButtonSegment(value: true, label: Text('注册'))],
            selected: {_register},
            showSelectedIcon: false,
            onSelectionChanged: (s) => setState(() {
              _register = s.single;
              _error = null;
            }),
          ),
          gap,
          if (!model.serverFixed) ...[
            TextField(
              key: const Key('server-url'),
              controller: _server,
              keyboardType: TextInputType.url,
              autocorrect: false,
              decoration: const InputDecoration(labelText: '服务器地址', hintText: 'http://192.168.1.10:8080', border: OutlineInputBorder(), prefixIcon: Icon(Icons.dns_outlined)),
            ),
            gap,
          ],
          TextField(
            key: const Key('account-name'),
            controller: _name,
            autocorrect: false,
            autofillHints: const [AutofillHints.username],
            decoration: const InputDecoration(labelText: '用户名', border: OutlineInputBorder(), prefixIcon: Icon(Icons.person_outline)),
          ),
          gap,
          TextField(
            key: const Key('account-password'),
            controller: _password,
            obscureText: true,
            autocorrect: false,
            autofillHints: [_register ? AutofillHints.newPassword : AutofillHints.password],
            onSubmitted: (_) => _busy ? null : _submit(),
            decoration: InputDecoration(labelText: _register ? '密码（至少 8 位）' : '密码', border: const OutlineInputBorder(), prefixIcon: const Icon(Icons.key_outlined)),
          ),
          if (_register) ...[
            gap,
            TextField(
              key: const Key('account-invite'),
              controller: _invite,
              autocorrect: false,
              decoration: const InputDecoration(labelText: '邀请码（服务器没要求就留空）', border: OutlineInputBorder(), prefixIcon: Icon(Icons.confirmation_number_outlined)),
            ),
          ],
          gap,
          Row(
            children: [
              FilledButton(key: const Key('account-submit'), onPressed: _busy ? null : _submit, child: Text(_busy ? '请稍候…' : (_register ? '注册并登录' : '登录'))),
              const SizedBox(width: 12),
              if (_error != null) Expanded(child: Text(_error!, key: const Key('account-error'), style: TextStyle(color: scheme.error))),
            ],
          ),
        ],
      ),
    );
  }
}

/// 网页端没登录时的整页。
class SignInPage extends StatelessWidget {
  const SignInPage({super.key});

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    return Scaffold(
      body: Center(
        child: SingleChildScrollView(
          padding: const EdgeInsets.all(24),
          child: ConstrainedBox(
            constraints: const BoxConstraints(maxWidth: 420),
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              mainAxisSize: MainAxisSize.min,
              children: [
                Text('机心', style: theme.textTheme.headlineMedium),
                const SizedBox(height: 4),
                Text('网页端的数据存在服务器上，先登录。', style: TextStyle(color: theme.colorScheme.onSurfaceVariant)),
                const SizedBox(height: 24),
                const AccountForm(),
              ],
            ),
          ),
        ),
      ),
    );
  }
}
