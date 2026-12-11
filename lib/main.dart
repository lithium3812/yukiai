import 'package:material_ui/material_ui.dart';
import 'package:supabase_flutter/supabase_flutter.dart' hide Session;

import 'api.dart';
import 'config.dart';
import 'home_page.dart';
import 'map_page.dart';
import 'models.dart';
import 'resorts.dart';
import 'session_store.dart';

Future<void> main() async {
  WidgetsFlutterBinding.ensureInitialized();
  await Supabase.initialize(
    url: kSupabaseUrl,
    publishableKey: kSupabasePublishableKey,
  );
  runApp(const YukiaiApp());
}

class YukiaiApp extends StatelessWidget {
  const YukiaiApp({super.key, this.api, this.store});

  /// Injectable for tests; production uses the Supabase-backed defaults.
  final MeetupApi? api;
  final SessionStore? store;

  @override
  Widget build(BuildContext context) {
    return MaterialApp(
      title: 'Yukiai',
      theme: ThemeData(
        colorScheme: ColorScheme.fromSeed(seedColor: Colors.blue),
        useMaterial3: true,
      ),
      home: SessionGate(api: api ?? MeetupApi(), store: store ?? SessionStore()),
    );
  }
}

/// Decides the first screen: if a stored session exists and has not
/// expired, go straight to the group map; otherwise show the home
/// screen. Also returns here when a session ends.
class SessionGate extends StatefulWidget {
  const SessionGate({super.key, required this.api, required this.store});

  final MeetupApi api;
  final SessionStore store;

  @override
  State<SessionGate> createState() => _SessionGateState();
}

class _SessionGateState extends State<SessionGate> {
  Session? _session;
  bool _restored = false;

  @override
  void initState() {
    super.initState();
    _restore();
  }

  Future<void> _restore() async {
    final stored = await widget.store.loadSession();
    if (!mounted) return;
    if (stored != null && stored.isExpiredAt(DateTime.now())) {
      await widget.store.clearSession();
      setState(() => _restored = true);
      return;
    }
    setState(() {
      _session = stored;
      _restored = true;
    });
  }

  void _onJoined(Session session) {
    setState(() => _session = session);
  }

  void _onSessionEnded() {
    setState(() => _session = null);
  }

  @override
  Widget build(BuildContext context) {
    if (!_restored) {
      return const Scaffold(body: Center(child: CircularProgressIndicator()));
    }
    final session = _session;
    if (session == null) {
      return HomePage(
        api: widget.api,
        store: widget.store,
        onJoined: _onJoined,
      );
    }
    return GroupMapPage(
      key: ValueKey(session.memberToken),
      session: session,
      // Null for a resort this build does not know (created by a newer
      // build); the page then offers to leave and shows a degraded map.
      resort: resortById(session.resortId),
      api: widget.api,
      store: widget.store,
      onSessionEnded: _onSessionEnded,
    );
  }
}
