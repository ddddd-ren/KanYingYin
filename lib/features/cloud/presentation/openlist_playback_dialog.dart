import 'dart:convert';

import 'package:crypto/crypto.dart';
import 'package:flutter/material.dart'; // ignore: deprecated_member_use
import 'package:flutter_modular/flutter_modular.dart';
import 'package:kanyingyin/features/library/application/library_management.dart';
import 'package:kanyingyin/features/settings/application/typed_settings.dart';
import 'package:kanyingyin/modules/cloud/cloud_source.dart';
import 'package:kanyingyin/services/cloud/cloud_playback_resolver.dart';
import 'package:kanyingyin/services/cloud/cloud_source_badge.dart';
import 'package:kanyingyin/services/cloud/openlist_address.dart';

/// 一个播放列表只确认一次相同线路。续播若更换了服务器或线路，重新征求选择。
CloudPlaybackResolver openListPlaybackResolver(BuildContext context,
    {TypedSettings? settings}) {
  final accepted = <(String, String, OpenListPlaybackRoute)>{};
  return CloudPlaybackResolver(
      confirmOpenListRoute: (source, target, route) async {
    final address = OpenListAddress.normalize(source.baseUrl);
    final key = (source.id, address, route);
    if (accepted.contains(key)) return true;
    if (!context.mounted) return false;
    LibraryManagementStore? store;
    try {
      store = LibraryManagementStore(settings ?? Modular.get<TypedSettings>());
    } on Object {
      // 设置不可用时，仍可确认本次播放。
    }
    final confirmed =
        await confirmServerPlayback(context, source, target, route, store);
    if (confirmed) accepted.add(key);
    return confirmed;
  });
}

Future<bool> confirmServerPlayback(
    BuildContext context,
    CloudSource source,
    CloudPlaybackTarget target,
    OpenListPlaybackRoute route,
    LibraryManagementStore? store) async {
  // 只记住当前影片和连接的选择，不记录播放链接或授权参数。
  final digest = sha256.convert(utf8.encode(jsonEncode([
    source.id,
    OpenListAddress.normalize(source.baseUrl),
    target.stableId,
  ])));
  final scope = 'openlist-route:$digest';
  try {
    if (store?.preferred(scope) == route.name) return true;
  } on Object {
    // 偏好损坏时仍显示线路确认。
  }
  final proxy = route == OpenListPlaybackRoute.proxy;
  var remember = false;
  final play = await showDialog<bool>(
    context: context,
    builder: (context) => StatefulBuilder(
        builder: (context, change) => AlertDialog(
              title: const Text('选择 115 播放线路'),
              scrollable: true,
              content: SizedBox(
                  width: 430,
                  child: Column(
                    mainAxisSize: MainAxisSize.min,
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      Text(source.connectionName),
                      const SizedBox(height: 12),
                      for (final option in OpenListPlaybackRoute.values)
                        ListTile(
                          contentPadding: EdgeInsets.zero,
                          enabled: route == option,
                          leading: Icon(route == option
                              ? Icons.check_circle_outline
                              : Icons.block),
                          title: Text(option == OpenListPlaybackRoute.direct
                              ? '服务器直链'
                              : '服务器中转'),
                          subtitle: Text(route != option
                              ? '当前挂载未提供此线路'
                              : proxy
                                  ? '视频流量经过 OpenList 服务器，受服务器带宽限制'
                                  : '由服务器获取地址，电脑直接从 115 读取原画'),
                        ),
                      if (proxy)
                        const Text('100 GB 的两小时电影平均约需 111 Mbps。大文件建议优先选择本机来源。'),
                      if (store != null)
                        CheckboxListTile(
                          contentPadding: EdgeInsets.zero,
                          value: remember,
                          onChanged: (value) =>
                              change(() => remember = value == true),
                          title: const Text('记住这部影片的线路'),
                        ),
                    ],
                  )),
              actions: [
                TextButton(
                    onPressed: () => Navigator.pop(context, false),
                    child: const Text('取消')),
                FilledButton(
                    onPressed: () => Navigator.pop(context, true),
                    child: Text(proxy ? '使用中转播放' : '使用直链播放')),
              ],
            )),
  );
  if (play != true || !context.mounted) return false;
  try {
    await store?.prefer(scope, remember ? route.name : null);
  } on Object {
    if (context.mounted) {
      ScaffoldMessenger.maybeOf(context)
          ?.showSnackBar(const SnackBar(content: Text('本次可以播放，未能保存线路偏好')));
    }
  }
  return true;
}
