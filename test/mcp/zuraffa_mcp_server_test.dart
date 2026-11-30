// Spec 2164 (ZFA-016) — ZuraffaMcpServer injection and tool-advertisement tests.
library;

import 'package:test/test.dart';
import 'package:zuraffa/src/mcp/mcp_store_inspector.dart';
import 'package:zuraffa/src/mcp/zuraffa_mcp_server.dart';
import 'package:zuraffa_core/src/core/store/index.dart';

void main() {
  group('ZuraffaMcpServer injection seam & tool advertisement', () {
    test(
      'does not advertise mcp_store_inspect when storeInspector is null',
      () async {
        final server = ZuraffaMcpServer();
        final response = await server.handleRequest({
          'jsonrpc': '2.0',
          'method': 'tools/list',
          'id': 1,
        });

        final result = response!['result'] as Map<String, dynamic>;
        final tools = result['tools'] as List;
        final names = tools.map((t) => (t as Map)['name']).toList();
        expect(names, isNot(contains('mcp_store_inspect')));
      },
    );

    test(
      'advertises mcp_store_inspect when storeInspector is registered',
      () async {
        final registry = ZfaTypeRegistry();
        final store = ZfaStore(registry: registry);
        final inspector = McpStoreInspector(store: store, registry: registry);

        final server = ZuraffaMcpServer(storeInspector: inspector);
        final response = await server.handleRequest({
          'jsonrpc': '2.0',
          'method': 'tools/list',
          'id': 1,
        });

        final result = response!['result'] as Map<String, dynamic>;
        final tools = result['tools'] as List;
        final names = tools.map((t) => (t as Map)['name']).toList();
        expect(names, contains('mcp_store_inspect'));
      },
    );

    test(
      'answers isError when mcp_store_inspect is called with no store registered',
      () async {
        final server = ZuraffaMcpServer();
        final response = await server.handleRequest({
          'jsonrpc': '2.0',
          'method': 'tools/call',
          'params': {'name': 'mcp_store_inspect', 'arguments': {}},
          'id': 1,
        });

        final result = response!['result'] as Map<String, dynamic>;
        expect(result['isError'], isTrue);
        final content =
            (result['content'] as List).single as Map<String, dynamic>;
        expect(content['text'], contains('No ZfaStore registered'));
      },
    );
  });
}
