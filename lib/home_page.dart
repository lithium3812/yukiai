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
    this.resorts,
  });

  final MeetupApi api;
  final SessionStore store;
  final ValueChanged<Session> onJoined;

  /// Resorts offered when creating a group; defaults to [kResorts].
  /// Injectable so the multi-resort picker can be widget-tested before
  /// a second resort exists.
  final List<Resort>? resorts;

  @override
  State<HomePage> createState() => _HomePageState();
}

class _HomePageState extends State<HomePage> {
  final _nameController = TextEditingController();
  final _tokenController = TextEditingController();
  bool _busy = false;

  List<Resort> get _resorts => widget.resorts ?? kResorts;

  /// Resort the next created group is placed at. Pre-filled from
  /// `last_resort_id` if this build knows it, else the first entry
  /// (plan §2.2; the GPS pre-fill is R4b).
  late Resort _resort = _resorts.first;

  /// Set once the user picks a resort, so a late pre-fill never
  /// overrides their choice.
  bool _resortPicked = false;

  @override
  void initState() {
    super.initState();
    widget.store.loadLastResortId().then((id) {
      if (id == null || !mounted || _resortPicked) return;
      for (final resort in _resorts) {
        if (resort.id == id) {
          setState(() => _resort = resort);
          return;
        }
      }
    });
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
    ScaffoldMessenger.of(context)
        .showSnackBar(SnackBar(content: Text(message)));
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
      await widget.store.saveLastResortId(session.resortId);
      if (mounted) widget.onJoined(session);
    } on ApiException catch (e) {
      _showError(e.friendlyMessage);
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }

  Future<void> _createGroup() =>
      _run(() => widget.api.createGroup(_name, _resort.id));

  Future<void> _pickResort() async {
    final picked = await showModalBottomSheet<Resort>(
      context: context,
      builder: (context) => SafeArea(
        child: ListView(
          key: const ValueKey('resort-picker-sheet'),
          shrinkWrap: true,
          children: [
            for (final resort in _resorts)
              ListTile(
                title: Text(resort.name),
                trailing: resort.id == _resort.id
                    ? const Icon(Icons.check)
                    : null,
                onTap: () => Navigator.of(context).pop(resort),
              ),
          ],
        ),
      ),
    );
    if (picked != null && mounted) {
      setState(() {
        _resort = picked;
        _resortPicked = true;
      });
    }
  }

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
          Semantics(
            // UI test id (.maestro/README.md); named by purpose.
            identifier: 'name-field',
            container: true,
            child: TextField(
              controller: _nameController,
              decoration: const InputDecoration(
                labelText: 'あなたの名前',
                hintText: '例：けんいち',
                border: OutlineInputBorder(),
              ),
              textInputAction: TextInputAction.done,
            ),
          ),
          const SizedBox(height: 32),
          Text('グループを作る', style: Theme.of(context).textTheme.titleMedium),
          const SizedBox(height: 8),
          const Text('作った人がホストになります。招待コードを友達に送ってください。'),
          const SizedBox(height: 12),
          // Plan §2.2: only shown once there is a choice to make.
          if (_resorts.length > 1) ...[
            InkWell(
              key: const ValueKey('resort-picker'),
              onTap: _busy ? null : _pickResort,
              child: Padding(
                padding: const EdgeInsets.symmetric(vertical: 8),
                child: Row(
                  children: [
                    Expanded(child: Text('スキー場：${_resort.shortName}')),
                    const Text('▸ 変更'),
                  ],
                ),
              ),
            ),
            const SizedBox(height: 8),
          ],
          Semantics(
            // UI test id (.maestro/README.md); named by purpose.
            identifier: 'create-group-button',
            container: true,
            child: FilledButton.icon(
              onPressed: _busy ? null : _createGroup,
              icon: const Icon(Icons.group_add),
              label: const Text('グループを作る'),
            ),
          ),
          const SizedBox(height: 36),
          Text('グループに参加する', style: Theme.of(context).textTheme.titleMedium),
          const SizedBox(height: 8),
          const Text('招待コード（またはコードを含むメッセージ全体）を貼り付けてください。'),
          const SizedBox(height: 12),
          Semantics(
            // UI test id (.maestro/README.md); named by purpose.
            identifier: 'invite-code-field',
            container: true,
            child: TextField(
              controller: _tokenController,
              decoration: const InputDecoration(
                labelText: '招待コード',
                border: OutlineInputBorder(),
              ),
              maxLines: 2,
            ),
          ),
          const SizedBox(height: 12),
          Semantics(
            // UI test id (.maestro/README.md); named by purpose.
            identifier: 'join-group-button',
            container: true,
            child: FilledButton.icon(
              onPressed: _busy ? null : _joinGroup,
              icon: const Icon(Icons.group),
              label: const Text('参加する'),
            ),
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
