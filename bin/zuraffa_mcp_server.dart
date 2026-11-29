// Thin entrypoint over the codegen-side MCP server class (ZFA-016, #2164
// moved the class into `lib/src/mcp/zuraffa_mcp_server.dart` so app code can
// import it through `package:zuraffa` and register its own intents and store
// inspector).
//
// Run with: dart run zuraffa:zuraffa_mcp_server
import 'dart:async';
import 'dart:io';

import 'package:zuraffa/src/mcp/file_watcher.dart' show McpFileWatcher;
import 'package:zuraffa/src/mcp/session_store.dart' show McpSessionStore;
import 'package:zuraffa/src/mcp/v2_tools.dart' show startWebSocketServer;
import 'package:zuraffa/src/mcp/zuraffa_mcp_server.dart'
    show SharedResources, ZuraffaMcpServer;

void main(List<String> args) async {
  // Initialize shared resources (singleton pattern)
  await SharedResources.instance;

  // Check for --ws flag to start in WebSocket mode
  final wsIndex = args.indexOf('--ws');
  if (wsIndex != -1) {
    final portIndex = args.indexOf('--ws-port');
    final port = portIndex != -1 && portIndex + 1 < args.length
        ? int.tryParse(args[portIndex + 1]) ?? 8371
        : 8371;
    final tokenIndex = args.indexOf('--ws-token');
    final authToken = tokenIndex != -1 && tokenIndex + 1 < args.length
        ? args[tokenIndex + 1]
        : null;

    final sessionStore = McpSessionStore(projectRoot: Directory.current.path);
    final fileWatcher = McpFileWatcher(projectRoot: Directory.current.path);

    stderr.writeln('[mcp] Starting WebSocket server on port $port');
    await startWebSocketServer(
      port: port,
      projectRoot: Directory.current.path,
      authToken: authToken,
      sessionStore: sessionStore,
      fileWatcher: fileWatcher,
    );
    // Keep alive
    final completer = Completer<void>();
    await completer.future;
    return;
  }

  final server = ZuraffaMcpServer();
  await server.run();
}
