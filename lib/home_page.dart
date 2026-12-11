import 'package:material_ui/material_ui.dart';

import 'api.dart';
import 'invite.dart';
import 'models.dart';
import 'resorts.dart';
import 'session_store.dart';

/// Entry screen: create a day group, or join one with an invite token.
class HomePage extends StatefulWidget {
  const HomePage({
    super.key,
    required this.api,
    required this.store,
    required this.onJoined,
  });

  final MeetupApi api;
  final SessionStore store;
  final ValueChanged<Session> onJoined;

  @override
  State<HomePage> createState() => _HomePageState();
}

class _HomePageState extends State<HomePage> {
  final _nameController = TextEditingController();
  final _tokenController = TextEditingController();
  bool _busy = false;

  @override
  void initState() {
    super.initState();
    widget.store.loadLastName().then((name) {
      if (name != null && mounted && _nameController.text.isEmpty) {
        _nameController.text = name;
      }
    });
  }

  @override
  void dispose() {
    _nameController.dispose();
    _tokenController.dispose();
    super.dispose();
  }

  String get _name => _nameController.text.trim();

  void _showError(String message) {
    if (!mounted) return;
    ScaffoldMessenger.of(
      context,
    ).showSnackBar(SnackBar(content: Text(message)));
  }

  Future<void> _run(Future<Session> Function() action) async {
    if (_name.isEmpty) {
      _showError('名前を入力してください');
      return;
    }
    setState(() => _busy = true);
    try {
      final session = await action();
      await widget.store.saveSession(session);
      if (mounted) widget.onJoined(session);
    } on ApiException catch (e) {
      _showError(e.friendlyMessage);
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }

  // One resort today, so no picker yet (plan R4a adds it at >= 2).
  Future<void> _createGroup() =>
      _run(() => widget.api.createGroup(_name, kResorts.first.id));

  Future<void> _joinGroup() async {
    final token = extractInviteToken(_tokenController.text);
    if (token == null) {
      _showError('招待コードが読み取れませんでした。12文字のコードを貼り付けてください');
      return;
    }
    await _run(() => widget.api.joinGroup(token, _name));
  }

  @override
  Widget build(BuildContext context) {
    return Scaffold(
      appBar: AppBar(title: const Text('Yukiai')),
      body: ListView(
        padding: const EdgeInsets.all(20),
        children: [
          const Text(
            'スキー場で友達と合流するためのアプリです。\n'
            'グループはその日限りで、翌朝に自動で終了します。',
          ),
          const SizedBox(height: 24),
          TextField(
            controller: _nameController,
            decoration: const InputDecoration(
              labelText: 'あなたの名前',
              hintText: '例：けんいち',
              border: OutlineInputBorder(),
            ),
            textInputAction: TextInputAction.done,
          ),
          const SizedBox(height: 32),
          Text('グループを作る', style: Theme.of(context).textTheme.titleMedium),
          const SizedBox(height: 8),
          const Text('作った人がホストになります。招待コードを友達に送ってください。'),
          const SizedBox(height: 12),
          FilledButton.icon(
            onPressed: _busy ? null : _createGroup,
            icon: const Icon(Icons.group_add),
            label: const Text('グループを作る'),
          ),
          const SizedBox(height: 36),
          Text('グループに参加する', style: Theme.of(context).textTheme.titleMedium),
          const SizedBox(height: 8),
          const Text('招待コード（またはコードを含むメッセージ全体）を貼り付けてください。'),
          const SizedBox(height: 12),
          TextField(
            controller: _tokenController,
            decoration: const InputDecoration(
              labelText: '招待コード',
              border: OutlineInputBorder(),
            ),
            maxLines: 2,
          ),
          const SizedBox(height: 12),
          FilledButton.icon(
            onPressed: _busy ? null : _joinGroup,
            icon: const Icon(Icons.group),
            label: const Text('参加する'),
          ),
          if (_busy) ...[
            const SizedBox(height: 24),
            const Center(child: CircularProgressIndicator()),
          ],
        ],
      ),
    );
  }
}
