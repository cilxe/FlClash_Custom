part of '../action.dart';

bool shouldAutoDelayTest({required bool starting, required bool enabled}) =>
    starting && enabled;

@Riverpod(keepAlive: true)
class CommonAction extends _$CommonAction {
  CoreController get _core => ref.read(coreHandlerProvider);
  StreamSubscription<TrafficSample>? _trafficSubscription;
  var _trafficFeed = TrafficFeed.off;
  var _autoDelayTestGeneration = 0;

  @override
  void build() {
    ref.onDispose(() => _trafficSubscription?.cancel());
    ref.listen(coreStatusProvider, (_, _) => _syncTrafficFeed());
    ref.listen(
      appSettingProvider.select((state) => state.onlyStatisticsProxy),
      (_, _) => _syncTrafficFeed(),
    );
  }

  void toggleRunning() {
    final running = !ref.read(isStartProvider);
    if (!ref.read(isDeveloperBuildProvider) && _core.androidService != null) {
      final view = ref.read(androidServiceViewProvider);
      if (running && (!view.known || view.animation == true)) return;
      ref.read(androidServiceViewProvider.notifier).animate(running);
    }
    if (!running) {
      _autoDelayTestGeneration++;
    }
    if (running && ref.read(coreStatusProvider) == CoreStatus.disconnected) {
      ref.read(setupActionProvider.notifier).resumeOnRestart();
      unawaited(
        globalState.safeRun(ref.read(coreActionProvider.notifier).restartCore),
      );
      scheduleAutoDelayTestOnConnect();
      return;
    }
    unawaited(
      globalState.safeRun(
        () => ref
            .read(setupActionProvider.notifier)
            .setRunning(
              running,
              initialize: running && !ref.read(initProvider),
            ),
      ),
    );
    if (running) {
      scheduleAutoDelayTestOnConnect();
    }
  }

  void scheduleAutoDelayTestOnConnect() {
    if (!shouldAutoDelayTest(
      starting: true,
      enabled: ref.read(appSettingProvider).autoDelayTestOnStart,
    )) {
      return;
    }
    final generation = ++_autoDelayTestGeneration;
    unawaited(globalState.safeRun(() => _autoDelayTest(generation)));
  }

  Future<void> _autoDelayTest(int generation) async {
    for (var attempt = 0; attempt < 60; attempt++) {
      if (generation != _autoDelayTestGeneration) {
        return;
      }
      final groups = ref.read(currentGroupsStateProvider).value;
      if (ref.read(isStartProvider) &&
          ref.read(runTimeProvider) != null &&
          groups.isNotEmpty) {
        await ref.read(proxiesActionProvider.notifier).delayTestGroups(groups);
        return;
      }
      await Future<void>.delayed(const Duration(milliseconds: 500));
    }
  }

  void updateSpeedStatistics() {
    ref
        .read(appSettingProvider.notifier)
        .update((state) => state.copyWith(showTrayTitle: !state.showTrayTitle));
  }

  void updateMonochromeTrayIcon() {
    ref
        .read(appSettingProvider.notifier)
        .update(
          (state) =>
              state.copyWith(monochromeTrayIcon: !state.monochromeTrayIcon),
        );
  }

  void updateMode() {
    final mode = ref.read(patchClashConfigProvider).mode;
    final index = Mode.values.indexWhere((item) => item == mode);
    if (index == -1) return;
    final nextIndex = index + 1 > Mode.values.length - 1 ? 0 : index + 1;
    // Through changeMode so cycling into global inherits the current
    // outbound into GLOBAL like every other entry point.
    ref.read(setupActionProvider.notifier).changeMode(Mode.values[nextIndex]);
  }

  /// The subscription ends with [TrafficFeed.off], so a feed nobody shows
  /// costs the Core nothing.
  void setTrafficFeed(TrafficFeed feed) {
    if (_trafficFeed == feed) {
      return;
    }
    _trafficFeed = feed;
    _syncTrafficFeed();
  }

  void _syncTrafficFeed() {
    unawaited(_trafficSubscription?.cancel());
    _trafficSubscription = null;
    if (_trafficFeed == TrafficFeed.off ||
        ref.read(coreStatusProvider) != CoreStatus.connected) {
      return;
    }
    final onlyProxy = ref.read(
      appSettingProvider.select((state) => state.onlyStatisticsProxy),
    );
    _trafficSubscription = _core.api
        .watchTraffic(
          intervalMs: 1000,
          onlyProxy: onlyProxy,
          changesOnly: _trafficFeed == TrafficFeed.changesOnly,
        )
        .listen(
          (sample) {
            ref
                .read(trafficsProvider.notifier)
                .addTraffic(trafficOf(sample.up, sample.down));
            ref.read(totalTrafficProvider.notifier).value = trafficOf(
              sample.totalUp,
              sample.totalDown,
            );
          },
          onError: (Object error) => commonPrint.log(
            'traffic feed error: ${compactError(error)}',
            logLevel: coreFailureLogLevel(error),
          ),
        );
  }
}
