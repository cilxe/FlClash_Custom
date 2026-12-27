import 'dart:async';

import 'package:fl_clash/core/core.dart';
import 'package:fl_clash/enum/enum.dart';
import 'package:fl_clash/models/models.dart';
import 'package:fl_clash/providers/action.dart';
import 'package:fl_clash/providers/app.dart';
import 'package:fl_clash/providers/config.dart';
import 'package:fl_clash/providers/core.dart';
import 'package:fl_clash/providers/database.dart';
import 'package:fl_clash/providers/state.dart';
import 'package:fl_clash/state.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:mocktail/mocktail.dart';
import 'package:package_info_plus/package_info_plus.dart';
import 'package:riverpod/riverpod.dart';

import '../helpers/core_mocks.dart';
import '../helpers/test_profiles.dart';

const runningVersion = '0.8.96';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  late CoreMocks mocks;

  setUp(() => mocks = coreMocks());

  setUpAll(() {
    globalState.packageInfo = PackageInfo(
      appName: 'FlClash',
      packageName: 'com.follow.clash',
      version: runningVersion,
      buildNumber: '1',
    );
  });

  ProviderContainer buildContainer() {
    final container = ProviderContainer(
      overrides: [coreHandlerProvider.overrideWithValue(mocks.controller)],
    );
    addTearDown(container.dispose);
    return container;
  }

  group('CommonAction.updateMode', () {
    test('advances through every mode and wraps back to the first', () {
      final container = ProviderContainer(
        overrides: [
          coreHandlerProvider.overrideWithValue(mocks.controller),
          profilesProvider.overrideWith(() => TestProfiles()),
        ],
      );
      addTearDown(container.dispose);
      final action = container.read(commonActionProvider.notifier);
      container
          .read(patchClashConfigProvider.notifier)
          .update((state) => state.copyWith(mode: Mode.values.first));

      final seen = <Mode>[container.read(patchClashConfigProvider).mode];
      for (var i = 0; i < Mode.values.length; i++) {
        action.updateMode();
        seen.add(container.read(patchClashConfigProvider).mode);
      }

      expect(seen.sublist(0, Mode.values.length), Mode.values);
      expect(seen.last, Mode.values.first, reason: 'wraps after the last mode');
    });

    test('cycling into global inherits the current outbound into GLOBAL', () {
      final profile = Profile.normal(label: 'p').copyWith(
        id: 1,
        currentGroupName: 'Main',
        selectedMap: {'Main': 'HK-01'},
      );
      final container = ProviderContainer(
        overrides: [
          coreHandlerProvider.overrideWithValue(mocks.controller),
          profilesProvider.overrideWith(() => TestProfiles([profile])),
          currentProfileIdProvider.overrideWithBuild((_, _) => profile.id),
        ],
      );
      addTearDown(container.dispose);
      container.read(groupsProvider.notifier).value = const [
        Group(
          name: 'Main',
          type: GroupType.Selector,
          hidden: false,
          now: 'HK-01',
          all: [Proxy(name: 'HK-01', type: 'ss')],
        ),
        Group(
          name: 'GLOBAL',
          type: GroupType.Selector,
          hidden: true,
          all: [
            Proxy(name: 'DIRECT', type: 'Direct'),
            Proxy(name: 'HK-01', type: 'ss'),
            Proxy(name: 'Main', type: 'Selector'),
          ],
        ),
      ];
      container
          .read(patchClashConfigProvider.notifier)
          .update((state) => state.copyWith(mode: Mode.rule));

      container.read(commonActionProvider.notifier).updateMode();

      expect(container.read(patchClashConfigProvider).mode, Mode.global);
      expect(
        container.read(currentProfileProvider)?.selectedMap['GLOBAL'],
        'Main',
      );
      expect(
        container.read(currentProfileProvider)?.currentGroupName,
        GroupName.GLOBAL.name,
      );
    });
  });

  group('CommonAction.updateSpeedStatistics', () {
    test('toggles the tray title flag both ways', () {
      final container = buildContainer();
      final action = container.read(commonActionProvider.notifier);
      final initial = container.read(appSettingProvider).showTrayTitle;

      action.updateSpeedStatistics();
      expect(container.read(appSettingProvider).showTrayTitle, !initial);

      action.updateSpeedStatistics();
      expect(container.read(appSettingProvider).showTrayTitle, initial);
    });
  });

  group('CommonAction.setTrafficFeed', () {
    late StreamController<TrafficSample> feed;

    ProviderContainer buildFeedContainer({bool connected = true}) {
      final container = buildContainer();
      container.read(commonActionProvider);
      if (connected) {
        container.read(coreStatusProvider.notifier).value =
            CoreStatus.connected;
      }
      return container;
    }

    void stubFeed() {
      when(
        () => mocks.api.watchTraffic(
          intervalMs: any(named: 'intervalMs'),
          onlyProxy: any(named: 'onlyProxy'),
          changesOnly: any(named: 'changesOnly'),
        ),
      ).thenAnswer((_) => feed.stream);
    }

    setUp(() {
      feed = StreamController<TrafficSample>.broadcast();
      stubFeed();
    });

    tearDown(() => feed.close());

    test('records the sampled traffic and the running total', () async {
      final container = buildFeedContainer();
      container
          .read(appSettingProvider.notifier)
          .update((state) => state.copyWith(onlyStatisticsProxy: true));

      container
          .read(commonActionProvider.notifier)
          .setTrafficFeed(TrafficFeed.everySecond);
      feed.add(
        const TrafficSample(up: 10, down: 20, totalUp: 100, totalDown: 200),
      );
      await pumpEventQueue();

      expect(container.read(trafficsProvider).list.last.up, 10);
      expect(container.read(trafficsProvider).list.last.down, 20);
      expect(
        container.read(totalTrafficProvider),
        const Traffic(up: 100, down: 200),
      );
      verify(
        () => mocks.api.watchTraffic(
          intervalMs: 1000,
          onlyProxy: true,
          changesOnly: false,
        ),
      ).called(1);
    });

    test('does not subscribe while the core is not connected', () async {
      final container = buildFeedContainer(connected: false);

      container
          .read(commonActionProvider.notifier)
          .setTrafficFeed(TrafficFeed.everySecond);
      await pumpEventQueue();

      expect(feed.hasListener, isFalse);

      container.read(coreStatusProvider.notifier).value = CoreStatus.connected;
      await pumpEventQueue();

      expect(feed.hasListener, isTrue);
    });

    test('ends the subscription when the feed is turned off', () async {
      final container = buildFeedContainer();
      final action = container.read(commonActionProvider.notifier);

      action.setTrafficFeed(TrafficFeed.everySecond);
      await pumpEventQueue();
      expect(feed.hasListener, isTrue);

      action.setTrafficFeed(TrafficFeed.off);
      await pumpEventQueue();
      expect(feed.hasListener, isFalse);
    });

    test('turning the feed on twice subscribes once', () async {
      final container = buildFeedContainer();
      final action = container.read(commonActionProvider.notifier);

      action
        ..setTrafficFeed(TrafficFeed.everySecond)
        ..setTrafficFeed(TrafficFeed.everySecond);

      verify(
        () => mocks.api.watchTraffic(
          intervalMs: any(named: 'intervalMs'),
          onlyProxy: any(named: 'onlyProxy'),
          changesOnly: any(named: 'changesOnly'),
        ),
      ).called(1);
    });

    test('a feed of changes asks for changed samples only, and moving '
        'between feeds subscribes again', () async {
      final container = buildFeedContainer();
      final action = container.read(commonActionProvider.notifier);

      action.setTrafficFeed(TrafficFeed.changesOnly);
      verify(
        () => mocks.api.watchTraffic(
          intervalMs: 1000,
          onlyProxy: any(named: 'onlyProxy'),
          changesOnly: true,
        ),
      ).called(1);

      action.setTrafficFeed(TrafficFeed.everySecond);
      verify(
        () => mocks.api.watchTraffic(
          intervalMs: 1000,
          onlyProxy: any(named: 'onlyProxy'),
          changesOnly: false,
        ),
      ).called(1);
      await pumpEventQueue();
      expect(feed.hasListener, isTrue);
    });

    test('resubscribes with the new filter when it changes', () async {
      final container = buildFeedContainer();
      container
          .read(commonActionProvider.notifier)
          .setTrafficFeed(TrafficFeed.everySecond);

      container
          .read(appSettingProvider.notifier)
          .update((state) => state.copyWith(onlyStatisticsProxy: true));

      verify(
        () => mocks.api.watchTraffic(
          intervalMs: 1000,
          onlyProxy: true,
          changesOnly: false,
        ),
      ).called(1);
    });

    test('keeps the total untouched when the feed fails', () async {
      final container = buildFeedContainer();
      final before = container.read(totalTrafficProvider);
      container
          .read(commonActionProvider.notifier)
          .setTrafficFeed(TrafficFeed.everySecond);

      feed.addError(StateError('core down'));
      await pumpEventQueue();

      expect(container.read(totalTrafficProvider), before);
      expect(feed.hasListener, isTrue);
    });
  });

  group('auto delay test on connect', () {
    test('setting defaults to on, including for stored settings', () {
      expect(const AppSettingProps().autoDelayTestOnStart, isTrue);
      expect(AppSettingProps.fromJson(const {}).autoDelayTestOnStart, isTrue);
    });

    test('only starting with the setting on triggers', () {
      expect(shouldAutoDelayTest(starting: true, enabled: true), isTrue);
      expect(shouldAutoDelayTest(starting: true, enabled: false), isFalse);
      expect(shouldAutoDelayTest(starting: false, enabled: true), isFalse);
    });

    ProviderContainer buildAutoContainer() {
      final container = ProviderContainer(
        overrides: [
          coreHandlerProvider.overrideWithValue(mocks.controller),
          profilesProvider.overrideWith(() => TestProfiles()),
          currentProfileIdProvider.overrideWithBuild((_, _) => null),
        ],
      );
      addTearDown(container.dispose);
      return container;
    }

    Future<void> connect(ProviderContainer container) async {
      container.read(commonActionProvider.notifier);
      container.read(groupsProvider.notifier).value = const [
        Group(
          type: GroupType.Selector,
          name: 'Proxy',
          hidden: false,
          all: [Proxy(name: 'HK-01', type: 'ss')],
        ),
      ];
      container.read(runTimeProvider.notifier).value = 1;
      container
          .read(commonActionProvider.notifier)
          .scheduleAutoDelayTestOnConnect();
      await pumpEventQueue();
      await Future<void>.delayed(const Duration(milliseconds: 100));
      await pumpEventQueue();
    }

    test('connecting tests all groups when enabled', () async {
      when(
        () => mocks.api.testDelay(
          any(),
          url: any(named: 'url'),
          timeout: any(named: 'timeout'),
          abort: any(named: 'abort'),
        ),
      ).thenAnswer(
        (_) async => const DelayResult(name: 'HK-01', url: '', value: 42),
      );
      final container = buildAutoContainer();

      await connect(container);

      verify(
        () => mocks.api.testDelay(
          'HK-01',
          url: any(named: 'url'),
          timeout: any(named: 'timeout'),
          abort: any(named: 'abort'),
        ),
      ).called(1);
    });

    test('connecting does not test when the setting is off', () async {
      final container = buildAutoContainer();
      container
          .read(appSettingProvider.notifier)
          .update((state) => state.copyWith(autoDelayTestOnStart: false));

      await connect(container);

      verifyNever(
        () => mocks.api.testDelay(
          any(),
          url: any(named: 'url'),
          timeout: any(named: 'timeout'),
          abort: any(named: 'abort'),
        ),
      );
    });
  });
}
