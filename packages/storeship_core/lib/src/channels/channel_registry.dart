import 'channel_plugin.dart';
import 'plugins/honor_channel.dart';
import 'plugins/huawei_channel.dart';
import 'plugins/official_channel.dart';
import 'plugins/oppo_channel.dart';
import 'plugins/tencent_channel.dart';
import 'plugins/vivo_channel.dart';
import 'plugins/xiaomi_channel.dart';

/// Central registry of all available [ChannelPlugin]s.
class ChannelRegistry {
  ChannelRegistry({List<ChannelPlugin>? plugins})
      : _plugins = List<ChannelPlugin>.unmodifiable(
          plugins ?? defaultPlugins,
        );

  static const List<ChannelPlugin> defaultPlugins = <ChannelPlugin>[
    OfficialChannelPlugin(),
    HuaweiChannelPlugin(),
    XiaomiChannelPlugin(),
    HonorChannelPlugin(),
    OppoChannelPlugin(),
    VivoChannelPlugin(),
    TencentChannelPlugin(),
  ];

  final List<ChannelPlugin> _plugins;

  List<ChannelPlugin> get all => _plugins;

  ChannelPlugin? byId(String id) {
    for (final plugin in _plugins) {
      if (plugin.id == id) return plugin;
    }
    return null;
  }
}
