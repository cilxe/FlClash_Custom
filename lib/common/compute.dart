import 'package:fl_clash/enum/enum.dart';
import 'package:fl_clash/models/models.dart';
import 'package:freezed_annotation/freezed_annotation.dart'
    show EqualUnmodifiableListView;

import 'proxy_index.dart';
import 'string.dart';

List<Group> computeSort({
  required List<Group> groups,
  required ProxiesSortType sortType,
  required DelayMap delayMap,
  required Map<String, String> selectedMap,
  required String defaultTestUrl,
}) {
  return switch (sortType) {
    ProxiesSortType.none => [
      for (final group in groups) group.copyWith(all: group.all),
    ],
    ProxiesSortType.name => [
      for (final group in groups)
        group.copyWith(all: fastSortProxiesByName(group.all)),
    ],
    ProxiesSortType.delay => _sortGroupsByDelay(
      groups: groups,
      delayMap: delayMap,
      selectedMap: selectedMap,
      defaultTestUrl: defaultTestUrl,
    ),
  };
}

List<Group> _sortGroupsByDelay({
  required List<Group> groups,
  required DelayMap delayMap,
  required Map<String, String> selectedMap,
  required String defaultTestUrl,
}) {
  final ranksByUrl = <String, Map<String, int>>{};
  final result = <Group>[];
  for (final group in groups) {
    final testUrl = group.testUrl.takeFirstValid([defaultTestUrl]);
    final groupRanks = ranksByUrl[testUrl] ??= groupDelayRanks(
      groups: groups,
      testUrl: testUrl,
      selectedMap: selectedMap,
      delayMap: delayMap,
    );
    result.add(
      group.copyWith(
        all: fastSortProxiesByDelay(
          proxies: group.all,
          delayMap: delayMap,
          testUrl: testUrl,
          groupRanks: groupRanks,
        ),
      ),
    );
  }
  return result;
}

/// Built-in adapters whose delay probe always fails, so a timeout says nothing.
const _unprobeableProxyTypes = {
  'Reject',
  'RejectDrop',
  'Pass',
  'PassRule',
  'Rematch',
  'Compatible',
  'Dns',
};

List<Group> computeHideTimeout({
  required List<Group> groups,
  required List<Group> allGroups,
  required DelayMap delayMap,
  required Map<String, String> selectedMap,
  required String defaultTestUrl,
}) {
  if (delayMap.isEmpty) {
    return groups;
  }
  List<Group>? updated;
  for (var g = 0; g < groups.length; g++) {
    final group = groups[g];
    final delays = delayMap[group.testUrl.takeFirstValid([defaultTestUrl])];
    if (delays == null || delays.isEmpty) {
      updated?.add(group);
      continue;
    }
    final proxies = group.all;
    String? selectedName;
    List<Proxy>? visible;
    for (var i = 0; i < proxies.length; i++) {
      final proxy = proxies[i];
      final delay = delays[proxy.name];
      if (delay == null || delay > 0) {
        visible?.add(proxy);
        continue;
      }
      selectedName ??= (allGroups.getGroup(group.name) ?? group)
          .getCurrentSelectedName(selectedMap[group.name] ?? '');
      // A group's delay is its pick's, and hiding it would take away the only
      // way to choose the group where the mode does not show it on its own.
      if (proxy.name == selectedName ||
          allGroups.getGroup(proxy.name) != null ||
          _unprobeableProxyTypes.contains(proxy.type)) {
        visible?.add(proxy);
        continue;
      }
      visible ??= proxies.sublist(0, i);
    }
    if (visible == null || visible.isEmpty) {
      updated?.add(group);
      continue;
    }
    updated ??= groups.sublist(0, g);
    updated.add(group.copyWith(all: EqualUnmodifiableListView<Proxy>(visible)));
  }
  return updated == null ? groups : EqualUnmodifiableListView<Group>(updated);
}

SelectedProxyState getRealSelectedProxyState(
  SelectedProxyState state, {
  required List<Group> groups,
  required Map<String, String> selectedMap,
}) {
  if (state.proxyName.isEmpty) return state;
  final group = groups.getGroup(state.proxyName);
  final newState = state.copyWith(group: true);
  if (group == null) return newState;
  final currentSelectedName = group.getCurrentSelectedName(
    selectedMap[newState.proxyName] ?? '',
  );
  if (currentSelectedName.isEmpty) {
    return newState;
  }
  return getRealSelectedProxyState(
    newState.copyWith(proxyName: currentSelectedName, testUrl: group.testUrl),
    groups: groups,
    selectedMap: selectedMap,
  );
}

SelectedProxyState computeRealSelectedProxyState(
  String proxyName, {
  required List<Group> groups,
  required Map<String, String> selectedMap,
}) {
  return getRealSelectedProxyState(
    SelectedProxyState(proxyName: proxyName),
    groups: groups,
    selectedMap: selectedMap,
  );
}

String delayTestKey(String testUrl, String proxyName) {
  return '$testUrl\u0000$proxyName';
}

DelayState computeProxyDelayState({
  required String proxyName,
  required String testUrl,
  required List<Group> groups,
  required Map<String, String> selectedMap,
  required DelayMap delayMap,
}) {
  final state = computeRealSelectedProxyState(
    proxyName,
    groups: groups,
    selectedMap: selectedMap,
  );
  final currentDelayMap =
      delayMap[state.testUrl.takeFirstValid([testUrl])] ?? {};
  final delay = currentDelayMap[state.proxyName];
  return DelayState(delay: delay ?? 0, group: state.group);
}

/// Pick GLOBAL inherits on switching to global mode with no saved GLOBAL
/// pick (core default: DIRECT); null keeps a saved pick, DIRECT included.
/// Order: current group, first visible groups, GLOBAL members; a group is
/// preferred over a node so url-test/fallback behaviour survives.
String? computeGlobalSelection({
  required List<Group> groups,
  required Map<String, String> selectedMap,
  String? currentGroupName,
}) {
  final globalName = GroupName.GLOBAL.name;
  final members = groups.getGroup(globalName)?.all ?? const <Proxy>[];
  bool isMember(String name) =>
      members.isEmpty || members.any((proxy) => proxy.name == name);
  final existing = selectedMap[globalName] ?? '';
  if (existing.isNotEmpty && isMember(existing)) {
    return null;
  }
  bool usable(String name) =>
      name.isNotEmpty &&
      name != globalName &&
      name != 'DIRECT' &&
      name != 'REJECT' &&
      isMember(name);
  final groupNames = {for (final group in groups) group.name};

  String? fromGroup(Group group) {
    if (group.name == globalName) {
      return null;
    }
    if (group.type.isComputedSelected) {
      return usable(group.name) ? group.name : null;
    }
    final pick = group.getCurrentSelectedName(selectedMap[group.name] ?? '');
    if (!usable(pick)) {
      return null;
    }
    if (groupNames.contains(pick)) {
      return pick;
    }
    return usable(group.name) ? group.name : pick;
  }

  final current = currentGroupName == null
      ? null
      : groups.getGroup(currentGroupName);
  if (current != null) {
    final candidate = fromGroup(current);
    if (candidate != null) {
      return candidate;
    }
  }
  for (final group in groups) {
    if (group.hidden != false) {
      continue;
    }
    final candidate = fromGroup(group);
    if (candidate != null) {
      return candidate;
    }
  }
  for (final proxy in members) {
    if (groupNames.contains(proxy.name) && usable(proxy.name)) {
      return proxy.name;
    }
  }
  for (final proxy in members) {
    if (usable(proxy.name)) {
      return proxy.name;
    }
  }
  return null;
}
