import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:go_router/go_router.dart';

import 'core/app_shell.dart';
import 'core/push_service.dart';
import 'core/theme.dart';
import 'features/auth/auth_provider.dart';
import 'features/auth/login_screen.dart';
import 'features/contacts/contacts_screen.dart';
import 'features/dashboard/dashboard_screen.dart';
import 'features/forms/operation_form_sheet.dart';
import 'features/ledger/ledger_screen.dart';
import 'features/ledger/operation_detail_screen.dart';
import 'features/pending/pending_screen.dart';
import 'features/reports/reports_screen.dart';

void main() {
  WidgetsFlutterBinding.ensureInitialized();
  runApp(const ProviderScope(child: ContabilidadApp()));
}

class ContabilidadApp extends ConsumerStatefulWidget {
  const ContabilidadApp({super.key});

  @override
  ConsumerState<ContabilidadApp> createState() => _ContabilidadAppState();
}

class _ContabilidadAppState extends ConsumerState<ContabilidadApp> {
  late final GoRouter _router;

  @override
  void initState() {
    super.initState();
    _router = _createRouter();
    Future.microtask(() async {
      await ref.read(themeModeProvider.notifier).loadSavedTheme();
      await PushService.initPushService(
        onNotificationTap: (operationId) {
          if (operationId != null && operationId.isNotEmpty) {
            _router.push('/operations/$operationId');
          }
        },
        onTokenRefresh: (token) =>
            ref.read(authProvider.notifier).registerProvidedFcmToken(token),
      );
      await ref.read(authProvider.notifier).checkSession();
    });
  }

  GoRouter _createRouter() {
    return GoRouter(
      initialLocation: '/cajas',
      refreshListenable: _AuthRouterRefresh(ref),
      redirect: (context, state) {
        final authState = ref.read(authProvider);
        final loc = state.matchedLocation;

        if (authState.status == AuthStatus.unknown) {
          return loc == '/cargando' ? null : '/cargando';
        }

        if (authState.status == AuthStatus.unauthenticated) {
          return loc == '/login' ? null : '/login';
        }

        if (loc == '/login' || loc == '/cargando') {
          return '/cajas';
        }

        return null;
      },
      routes: [
        GoRoute(
          path: '/cargando',
          builder: (context, state) => const _SessionLoadingScreen(),
        ),
        GoRoute(
          path: '/login',
          builder: (context, state) => const LoginScreen(),
        ),
        ShellRoute(
          builder: (context, state, child) {
            return AppShell(
              currentPath: state.matchedLocation,
              onCreateOperation: () => showCreateOperationSheet(context, ref),
              child: child,
            );
          },
          routes: [
            GoRoute(
              path: '/cajas',
              builder: (context, state) => const DashboardScreen(),
            ),
            GoRoute(
              path: '/pendientes',
              builder: (context, state) => const PendingScreen(),
            ),
            GoRoute(
              path: '/pizarra',
              builder: (context, state) => LedgerScreen(
                initialAccountCode: state.uri.queryParameters['account'],
              ),
            ),
            GoRoute(
              path: '/reportes',
              builder: (context, state) => const ReportsScreen(),
            ),
            GoRoute(
              path: '/agenda',
              builder: (context, state) => const ContactsScreen(),
            ),
          ],
        ),
        GoRoute(
          path: '/operations/:id',
          builder: (context, state) => OperationDetailScreen(
            operationId: state.pathParameters['id'] ?? '',
          ),
        ),
      ],
    );
  }

  @override
  void dispose() {
    _router.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final themeMode = ref.watch(themeModeProvider);

    return MaterialApp.router(
      title: 'Cuadre',
      debugShowCheckedModeBanner: false,
      themeMode: themeMode,
      theme: AppTheme.light(),
      darkTheme: AppTheme.dark(),
      routerConfig: _router,
    );
  }
}

class _AuthRouterRefresh extends ChangeNotifier {
  _AuthRouterRefresh(WidgetRef ref) {
    _sub = ref.listenManual<AuthState>(
      authProvider,
      (_, __) => notifyListeners(),
    );
  }

  late final ProviderSubscription<AuthState> _sub;

  @override
  void dispose() {
    _sub.close();
    super.dispose();
  }
}

class _SessionLoadingScreen extends StatelessWidget {
  const _SessionLoadingScreen();

  @override
  Widget build(BuildContext context) {
    return Scaffold(
      body: Center(
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            const CircularProgressIndicator(),
            const SizedBox(height: 16),
            Text(
              'Verificando sesión...',
              style: TextStyle(color: AppTheme.mutedText(context)),
            ),
          ],
        ),
      ),
    );
  }
}
