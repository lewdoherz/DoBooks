import 'package:audiosubs_reader/remote_library.dart';
import 'package:flutter_test/flutter_test.dart';

void main() {
  test(
    'A local address only applies to one paired HTTPS origin and identity',
    () {
      const server = RemoteServerConfig(
        id: 'paired',
        serverId: 'test-id',
        name: 'Test',
        baseUrl: 'https://example.test',
        token: 'local',
        allowHttp: false,
      );
      const route = {
        'origin': 'https://example.test',
        'serverId': 'test-id',
        'address': '192.0.2.1',
      };
      final config = server.toJson();
      final ip = RemoteLibrary.routeAddress(route, config);
      expect(ip, route['address']);
      for (final bad in [
        null,
        {...route, 'serverId': 'other'},
        {...route, 'origin': 'https://example.test:5432'},
        for (final value in [
          'localhost',
          '127.0.0.1',
          '0.0.0.0',
          '::1',
          'fe80::1',
          '::',
          'ff02::1',
        ])
          {...route, 'address': value},
      ]) {
        expect(RemoteLibrary.routeAddress(bad, config), isNull);
      }
      expect(
        RemoteLibrary.routeAddress(
          {...route, 'origin': 'http://example.test'},
          {...config, 'baseUrl': 'http://example.test'},
        ),
        isNull,
      );
      expect(
        RemoteServerConfig.fromJson({...config, 'connectIp': ip}).connectIp,
        isNull,
      );
      expect(
        RemoteServerConfig.fromJson(config, connectIp: ip).toJson(),
        config,
      );
    },
  );
}
