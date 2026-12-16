import 'package:firebase_auth/firebase_auth.dart';
import 'package:firebase_core/firebase_core.dart';
import 'package:flutter/material.dart';
import 'package:flutter_application_1/l10n/app_localizations.dart';
import 'package:flutter_application_1/main.dart' as app;
import 'package:flutter_application_1/screens/shared/settings_screen.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:integration_test/integration_test.dart';
import 'package:shared_preferences/shared_preferences.dart';

// Test citizen account used only to get into the app (setup, not a test).
const _citizenEmail = 'testt@gmail.com';
const _citizenPassword = '123456';

final _en = lookupAppLocalizations(const Locale('en'));
final _ar = lookupAppLocalizations(const Locale('ar'));

// ── STABLE FINDERS ────────────────────────────────────────────────────
final _bottomNav = find.byKey(const ValueKey('citizen_bottomNav'));
final _emailField = find.byKey(const ValueKey('login_emailField'));
final _passwordField = find.byKey(const ValueKey('login_passwordField'));
final _loginButton = find.byKey(const ValueKey('login_submitButton'));
final _settingsButton = find.byKey(const ValueKey('profile_settingsButton'));
final _darkModeSwitch = find.byKey(const ValueKey('settings_darkModeSwitch'));
final _arabicTile = find.byKey(const ValueKey('settings_language_ar'));
final _englishTile = find.byKey(const ValueKey('settings_language_en'));
final _submitButton = find.byKey(const ValueKey('submitIssue_submitButton'));

Finder _navItem(IconData icon) =>
    find.descendant(of: _bottomNav, matching: find.byIcon(icon));

Finder _appBarTitle(String text) =>
    find.widgetWithText(AppBar, text).hitTestable();

// ── HELPERS ───────────────────────────────────────────────────────────
Future<void> _settle(WidgetTester tester) => tester.pumpAndSettle(
      const Duration(milliseconds: 100),
      EnginePhase.sendSemanticsUpdate,
      const Duration(seconds: 15),
    );

/// Pumps frames until [finder] matches, for waits that depend on the
/// network (Firebase) and may never "settle" because of spinners.
Future<void> _pumpUntilFound(
  WidgetTester tester,
  Finder finder, {
  Duration timeout = const Duration(seconds: 30),
}) async {
  final end = DateTime.now().add(timeout);
  while (DateTime.now().isBefore(end)) {
    await tester.pump(const Duration(milliseconds: 200));
    if (finder.evaluate().isNotEmpty) return;
  }
  fail('Timed out after $timeout waiting for $finder');
}

Future<void> _tapAndSettle(WidgetTester tester, Finder finder) async {
  await tester.ensureVisible(finder);
  await tester.pump();
  await tester.tap(finder);
  await _settle(tester);
}

/// Starts the app from a clean state (light theme, English, signed out,
/// welcome screen already seen) and logs in as the test citizen.
Future<void> _startAsCitizen(WidgetTester tester) async {
  final prefs = await SharedPreferences.getInstance();
  await prefs.setBool('seen_welcome', true);
  await prefs.setBool('dark_mode', false);
  await prefs.setString('language', 'en');

  // Unmount any app left from a previous test before signing out, so its
  // Firestore listeners don't fire against a signed-out user.
  await tester.pumpWidget(const SizedBox.shrink());
  await _settle(tester);

  await Firebase.initializeApp();
  await FirebaseAuth.instance.signOut();

  app.main();
  await _pumpUntilFound(tester, _emailField);

  await tester.enterText(_emailField, _citizenEmail);
  await tester.enterText(_passwordField, _citizenPassword);
  await tester.testTextInput.receiveAction(TextInputAction.done);
  await tester.tap(_loginButton);
  await _pumpUntilFound(tester, _bottomNav);
  await _settle(tester);
}

Future<void> _openSettings(WidgetTester tester) async {
  await tester.tap(_navItem(Icons.person_outline));
  await _pumpUntilFound(tester, _settingsButton);
  await _settle(tester);
  await _tapAndSettle(tester, _settingsButton);
  expect(find.byType(SettingsScreen), findsOneWidget);
}

Brightness _brightness(WidgetTester tester) =>
    Theme.of(tester.element(find.byType(SettingsScreen))).brightness;

TextDirection _direction(WidgetTester tester) =>
    Directionality.of(tester.element(_bottomNav));

/// Taps a language tile; the app restarts and returns to the citizen home.
Future<void> _switchLanguage(
  WidgetTester tester,
  Finder tile,
  AppLocalizations expected,
) async {
  await _tapAndSettle(tester, tile);
  await _pumpUntilFound(
    tester,
    find.descendant(of: _bottomNav, matching: find.text(expected.home)),
  );
  await _settle(tester);
}

// ── TESTS ─────────────────────────────────────────────────────────────
void main() {
  IntegrationTestWidgetsFlutterBinding.ensureInitialized();

  testWidgets('Dark mode toggle', (tester) async {
    await _startAsCitizen(tester);
    await _openSettings(tester);
    expect(_brightness(tester), Brightness.light);

    await _tapAndSettle(tester, _darkModeSwitch);
    expect(_brightness(tester), Brightness.dark);

    await _tapAndSettle(tester, _darkModeSwitch);
    expect(_brightness(tester), Brightness.light);
  });

  testWidgets('Language switch', (tester) async {
    await _startAsCitizen(tester);
    expect(_direction(tester), TextDirection.ltr);

    await _openSettings(tester);
    await _switchLanguage(tester, _arabicTile, _ar);
    expect(find.text(_ar.seeMoreIssues), findsOneWidget);
    expect(_direction(tester), TextDirection.rtl);

    await _openSettings(tester);
    await _switchLanguage(tester, _englishTile, _en);
    expect(find.text(_en.seeMoreIssues), findsOneWidget);
    expect(_direction(tester), TextDirection.ltr);
  });

  testWidgets('Submit issue form validation', (tester) async {
    await _startAsCitizen(tester);
    await _tapAndSettle(tester, _navItem(Icons.add_circle_outline));
    expect(_appBarTitle(_en.submitIssue), findsOneWidget);

    await _tapAndSettle(tester, _submitButton);

    expect(find.text('Title is required'), findsOneWidget);
    expect(find.text('Description is required'), findsOneWidget);
    // Nothing was submitted: no progress state, button still enabled,
    // and the user is still on the Submit Issue screen.
    expect(find.text(_en.submitting), findsNothing);
    expect(tester.widget<ButtonStyleButton>(_submitButton).enabled, isTrue);
    expect(_appBarTitle(_en.submitIssue), findsOneWidget);
  });

  testWidgets('Bottom navigation', (tester) async {
    await _startAsCitizen(tester);
    final home = find.text(_en.seeMoreIssues).hitTestable();
    expect(home, findsOneWidget);

    await _tapAndSettle(tester, _navItem(Icons.add_circle_outline));
    expect(_appBarTitle(_en.submitIssue), findsOneWidget);
    expect(home, findsNothing);

    await _tapAndSettle(tester, _navItem(Icons.list_alt_outlined));
    expect(_appBarTitle(_en.myIssues), findsOneWidget);
    expect(_appBarTitle(_en.submitIssue), findsNothing);

    await _tapAndSettle(tester, _navItem(Icons.home_outlined));
    expect(home, findsOneWidget);
    expect(_appBarTitle(_en.myIssues), findsNothing);

    await tester.tap(_navItem(Icons.person_outline));
    await _pumpUntilFound(tester, _appBarTitle(_en.updateProfile));

    await tester.pageBack();
    await _settle(tester);
    expect(home, findsOneWidget);
  });
}
