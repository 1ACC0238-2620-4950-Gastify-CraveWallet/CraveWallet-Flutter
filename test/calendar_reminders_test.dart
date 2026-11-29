import 'package:cravewallet/l10n/app_localizations_en.dart';
import 'package:cravewallet/src/models.dart';
import 'package:cravewallet/src/reminder_service.dart';
import 'package:flutter/foundation.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';

void main() {
  final binding = TestWidgetsFlutterBinding.ensureInitialized();

  test('Android schedules the reminder a day early and removes it by subscription ID',
      () async {
    debugDefaultTargetPlatformOverride = TargetPlatform.android;
    addTearDown(() => debugDefaultTargetPlatformOverride = null);
    const channel = MethodChannel('com.cravewallet.app/calendar');
    final messenger = binding.defaultBinaryMessenger;
    final calls = <MethodCall>[];
    messenger.setMockMethodCallHandler(channel, (call) async {
      calls.add(call);
      return true;
    });
    addTearDown(() => messenger.setMockMethodCallHandler(channel, null));
    final service = ReminderDeviceService();
    final subscription = Subscription(
      id: 'subscription-42',
      name: 'Cloud storage',
      amount: 12,
      currency: Currency.usd,
      frequency: BillingFrequency.monthly,
      nextCharge: DateTime(2026, 12, 10),
      category: SubscriptionCategory.otros,
    );

    expect(
      await service.saveCalendarReminder(
        subscription: subscription,
        settings: const ReminderSettings(hour: 9),
        l10n: AppLocalizationsEn(),
        requestPermission: true,
        usdToPen: 3.5,
      ),
      isTrue,
    );
    expect(await service.removeCalendarReminder(subscription.id), isTrue);
    expect(calls.map((call) => call.method), ['save', 'remove']);
    expect(calls.first.arguments['start'],
        DateTime(2026, 12, 9, 9).millisecondsSinceEpoch);
    expect(calls.first.arguments['requestPermission'], isTrue);
    expect(calls.first.arguments['description'], contains('S/ 42.00'));
    expect(calls.last.arguments['subscriptionId'], 'subscription-42');
  });
}
