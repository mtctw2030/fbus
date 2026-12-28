import 'package:fbus/main.dart';
import 'package:flutter_test/flutter_test.dart';

void main() {
  test('RouteEta etaText formatting', () {
    const soon = RouteEta(routeName: '700', estimateTime: 30);
    expect(soon.etaText, '即將進站');

    const mins = RouteEta(routeName: '700', estimateTime: 185);
    expect(mins.etaText, '約 3 分鐘');

    const over = RouteEta(routeName: '700', stopStatus: 3);
    expect(over.etaText, '末班車已過');
  });
}
