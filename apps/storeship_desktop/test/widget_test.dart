import 'package:flutter_test/flutter_test.dart';
import 'package:storeship_core/storeship_core.dart';

void main() {
  test('ChannelRegistry exposes 6+1 default channels', () {
    final registry = ChannelRegistry();
    expect(registry.all.length, 7);
    expect(registry.byId('official')?.requiresMarketUpload, isFalse);
    expect(registry.byId('huawei')?.requiresMarketUpload, isTrue);
  });
}
