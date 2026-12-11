import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:provider/provider.dart';
import 'package:supabase_flutter/supabase_flutter.dart';

import 'core/config.dart';
import 'core/theme.dart';
import 'services/auth_service.dart';
import 'services/supabase_service.dart';
import 'features/auth/login_screen.dart';
import 'features/dashboard/dashboard_screen.dart';
import 'features/modes/modes_screen.dart';
import 'features/reminders/reminders_screen.dart';
import 'features/telemetry/telemetry_screen.dart';
import 'features/office_inbox/inbox_screen.dart';
import 'features/settings/settings_screen.dart';

Future<void> main() async {
  WidgetsFlutterBinding.ensureInitialized();

  if (AppConfig.isConfigured) {
    await Supabase.initialize(
      url: AppConfig.supabaseUrl,
      anonKey: AppConfig.supabaseAnonKey,
    );
  }

  runApp(const KaironApp());
}

class KaironApp extends StatelessWidget {
  const KaironApp({super.key});

  @override
  Widget build(BuildContext context) {
    return MultiProvider(
      providers: [
        ChangeNotifierProvider(create: (_) => AuthService()),
        ChangeNotifierProvider(create: (_) => SupabaseService()),
      ],
      child: MaterialApp(
        title: 'Kairon Mobile',
        debugShowCheckedModeBanner: false,
        theme: AppTheme.darkTheme,
        home: const AuthGate(),
      ),
    );
  }
}

class AuthGate extends StatelessWidget {
  const AuthGate({super.key});

  @override
  Widget build(BuildContext context) {
    final auth = context.watch<AuthService>();
    if (!auth.isAuthenticated) {
      return const LoginScreen();
    }
    return const MainNavigationShell();
  }
}

class MainNavigationShell extends StatefulWidget {
  const MainNavigationShell({super.key});

  @override
  State<MainNavigationShell> createState() => _MainNavigationShellState();
}

class _MainNavigationShellState extends State<MainNavigationShell> {
  int _currentIndex = 0;

  final List<Widget> _screens = const [
    DashboardScreen(),
    ModesScreen(),
    RemindersScreen(),
    TelemetryScreen(),
    InboxScreen(),
    SettingsScreen(),
  ];

  @override
  Widget build(BuildContext context) {
    final service = context.watch<SupabaseService>();
    final alert = service.consumeLatestAlert();
    if (alert != null) {
      WidgetsBinding.instance.addPostFrameCallback((_) {
        if (!mounted) return;
        Color bg = const Color(0xFF00E5FF);
        if (alert.kind == 'guard' || alert.kind == 'alarm') {
          bg = Colors.redAccent;
          HapticFeedback.heavyImpact();
          SystemSound.play(SystemSoundType.alert);
        } else if (alert.kind == 'posture') {
          bg = Colors.deepOrangeAccent;
          HapticFeedback.mediumImpact();
        } else if (alert.kind == 'care' || alert.kind == 'pomodoro') {
          bg = Colors.greenAccent;
        }
        ScaffoldMessenger.of(context).showSnackBar(
          SnackBar(
            backgroundColor: bg,
            duration: const Duration(seconds: 6),
            behavior: SnackBarBehavior.floating,
            action: SnackBarAction(
              label: 'Aç',
              textColor: Colors.black,
              onPressed: () {
                if (!mounted) return;
                setState(() => _currentIndex = alert.kind == 'alarm' ? 2 : 4);
              },
            ),
            content: Column(
              mainAxisSize: MainAxisSize.min,
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Text(alert.title, style: const TextStyle(fontWeight: FontWeight.bold, color: Colors.black)),
                Text(alert.body, style: const TextStyle(color: Colors.black87, fontSize: 12)),
              ],
            ),
          ),
        );
      });
    }

    return Scaffold(
      body: IndexedStack(
        index: _currentIndex,
        children: _screens,
      ),
      bottomNavigationBar: NavigationBar(
        selectedIndex: _currentIndex,
        onDestinationSelected: (index) {
          setState(() => _currentIndex = index);
        },
        destinations: [
          const NavigationDestination(
            icon: Icon(Icons.dashboard_outlined),
            selectedIcon: Icon(Icons.dashboard, color: Color(0xFF00E5FF)),
            label: 'Panel',
          ),
          const NavigationDestination(
            icon: Icon(Icons.tune_outlined),
            selectedIcon: Icon(Icons.tune, color: Color(0xFF00E5FF)),
            label: 'Modlar',
          ),
          const NavigationDestination(
            icon: Icon(Icons.alarm_outlined),
            selectedIcon: Icon(Icons.alarm, color: Color(0xFF00E5FF)),
            label: 'Alarmlar',
          ),
          const NavigationDestination(
            icon: Icon(Icons.show_chart_outlined),
            selectedIcon: Icon(Icons.show_chart, color: Color(0xFF00E5FF)),
            label: 'Telemetri',
          ),
          NavigationDestination(
            icon: Badge(
              isLabelVisible: service.unreadInboxCount > 0,
              label: Text('${service.unreadInboxCount}'),
              child: const Icon(Icons.inbox_outlined),
            ),
            selectedIcon: Badge(
              isLabelVisible: service.unreadInboxCount > 0,
              label: Text('${service.unreadInboxCount}'),
              child: const Icon(Icons.inbox, color: Color(0xFF00E5FF)),
            ),
            label: 'Özetler',
          ),
          const NavigationDestination(
            icon: Icon(Icons.settings_outlined),
            selectedIcon: Icon(Icons.settings, color: Color(0xFF00E5FF)),
            label: 'Ayarlar',
          ),
        ],
      ),
    );
  }
}
