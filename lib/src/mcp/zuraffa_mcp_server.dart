// MCP Server for Zuraffa CLI — the codegen-side stdio JSON-RPC server
// (ZFA-016, #2164 moved it from `bin/` into `lib/` so app code can embed it).
//
// This server implements the Model Context Protocol to expose zfa CLI
// functionality as MCP tools, plus the runtime bridge tools:
//   * every registered `@ZorphyIntent` tool (via [McpIntentRegistry]),
//   * `mcp_store_inspect` (via [McpStoreInspector], only while one is
//     registered).
//
// App code imports this class through `package:zuraffa`, injects its own
// `McpIntentRegistry` / `McpStoreInspector` (constructor or the public
// getters/setters) and drives it with `run()` / `handleRequest`. The
// `bin/zuraffa_mcp_server.dart` entrypoint is a thin `main()` over this class.

import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:zuraffa/src/cli/plugin_loader.dart';
import 'package:zuraffa/src/config/zfa_config.dart';
import 'package:zuraffa/src/core/plugin_system/plugin_registry.dart';
import 'package:zuraffa/src/core/verdict_envelope.dart';
import 'package:zuraffa/src/mcp/mcp_intent_registry.dart'
    show McpIntentRegistry, McpIntentOutcome;
import 'package:zuraffa/src/mcp/mcp_store_inspector.dart'
    show McpStoreInspector;
import 'package:zuraffa/src/mcp/session_store.dart' show McpSessionStore;
import 'package:zuraffa/src/mcp/v2_tools.dart'
    show handleV2ToolCall, v2ToolDefinitions;
import 'package:zuraffa/src/utils/dart_toolchain_resolver.dart';

/// Version loaded lazily to avoid heavy imports at startup
String? _version;
Future<String> _getVersion() async {
  if (_version != null) return _version!;
  final versionFile = File('lib/src/version.dart');
  if (await versionFile.exists()) {
    final content = await versionFile.readAsString();
    final match = RegExp(
      "version\\s*=\\s*['\"]([^'\"]+)['\"]",
    ).firstMatch(content);
    _version = match?.group(1) ?? '0.0.0';
  } else {
    _version = '0.0.0';
  }
  return _version!;
}

/// Singleton pattern for shared resources
class SharedResources {
  static SharedResources? _instance;
  static bool _initializing = false;

  SharedResources._();

  static Future<SharedResources> get instance async {
    if (_instance != null) return _instance!;

    while (_initializing) {
      await Future.delayed(const Duration(milliseconds: 100));
    }

    if (_instance != null) return _instance!;

    _initializing = true;
    try {
      // Initialize shared resources (plugin registry is already a singleton)
      _instance = SharedResources._();
      return _instance!;
    } finally {
      _initializing = false;
    }
  }
}

class ZuraffaMcpServer {
  static const String fixedOutputDir = 'lib/src';
  static const String fixedEntityOutput = ZfaConfig.fixedEntityOutput;

  late final McpSessionStore _sessionStore;

  /// Registered `@ZorphyIntent` tools exposed over MCP (ZFA-016, #2164).
  ///
  /// App code registers its intents here; the server lists them in
  /// `tools/list` and dispatches them through [McpIntentRegistry.dispatch],
  /// which validates the payload via the intent's `fromWire` before the use
  /// case runs. Empty by default — nothing is auto-exposed (issue #2046).
  final McpIntentRegistry _intentRegistry;

  /// Live `ZfaStore` inspector (ZFA-016, #2164).
  ///
  /// The store is kept current by a `ZfaLinkBinding` over a wire link; the
  /// inspector renders its documents for the `mcp_store_inspect` tool. Null by
  /// default — the server holds no store until app code registers one, and
  /// while it is null the tool is neither advertised nor dispatched.
  ///
  /// Assign it (or pass one to the [ZuraffaMcpServer] constructor) to register
  /// a store: a non-null inspector advertises `mcp_store_inspect` on the next
  /// `tools/list`, and assigning `null` withdraws it.
  McpStoreInspector? storeInspector;

  /// Creates the server over an optional [intentRegistry] and
  /// [storeInspector].
  ///
  /// A null [intentRegistry] starts an empty registry (nothing is
  /// auto-exposed, issue #2046); register tools on [intentRegistry] before or
  /// after `run()`. A null [storeInspector] keeps the `mcp_store_inspect` tool
  /// unadvertised until one is assigned.
  ZuraffaMcpServer({McpIntentRegistry? intentRegistry, this.storeInspector})
    : _intentRegistry = intentRegistry ?? McpIntentRegistry() {
    _sessionStore = McpSessionStore(projectRoot: Directory.current.path);
  }

  /// The registry the server lists in `tools/list` and dispatches
  /// `tools/call` through.
  ///
  /// Exposed so an embedding host can register tools on the server it
  /// constructed (or pass its own registry through the constructor);
  /// `tools/list` picks the registrations up on the next request.
  McpIntentRegistry get intentRegistry => _intentRegistry;

  // Cache for resource listings to avoid repeated filesystem scans
  List<Map<String, dynamic>>? _resourcesCache;
  DateTime? _resourcesCacheTime;
  static const _cacheDuration = Duration(minutes: 10);

  // Maximum files to return to prevent large responses
  static const _maxFiles = 100;

  bool _pluginsInitialized = false;

  Future<void> _ensurePluginsInitialized() async {
    if (_pluginsInitialized) return;

    final registry = PluginRegistry.instance;
    // Only initialize if registry is empty (singleton)
    if (registry.plugins.isEmpty) {
      final loader = PluginLoader(
        outputDir: 'lib/src',
        dryRun: false,
        force: false,
        verbose: false,
        config: PluginConfig.load(), // Load from .zfa.json if available
      );

      final loadedRegistry = loader.buildRegistry();
      for (final plugin in loadedRegistry.plugins) {
        if (!registry.plugins.any((p) => p.id == plugin.id)) {
          registry.register(plugin);
        }
      }
    }
    _pluginsInitialized = true;
  }

  /// Main server loop that handles JSON-RPC messages
  Future<void> run() async {
    // Enable stdin line reading
    // These settings may fail in non-TTY contexts (like when stdin is piped)
    try {
      stdin.echoMode = false;
    } catch (_) {
      // Ignore errors in piped context
    }
    try {
      stdin.lineMode = true;
    } catch (_) {
      // Ignore errors in piped context
    }

    // Set up the stream first to ensure it's ready
    final stream = stdin
        .transform(utf8.decoder)
        .transform(const LineSplitter());

    // Keep the process alive indefinitely
    // Use a completer that never completes to prevent exit
    final keepAlive = Completer<void>();

    // Start processing messages IMMEDIATELY before any delays
    // This ensures we don't miss any early messages from Zed
    _processStream(stream).catchError((e) {
      stderr.writeln('Message processor error: $e');
      // Don't exit - keep the process alive
    });

    // Wait forever - this keeps the process alive even if stdin closes
    await keepAlive.future;
  }

  /// Process stdin messages from the provided stream
  Future<void> _processStream(Stream<String> stream) async {
    // Process messages sequentially using await for
    // This prevents concurrent writes to stdout
    try {
      await for (final line in stream) {
        if (line.isEmpty) continue;

        try {
          final request = jsonDecode(line) as Map<String, dynamic>;
          final response = await handleRequest(request);
          // Only send response if it's not a notification (notifications have id == null)
          if (response != null) {
            stdout.writeln(jsonEncode(response));
            await stdout.flush();
          }
        } catch (e, stackTrace) {
          stderr.writeln('Error processing request: $e\n$stackTrace');
          final errorResponse = {
            'jsonrpc': '2.0',
            'error': {
              'code': -32603,
              'message': 'Internal error: ${e.toString()}',
            },
            'id': null,
          };
          stdout.writeln(jsonEncode(errorResponse));
          await stdout.flush();
        }
      }
    } catch (e, st) {
      st.toString();

      stderr.writeln('Stream error: $e');
    }

    // Keep alive after stdin closes (shouldn't happen in normal MCP usage)
    stderr.writeln('Stdin closed, keeping process alive');
    final keepAlive = Completer<void>();
    await keepAlive.future;
  }

  /// Handle incoming JSON-RPC requests
  Future<Map<String, dynamic>?> handleRequest(
    Map<String, dynamic> request,
  ) async {
    final method = request['method'] as String?;
    final id = request['id'];

    switch (method) {
      case 'initialize':
        await _ensurePluginsInitialized();
        return await _initialize(id);
      case 'tools/list':
        await _ensurePluginsInitialized();
        return _listTools(id);
      case 'tools/call':
        await _ensurePluginsInitialized();
        return await _callTool(
          id,
          request['params'] as Map<String, dynamic>? ?? {},
        );
      case 'resources/list':
        return await _listResources(id);
      case 'resources/read':
        return await _readResource(
          id,
          request['params'] as Map<String, dynamic>? ?? {},
        );
      case 'shutdown':
        // Graceful shutdown
        return _success(id, {});
      case 'ping':
        return _success(id, {'pong': true});
      default:
        // Don't respond to unknown notifications (id == null)
        if (id == null) {
          return null;
        }
        return _error(id, -32601, 'Method not found: $method');
    }
  }

  /// Handle initialize request
  Future<Map<String, dynamic>> _initialize(dynamic id) async {
    final version = await _getVersion();
    return {
      'jsonrpc': '2.0',
      'result': {
        'protocolVersion': '2024-11-05',
        'capabilities': {
          'tools': {'listChanged': true},
          'resources': {'subscribe': true, 'listChanged': true},
        },
        'serverInfo': {'name': 'zfa-mcp-server', 'version': version},
      },
      'id': id,
    };
  }

  /// List available tools
  Map<String, dynamic> _listTools(dynamic id) {
    final tools = [
      _makeToolDefinition(),
      _schemaToolDefinition(),
      _validateToolDefinition(),
      _entityCreateToolDefinition(),
      _entityEnumToolDefinition(),
      _entityAddFieldToolDefinition(),
      _entityFromJsonToolDefinition(),
      _entityListToolDefinition(),
      _buildToolDefinition(),
      _configInitToolDefinition(),
      _configShowToolDefinition(),
      _configSetToolDefinition(),
      _graphqlToolDefinition(),
      _doctorToolDefinition(),
    ];

    // Add plugin tools dynamically
    for (final plugin in PluginRegistry.instance.plugins) {
      for (final capability in plugin.capabilities) {
        // Skip if capability name conflicts with existing tools (simple check)
        // Or we can namespace them: zuraffa_<plugin>_<capability>
        // Given user request: zfa <plugin> <command>
        // We use zuraffa_ prefix for consistency in MCP

        final toolName = 'zuraffa_${plugin.id}_${capability.name}';

        // Convert capability schema to tool schema
        final inputSchema = capability.inputSchema;

        tools.add({
          'name': toolName,
          'description': '${capability.description} (Plugin: ${plugin.name})',
          'inputSchema': inputSchema,
        });
      }
    }

    // Add v2.0 capability tools
    tools.addAll(v2ToolDefinitions());

    // Add registered @ZorphyIntent tools (ZFA-016, #2164).
    tools.addAll(_intentRegistry.toolDefinitions());

    // Add the live-store inspector tool (ZFA-016, #2164) — advertised ONLY
    // while a store inspector is registered: without one the tool would
    // answer a silent `{}`, indistinguishable from a live store with zero
    // documents, so it stays off the list until app code registers a store.
    if (storeInspector != null) tools.add(_storeInspectToolDefinition());

    return {
      'jsonrpc': '2.0',
      'result': {'tools': tools},
      'id': id,
    };
  }

  /// The live-store inspector tool definition (ZFA-016, #2164).
  Map<String, dynamic> _storeInspectToolDefinition() {
    return {
      'name': 'mcp_store_inspect',
      'description':
          'Returns a snapshot of the live ZfaStore documents, keyed by '
          'entity type, as kept current by the cross-process ZfaLink binding. '
          'Read-only.',
      'inputSchema': {'type': 'object', 'properties': {}},
    };
  }

  /// Canonical v5 generation tool definition
  Map<String, dynamic> _makeToolDefinition() {
    return {
      'name': 'zuraffa_make',
      'description':
          '''Generate Clean Architecture code for an ENTITY via the canonical v5 pipeline.

⚠️ IMPORTANT: The "name" parameter is the ENTITY NAME, not a UseCase name.

For example, if the entity is "Category", the name should be "Category" (not "GetCategory").
This will generate:
- GetCategoryUseCase (get single Category by ID)
- GetCategoryListUseCase (get all Categories)
- CreateCategoryUseCase (create a Category)
- UpdateCategoryUseCase (update a Category)
- DeleteCategoryUseCase (delete a Category)

USE THIS TOOL WHEN:
- Creating new features for existing entities
- Building CRUD operations for an entity
- Setting up MVVM architecture (View/Presenter/Controller)

COMMON PATTERNS:
- Full feature: name="Product", methods=["get","getList","create","update","delete"], vpc=true, state=true, data=true
- Domain only: name="Product", methods=["get","getList"]
- With caching: name="Product", methods=["get","getList"], data=true, cache=true

TIP: Use dry_run=true to preview generated files before writing.

All v5 generation uses the fixed lib/src and lib/src/domain layout.''',
      'inputSchema': {
        'type': 'object',
        'properties': {
          'name': {
            'type': 'string',
            'description':
                'ENTITY NAME in PascalCase (e.g., Category, Product, Order). This is NOT a UseCase name. UseCase names are auto-generated from this entity name.',
          },
          'methods': {
            'type': 'array',
            'items': {
              'type': 'string',
              'enum': [
                'get',
                'getList',
                'create',
                'update',
                'delete',
                'watch',
                'watchList',
              ],
            },
            'description':
                'CRUD methods to generate. Each method generates a UseCase: get=GetOne, getList=GetAll, create=Insert, update=Modify, delete=Remove, watch=StreamOne, watchList=StreamAll',
          },
          'preset': {
            'type': 'string',
            'description':
                'Optional v5 preset such as crud, feature, adaptive-feature, or read-only',
          },
          'vpc': {
            'type': 'boolean',
            'description':
                'Generate View + Presenter + Controller (presentation layer)',
          },
          'pc': {
            'type': 'boolean',
            'description':
                'Generate Presenter + Controller only (preserve custom View)',
          },
          'pcs': {
            'type': 'boolean',
            'description':
                'Generate Presenter, Controller, and State (preserve custom View)',
          },
          'state': {
            'type': 'boolean',
            'description':
                'Generate State class with loading flags (isGetting, isCreating, etc.). Recommended with vpc=true.',
          },
          'data': {
            'type': 'boolean',
            'description':
                'Generate data layer (DataRepository + DataSource, always includes remote datasource)',
          },
          'datasource': {
            'type': 'boolean',
            'description': 'Generate DataSource only',
          },
          'local': {
            'type': 'boolean',
            'description': 'Generate local data source (instead of remote)',
          },
          'init': {
            'type': 'boolean',
            'description':
                'Generate initialize method for repository and datasource',
          },
          'id_field': {
            'type': 'string',
            'description': 'ID field name (default: id)',
          },
          'id_field_type': {
            'type': 'string',
            'description':
                'ID field type - ONLY include if user explicitly specifies (default: String)',
          },
          'query_field': {
            'type': 'string',
            'description': 'Query field name for get/watch (default: id)',
          },
          'query_field_type': {
            'type': 'string',
            'description':
                'Query field type - ONLY include if user explicitly specifies (default: matches id_field_type)',
          },

          'gql': {
            'type': 'boolean',
            'description': 'Generate GraphQL query/mutation/subscription files',
          },
          'gql_type': {
            'type': 'string',
            'enum': ['query', 'mutation', 'subscription'],
            'description':
                'GraphQL operation type - auto-detected for entity methods (get/getList=query, create/update/delete=mutation, watch/watchList=subscription)',
          },
          'gql_returns': {
            'type': 'string',
            'description':
                'GraphQL return fields as comma-separated string (e.g., "id,name,price,category")',
          },
          'gql_input_type': {
            'type': 'string',
            'description': 'GraphQL input type name for mutation/subscription',
          },
          'gql_input_name': {
            'type': 'string',
            'description': 'GraphQL input variable name (default: input)',
          },
          'gql_name': {
            'type': 'string',
            'description':
                'Custom GraphQL operation name (default: auto-generated)',
          },
          'repo': {
            'type': 'string',
            'description':
                'Repository to inject (for custom UseCases) - enforces Single Responsibility Principle',
          },
          'service': {
            'type': 'string',
            'description':
                'Service to inject (alternative to repo for custom UseCases) - generates service interface',
          },
          'usecases': {
            'type': 'array',
            'items': {'type': 'string'},
            'description':
                'UseCases to compose (for orchestrator pattern) - comma-separated list',
          },
          'variants': {
            'type': 'array',
            'items': {'type': 'string'},
            'description':
                'Variants for polymorphic pattern (e.g., Barcode,Url,Text) - generates abstract + variants + factory',
          },
          'domain': {
            'type': 'string',
            'description':
                'Domain folder for custom UseCases (required for custom UseCases)',
          },
          'method': {
            'type': 'string',
            'description':
                'Dependency method name (default: auto-generated from UseCase name)',
          },
          'service_method': {
            'type': 'string',
            'description':
                'Service method name (default: auto-generated from UseCase name)',
          },
          'append': {
            'type': 'boolean',
            'description':
                'Append method to existing repository/datasource files without regenerating',
          },
          'params': {
            'type': 'string',
            'description':
                'Params type for custom UseCase - ONLY include if user explicitly specifies (default: NoParams)',
          },
          'returns': {
            'type': 'string',
            'description':
                'Return type for custom UseCase - ONLY include if user explicitly specifies (default: void)',
          },
          'type': {
            'type': 'string',
            'enum': ['usecase', 'stream', 'background', 'completable', 'sync'],
            'description': 'UseCase type for custom UseCases',
          },

          'dry_run': {
            'type': 'boolean',
            'description': 'Preview without writing files',
          },
          'force': {
            'type': 'boolean',
            'description': 'Overwrite existing files',
          },
          'verbose': {
            'type': 'boolean',
            'description': 'Enable verbose output',
          },
          'test': {
            'type': 'boolean',
            'description': 'Generate unit tests for generated UseCases',
          },
          'cache': {
            'type': 'boolean',
            'description':
                'Enable caching with dual datasources (remote + local)',
          },
          'cache_policy': {
            'type': 'string',
            'enum': ['daily', 'restart', 'ttl'],
            'description':
                'Cache policy: daily (default), restart (app session only), ttl (time-based)',
          },
          'cache_storage': {
            'type': 'string',
            'enum': ['hive', 'sqlite', 'shared_preferences'],
            'description': 'Local storage implementation hint for caching',
          },
          'mock': {
            'type': 'boolean',
            'description': 'Generate mock data files alongside other layers',
          },
          'mock_data_only': {
            'type': 'boolean',
            'description': 'Generate only mock data files (no other layers)',
          },
          'use_mock': {
            'type': 'boolean',
            'description':
                'Use mock datasource in DI registration (default: remote datasource)',
          },
          'di': {
            'type': 'boolean',
            'description': 'Generate dependency injection files using get_it',
          },
        },
        'required': ['name'],
      },
    };
  }

  /// Schema tool definition
  Map<String, dynamic> _schemaToolDefinition() {
    return {
      'name': 'zuraffa_schema',
      'description':
          'Get the JSON schema for ZFA configuration validation. Useful for AI agents to validate configs before generation.',
      'inputSchema': {'type': 'object', 'properties': {}},
    };
  }

  /// Validate tool definition
  Map<String, dynamic> _validateToolDefinition() {
    return {
      'name': 'zuraffa_validate',
      'description':
          'Validate a JSON configuration file against the ZFA schema',
      'inputSchema': {
        'type': 'object',
        'properties': {
          'config': {
            'type': 'object',
            'description': 'The configuration object to validate',
          },
        },
        'required': ['config'],
      },
    };
  }

  /// Handle tool calls
  Future<Map<String, dynamic>> _callTool(
    dynamic id,
    Map<String, dynamic> params,
  ) async {
    final toolName = params['name'] as String;
    final rawArgs = params['arguments'];
    final args = rawArgs == null
        ? <String, dynamic>{}
        : (rawArgs is Map<String, dynamic>
              ? rawArgs
              : Map<String, dynamic>.from(rawArgs as Map));

    try {
      String result;

      switch (toolName) {
        case 'zuraffa_make':
          result = await _runMakeCommand(args);
          break;
        case 'zuraffa_schema':
          result = await _runSchemaCommand();
          break;
        case 'zuraffa_validate':
          result = await _runValidateCommand(args);
          break;
        case 'zuraffa_entity_create':
          result = await _runEntityCreateCommand(args);
          break;
        case 'zuraffa_entity_enum':
          result = await _runEntityEnumCommand(args);
          break;
        case 'zuraffa_entity_add_field':
          result = await _runEntityAddFieldCommand(args);
          break;
        case 'zuraffa_entity_from_json':
          result = await _runEntityFromJsonCommand(args);
          break;
        case 'zuraffa_entity_list':
          result = await _runEntityListCommand(args);
          break;
        case 'zuraffa_config_init':
          result = await _runConfigCommand(['init', ...?_configArgs(args)]);
          break;
        case 'zuraffa_config_show':
          result = await _runConfigCommand(['show']);
          break;
        case 'zuraffa_config_set':
          result = await _runConfigCommand([
            'set',
            args['key'] as String,
            args['value'].toString(),
          ]);
          break;
        case 'zuraffa_graphql':
          result = await _runGraphqlCommand(args);
          break;
        case 'zuraffa_build':
          result = await _runBuildCommand();
          break;
        case 'zuraffa_doctor':
          result = await _runDoctorCommand(args);
          break;
        default:
          // Registered @ZorphyIntent tools (ZFA-016, #2164): decode the
          // payload through the intent's fromWire, then run its use case.
          if (_intentRegistry.isRegistered(toolName)) {
            final outcome = await _intentRegistry.dispatch(toolName, args);
            return _intentOutcomeResponse(id, outcome);
          }
          // Live ZfaStore inspector (ZFA-016, #2164). Unregistered store:
          // the unadvertised tool was called anyway — an honest isError, not
          // a silent `{}` a client could mistake for a live empty store.
          if (toolName == 'mcp_store_inspect') {
            final inspector = storeInspector;
            if (inspector == null) {
              return {
                'jsonrpc': '2.0',
                'result': {
                  'content': [
                    {
                      'type': 'text',
                      'text':
                          'No ZfaStore registered: register a '
                          'McpStoreInspector (storeInspector setter) to '
                          'inspect live store documents.',
                    },
                  ],
                  'isError': true,
                },
                'id': id,
              };
            }
            final snapshot = inspector.snapshot();
            return {
              'jsonrpc': '2.0',
              'result': {
                'content': [
                  {'type': 'text', 'text': jsonEncode(snapshot)},
                ],
                'structuredContent': snapshot,
              },
              'id': id,
            };
          }
          // Check if it's a plugin tool (zuraffa_ prefix but not a v2 capability)
          if (toolName.startsWith('zuraffa_')) {
            result = await _runPluginTool(toolName, args);
            break;
          }
          // Delegate to v2.0 tool handler for capability tools
          final v2Result = await handleV2ToolCall(
            toolName: toolName,
            args: args,
            projectRoot: Directory.current.path,
            sessionStore: _sessionStore,
          );
          if (v2Result != null) {
            return {'jsonrpc': '2.0', 'result': v2Result, 'id': id};
          }
          return _error(id, -32602, 'Unknown tool: $toolName');
      }

      return {
        'jsonrpc': '2.0',
        'result': {
          'content': [
            {'type': 'text', 'text': result},
          ],
          // SPEC 1105 (issue #1105): when the tool's output carries the
          // canonical verdict envelope, it crosses the wire as a
          // STRUCTURED object too — never just a text blob.
          if (VerdictEnvelope.tryParse(result) != null)
            'structuredContent': VerdictEnvelope.tryParse(result)!.toJson(),
        },
        'id': id,
      };
    } catch (e, stackTrace) {
      return {
        'jsonrpc': '2.0',
        'result': {
          'content': [
            {
              'type': 'text',
              'text':
                  'Error: ${e.toString()}\n\nStack trace:\n${stackTrace.toString()}',
            },
          ],
          'isError': true,
        },
        'id': id,
      };
    }
  }

  /// Fold a dispatched intent outcome into a `tools/call` response.
  ///
  /// A rejected payload or a failed use case becomes an `isError` tool result
  /// (the MCP client is untrusted — a malformed payload is a tool-level error,
  /// never an exception across the boundary); a success carries the encoded
  /// result value.
  Map<String, dynamic> _intentOutcomeResponse(
    dynamic id,
    McpIntentOutcome outcome,
  ) {
    if (!outcome.accepted) {
      final message = outcome.known
          ? (outcome.rejection ?? 'Invalid arguments')
          : 'Unknown tool';
      return {
        'jsonrpc': '2.0',
        'result': {
          'content': [
            {'type': 'text', 'text': message},
          ],
          'isError': true,
        },
        'id': id,
      };
    }
    final result = outcome.result!;
    return result.fold(
      (value) => {
        'jsonrpc': '2.0',
        'result': {
          'content': [
            {'type': 'text', 'text': _encodeIntentValue(value)},
          ],
        },
        'id': id,
      },
      (failure) => {
        'jsonrpc': '2.0',
        'result': {
          'content': [
            {'type': 'text', 'text': failure.toString()},
          ],
          'isError': true,
        },
        'id': id,
      },
    );
  }

  /// Encode a use case result value for the tool response text.
  String _encodeIntentValue(Object? value) {
    if (value is String) return value;
    try {
      return jsonEncode(value);
    } catch (_) {
      return value.toString();
    }
  }

  /// Run entity create command
  Future<String> _runEntityCreateCommand(Map<String, dynamic> args) async {
    final List<String> cliArgs = [
      'entity',
      'create',
      '--name=${args["name"]}',
      '--yes',
    ];

    if (args['json'] == true) cliArgs.add('--json');
    if (args['json'] == false) cliArgs.add('--no-json');
    if (args['sealed'] == true) cliArgs.add('--sealed');
    if (args['non_sealed'] == true) cliArgs.add('--non-sealed');
    if (args['copywith_fn'] == true) cliArgs.add('--copywith-fn');
    if (args['compare'] == true) cliArgs.add('--compare');
    if (args['compare'] == false) cliArgs.add('--no-compare');
    if (args['extends'] != null) cliArgs.add('--extends=${args["extends"]}');

    if (args['fields'] != null) {
      final fields = args['fields'] as List;
      for (final field in fields) {
        cliArgs.add('--field=$field');
      }
    }

    if (args['subtype'] != null) {
      final subtypes = args['subtype'] as List;
      for (final subtype in subtypes) {
        cliArgs.add('--subtype=$subtype');
      }
    }

    return await _runZuraffaProcess(cliArgs);
  }

  /// Run entity enum command
  Future<String> _runEntityEnumCommand(Map<String, dynamic> args) async {
    final List<String> cliArgs = ['entity', 'enum', '--name=${args["name"]}'];

    if (args['values'] != null) {
      final values = args['values'] as List;
      cliArgs.add('--value=${values.join(',')}');
    }

    return await _runZuraffaProcess(cliArgs);
  }

  /// Run entity add-field command
  Future<String> _runEntityAddFieldCommand(Map<String, dynamic> args) async {
    final List<String> cliArgs = [
      'entity',
      'add-field',
      '--name=${args["name"]}',
    ];

    if (args['fields'] != null) {
      final fields = args['fields'] as List;
      for (final field in fields) {
        cliArgs.add('--field=$field');
      }
    }

    return await _runZuraffaProcess(cliArgs);
  }

  /// Run entity from-json command
  Future<String> _runEntityFromJsonCommand(Map<String, dynamic> args) async {
    final List<String> cliArgs = [
      'entity',
      'from-json',
      args['file'] as String,
    ];

    if (args['name'] != null) cliArgs.add('--name=${args["name"]}');
    if (args['json'] == true) cliArgs.add('--json');
    if (args['json'] == false) cliArgs.add('--no-json');
    if (args['prefix_nested'] == true) cliArgs.add('--prefix-nested');
    if (args['prefix_nested'] == false) cliArgs.add('--no-prefix-nested');

    return await _runZuraffaProcess(cliArgs);
  }

  /// Run entity list command
  Future<String> _runEntityListCommand(Map<String, dynamic> args) async {
    final List<String> cliArgs = ['entity', 'list'];

    return await _runZuraffaProcess(cliArgs);
  }

  /// Entity Create tool definition
  Map<String, dynamic> _entityCreateToolDefinition() {
    return {
      'name': 'zuraffa_entity_create',
      'description':
          'Create a new Zorphy entity with fields under the fixed v5 path lib/src/domain/entities.',
      'inputSchema': {
        'type': 'object',
        'properties': {
          'name': {
            'type': 'string',
            'description': 'Entity name in PascalCase (e.g., User, Product)',
          },

          'fields': {
            'type': 'array',
            'items': {'type': 'string'},
            'description':
                'Fields in format "name:type" or "name:type?" for nullable',
          },
          'json': {
            'type': 'boolean',
            'description': 'Enable JSON serialization',
          },
          'sealed': {'type': 'boolean', 'description': 'Create sealed class'},
          'non_sealed': {
            'type': 'boolean',
            'description': 'Create non-sealed class',
          },
          'copywith_fn': {
            'type': 'boolean',
            'description': 'Function-based copyWith',
          },
          'compare': {'type': 'boolean', 'description': 'Enable compareTo'},
          'extends': {'type': 'string', 'description': 'Interface to extend'},
          'subtype': {
            'type': 'array',
            'items': {'type': 'string'},
            'description': 'Explicit subtypes',
          },
        },
        'required': ['name'],
      },
    };
  }

  /// Entity Enum tool definition
  Map<String, dynamic> _entityEnumToolDefinition() {
    return {
      'name': 'zuraffa_entity_enum',
      'description':
          'Create a new enum in the fixed entities/enums directory under lib/src/domain/entities',
      'inputSchema': {
        'type': 'object',
        'properties': {
          'name': {'type': 'string', 'description': 'Enum name in PascalCase'},
          'values': {
            'type': 'array',
            'items': {'type': 'string'},
            'description': 'Enum values',
          },
        },
        'required': ['name', 'values'],
      },
    };
  }

  /// Entity Add-Field tool definition
  Map<String, dynamic> _entityAddFieldToolDefinition() {
    return {
      'name': 'zuraffa_entity_add_field',
      'description':
          'Add field(s) to an existing Zorphy entity under lib/src/domain/entities',
      'inputSchema': {
        'type': 'object',
        'properties': {
          'name': {'type': 'string', 'description': 'Entity name'},
          'fields': {
            'type': 'array',
            'items': {'type': 'string'},
            'description': 'Fields to add in format "name:type"',
          },
        },
        'required': ['name', 'fields'],
      },
    };
  }

  /// Entity From-JSON tool definition
  Map<String, dynamic> _entityFromJsonToolDefinition() {
    return {
      'name': 'zuraffa_entity_from_json',
      'description':
          'Create Zorphy entity/ies from a JSON file under lib/src/domain/entities',
      'inputSchema': {
        'type': 'object',
        'properties': {
          'file': {'type': 'string', 'description': 'Path to JSON file'},
          'name': {'type': 'string', 'description': 'Entity name'},
          'json': {
            'type': 'boolean',
            'description': 'Enable JSON serialization',
          },
          'prefix_nested': {
            'type': 'boolean',
            'description': 'Prefix nested entities',
          },
        },
        'required': ['file'],
      },
    };
  }

  /// Entity List tool definition
  Map<String, dynamic> _entityListToolDefinition() {
    return {
      'name': 'zuraffa_entity_list',
      'description':
          'List all Zorphy entities and enums from lib/src/domain/entities',
      'inputSchema': {'type': 'object', 'properties': {}},
    };
  }

  /// Build tool definition
  Map<String, dynamic> _buildToolDefinition() {
    return {
      'name': 'zuraffa_build',
      'description': '''Run build_runner to generate code from annotations.

CALL THIS AFTER:
- Creating/modifying entities with zuraffa_entity_create
- When you see .g.dart files are missing
- After adding new Zorphy annotations

This runs "dart run build_runner build --delete-conflicting-outputs".
May take 30-60 seconds depending on project size.''',
      'inputSchema': {'type': 'object', 'properties': {}},
    };
  }

  /// Run build command
  Future<String> _runBuildCommand() async {
    return await _runZuraffaProcess(['build']);
  }

  /// Config Init tool definition
  Map<String, dynamic> _configInitToolDefinition() {
    return {
      'name': 'zuraffa_config_init',
      'description':
          'Initialize ZFA configuration file (.zfa.json) with default settings for entity generation, GraphQL, caching, and more.',
      'inputSchema': {
        'type': 'object',
        'properties': {
          'path': {
            'type': 'string',
            'description':
                'Project root directory (default: current directory)',
          },
        },
      },
    };
  }

  /// Config Show tool definition
  Map<String, dynamic> _configShowToolDefinition() {
    return {
      'name': 'zuraffa_config_show',
      'description': 'Show current ZFA configuration settings from .zfa.json',
      'inputSchema': {'type': 'object', 'properties': {}},
    };
  }

  List<String> _supportedConfigKeys() {
    final pluginKeys =
        ZfaConfig().pluginDefaults.keys
            .map(ZfaConfig.configKeyForPlugin)
            .toList()
          ..sort();

    return [
      'buildByDefault',
      'entityFirst',
      'filterByDefault',
      'formatByDefault',
      ...pluginKeys,
    ];
  }

  /// Config Set tool definition
  Map<String, dynamic> _configSetToolDefinition() {
    final supportedKeys = _supportedConfigKeys();
    return {
      'name': 'zuraffa_config_set',
      'description':
          'Update a supported ZFA configuration value in .zfa.json. Fixed v5 conventions such as lib/src/domain, lib/src/domain/entities, and Zorphy-only entities are not configurable here.',
      'inputSchema': {
        'type': 'object',
        'properties': {
          'key': {
            'type': 'string',
            'description': 'Configuration key to set',
            'enum': supportedKeys,
          },
          'value': {'description': 'Boolean value to set for the selected key'},
        },
        'required': ['key', 'value'],
      },
    };
  }

  /// GraphQL tool definition
  Map<String, dynamic> _graphqlToolDefinition() {
    return {
      'name': 'zuraffa_graphql',
      'description':
          'Introspect a GraphQL schema and generate Zorphy entities, enums, and UseCases using the fixed v5 lib/src layout.',
      'inputSchema': {
        'type': 'object',
        'properties': {
          'url': {
            'type': 'string',
            'description': 'GraphQL endpoint URL (required)',
          },
          'auth': {
            'type': 'string',
            'description': 'Bearer authentication token',
          },

          'methods': {
            'type': 'string',
            'description':
                'CRUD methods to generate, comma-separated (default: get,getList,create,update,delete)',
          },
          'entities': {
            'type': 'string',
            'description': 'Entities to generate, comma-separated',
          },
          'queries': {
            'type': 'string',
            'description':
                'Specific GraphQL queries to import as UseCases, comma-separated',
          },
          'mutations': {
            'type': 'string',
            'description':
                'Specific GraphQL mutations to import as UseCases, comma-separated',
          },
          'domain': {
            'type': 'string',
            'description':
                'Domain name for queries/mutations (required with --queries or --mutations)',
          },
          'repo': {
            'type': 'string',
            'description': 'Repository name to inject for UseCase generation',
          },
          'service': {
            'type': 'string',
            'description': 'Service name to inject (alternative to repo)',
          },
          'exclude': {
            'type': 'string',
            'description': 'Types to exclude, comma-separated',
          },
          'display': {
            'type': 'string',
            'description':
                'List available items from schema: entities, queries, mutations, all',
          },
          'data': {
            'type': 'boolean',
            'description': 'Generate Data layer (DataSource/DataRepository)',
          },

          'dry_run': {
            'type': 'boolean',
            'description': 'Preview without writing files',
          },
          'force': {
            'type': 'boolean',
            'description': 'Overwrite existing files',
          },
          'verbose': {
            'type': 'boolean',
            'description': 'Enable verbose output',
          },
        },
        'required': ['url'],
      },
    };
  }

  /// Helper to extract optional config args
  List<String>? _configArgs(Map<String, dynamic> args) {
    if (args['path'] != null) return [args['path'] as String];
    return null;
  }

  /// Run a config subcommand
  Future<String> _runConfigCommand(List<String> subArgs) async {
    return await _runZuraffaProcess(['config', ...subArgs]);
  }

  /// Run the graphql command
  Future<String> _runGraphqlCommand(Map<String, dynamic> args) async {
    final List<String> cliArgs = ['graphql', '--url=${args["url"]}'];

    if (args['auth'] != null) cliArgs.add('--auth=${args["auth"]}');
    if (args['methods'] != null) cliArgs.add('--methods=${args["methods"]}');
    if (args['entities'] != null) {
      cliArgs.add('--entities=${args["entities"]}');
    }
    if (args['queries'] != null) cliArgs.add('--queries=${args["queries"]}');
    if (args['mutations'] != null) {
      cliArgs.add('--mutations=${args["mutations"]}');
    }
    if (args['domain'] != null) cliArgs.add('--domain=${args["domain"]}');
    if (args['repo'] != null) cliArgs.add('--repo=${args["repo"]}');
    if (args['service'] != null) cliArgs.add('--service=${args["service"]}');
    if (args['exclude'] != null) cliArgs.add('--exclude=${args["exclude"]}');
    if (args['display'] != null) cliArgs.add('--display=${args["display"]}');
    if (args['data'] == true) cliArgs.add('--data');
    if (args['dry_run'] == true) cliArgs.add('--dry-run');
    if (args['force'] == true) cliArgs.add('--force');
    if (args['verbose'] == true) cliArgs.add('--verbose');

    return await _runZuraffaProcess(cliArgs);
  }

  /// Run the canonical v5 make command
  Future<String> _runMakeCommand(Map<String, dynamic> args) async {
    final List<String> cliArgs = ['make', args['name'] as String];

    // Entity-based options
    if (args['methods'] != null) {
      final methods = args['methods'] as List;
      if (methods.isNotEmpty) {
        cliArgs.add('--methods=${methods.join(',')}');
      }
    }
    if (args['preset'] != null) cliArgs.add('--preset=${args['preset']}');
    if (args['vpc'] == true) cliArgs.add('--with=vpc');
    if (args['state'] == true) cliArgs.add('--state');
    if (args['data'] == true) cliArgs.add('--with=data');
    if (args['datasource'] == true) cliArgs.add('--datasource');
    if (args['init'] == true) cliArgs.add('--init');
    if (args['id_field'] != null) {
      cliArgs.add('--id-field=${args['id_field']}');
    }
    if (args['id_field_type'] != null || args['id_type'] != null) {
      // Support both for backward compatibility
      cliArgs.add(
        '--id-field-type=${args['id_field_type'] ?? args['id_type']}',
      );
    }
    if (args['query_field'] != null) {
      cliArgs.add('--query-field=${args['query_field']}');
    }
    if (args['query_field_type'] != null) {
      cliArgs.add('--query-field-type=${args['query_field_type']}');
    }

    if (args['repo'] != null) cliArgs.add('--repo=${args['repo']}');
    if (args['service'] != null) cliArgs.add('--service=${args['service']}');
    if (args['usecases'] != null) {
      final usecases = args['usecases'] as List;
      if (usecases.isNotEmpty) {
        cliArgs.add('--usecases=${usecases.join(',')}');
      }
    }
    if (args['variants'] != null) {
      final variants = args['variants'] as List;
      if (variants.isNotEmpty) {
        cliArgs.add('--variants=${variants.join(',')}');
      }
    }
    if (args['domain'] != null) cliArgs.add('--domain=${args['domain']}');
    if (args['method'] != null) cliArgs.add('--method=${args['method']}');
    if (args['service_method'] != null) {
      cliArgs.add('--service-method=${args['service_method']}');
    }
    if (args['append'] == true) cliArgs.add('--append');
    if (args['params'] != null) cliArgs.add('--params=${args['params']}');
    if (args['returns'] != null) cliArgs.add('--returns=${args['returns']}');
    if (args['type'] != null) cliArgs.add('--type=${args['type']}');

    // Output options
    if (args['dry_run'] == true) cliArgs.add('--dry-run');
    if (args['force'] == true) cliArgs.add('--force');
    if (args['verbose'] == true) cliArgs.add('--verbose');
    if (args['test'] == true) cliArgs.add('--test');

    // Cache options
    if (args['cache'] == true) cliArgs.add('--cache');
    if (args['cache_policy'] != null) {
      cliArgs.add('--cache-policy=${args['cache_policy']}');
    }
    if (args['cache_storage'] != null) {
      cliArgs.add('--cache-storage=${args['cache_storage']}');
    }

    // Mock and DI options
    if (args['mock'] == true) cliArgs.add('--mock');
    if (args['mock_data_only'] == true) cliArgs.add('--mock-data-only');
    if (args['use_mock'] == true) cliArgs.add('--use-mock');
    if (args['di'] == true) cliArgs.add('--di');

    // Always use JSON format for parsing
    cliArgs.add('--format=json');

    return await _runZuraffaProcess(cliArgs);
  }

  /// Run the schema command
  Future<String> _runSchemaCommand() async {
    return await _runZuraffaProcess(['schema']);
  }

  /// Run the validate command
  Future<String> _runValidateCommand(Map<String, dynamic> args) async {
    // Write config to temp file
    final tempFile = File('.zfa_mcp_temp_config.json');
    try {
      await tempFile.writeAsString(jsonEncode(args['config']));

      final result = await _runZuraffaProcess(['validate', tempFile.path]);

      // Clean up
      try {
        await tempFile.delete();
      } catch (_) {
        // Ignore cleanup errors
      }

      return result;
    } catch (e, st) {
      // Clean up on error
      try {
        await tempFile.delete();
      } catch (_) {
        // Ignore cleanup errors
      }
      Error.throwWithStackTrace(e, st);
    }
  }

  /// Doctor tool definition
  Map<String, dynamic> _doctorToolDefinition() {
    return {
      'name': 'zuraffa_doctor',
      'description': '''Show information about installed tooling.

MODES:
- quick (default): Fast check - Dart/Flutter versions, zuraffa in pubspec
- full: Complete check - dependencies, zorphy CLI, dead code analysis

Use quick for fast diagnostics, full for troubleshooting.''',
      'inputSchema': {
        'type': 'object',
        'properties': {
          'mode': {
            'type': 'string',
            'enum': ['quick', 'full'],
            'description':
                'quick (default) - fast check, full - complete analysis',
          },
        },
      },
    };
  }

  /// Run doctor command
  Future<String> _runDoctorCommand(Map<String, dynamic> args) async {
    final mode = args['mode']?.toString() ?? 'quick';

    if (mode == 'quick') {
      return await _runQuickDoctor();
    } else {
      return await _runZuraffaProcess(['doctor']);
    }
  }

  /// Quick doctor - fast checks without subprocess
  Future<String> _runQuickDoctor() async {
    final output = <String>['Zuraffa Doctor (quick mode)', ''];

    // Check Dart version
    try {
      final result = await Process.run('dart', ['--version']);
      final dartVersion = result.stderr.toString().trim();
      if (dartVersion.isNotEmpty) {
        output.add('Dart: ✅ $dartVersion');
      }
    } catch (e, st) {
      st.toString();

      output.add('Dart: ❌ Not found');
    }

    // Check Flutter version
    try {
      final result = await Process.run('flutter', ['--version']);
      final flutterVersion = result.stderr.toString().split('\n').first.trim();
      if (flutterVersion.isNotEmpty) {
        output.add('Flutter: ✅ $flutterVersion');
      }
    } catch (e, st) {
      st.toString();

      output.add('Flutter: ❌ Not found');
    }

    // Check pubspec.yaml
    final pubspecFile = File('${Directory.current.path}/pubspec.yaml');
    if (!await pubspecFile.exists()) {
      output.add('');
      output.add('Project: ❌ No pubspec.yaml in current directory');
      output.add('   Make sure you are in a Flutter/Dart project root.');
      return '${output.join('\n')}\n';
    }

    output.add('');
    output.add('Project: ✅ pubspec.yaml found');

    // Check zuraffa dependency
    try {
      final pubspecContent = await pubspecFile.readAsString();
      final zuraffaMatch = RegExp(
        r'zuraffa:\s*(.+)',
      ).firstMatch(pubspecContent);
      if (zuraffaMatch != null) {
        output.add(
          '  zuraffa: ✅ ${zuraffaMatch.group(1)?.trim() ?? "installed"}',
        );
      } else {
        output.add('  zuraffa: ❌ Not in dependencies');
        output.add('     Run: dart pub add zuraffa');
      }

      // Check zorphy_annotation
      final zorphyMatch = RegExp(
        r'zorphy_annotation:\s*(.+)',
      ).firstMatch(pubspecContent);
      if (zorphyMatch != null) {
        output.add(
          '  zorphy_annotation: ✅ ${zorphyMatch.group(1)?.trim() ?? "installed"}',
        );
      } else {
        output.add(
          '  zorphy_annotation: ⚠️  Not found (optional for entities)',
        );
      }

      // Check build_runner
      if (pubspecContent.contains('build_runner:')) {
        output.add('  build_runner: ✅ installed');
      } else {
        output.add('  build_runner: ⚠️  Not found (optional for code gen)');
      }
    } catch (e, st) {
      st.toString();

      output.add('  Error reading pubspec: $e');
    }

    // Check for zfa CLI globally
    try {
      final result = await Process.run('which', ['zfa']);
      if (result.exitCode == 0) {
        output.add('');
        output.add('zfa CLI: ✅ Globally installed');
      } else {
        output.add('');
        output.add('zfa CLI: ℹ️  Not installed globally (optional)');
        output.add('     Install: dart pub global activate zuraffa');
      }
    } catch (e, st) {
      st.toString();

      output.add('');
      output.add('zfa CLI: ℹ️  Not installed globally (optional)');
    }

    // Check .zfa.json config
    final configFile = File('${Directory.current.path}/.zfa.json');
    if (await configFile.exists()) {
      output.add('');
      output.add('Config: ✅ .zfa.json found');
    } else {
      output.add('');
      output.add('Config: ℹ️  No .zfa.json (use zfa config init to create)');
    }

    output.add('');
    output.add('💡 Run zuraffa_doctor with mode=full for complete diagnostics');

    return '${output.join('\n')}\n';
  }

  /// Cached zfa CLI invocation (resolved once, reused)
  _ResolvedCli? _cachedCli;

  /// Cached dart executable path (used when dart is not in PATH)
  String? _cachedDartPath;
  bool _dartProbeDone = false;

  /// Toolchain resolver (spec 1509): PATH-first, environment-declared —
  /// no hardcoded SDK locations.
  final DartToolchainResolver _dartResolver = DartToolchainResolver();

  /// Execute zfa CLI process by spawning a subprocess
  /// This avoids importing the heavy zuraffa package which causes slow JIT startup
  Future<String> _runZuraffaProcess(List<String> args) async {
    try {
      // Resolve the CLI invocation once and cache it
      final cli = _cachedCli ??= await _resolveCli();

      final executableArgs = [...cli.prefixArgs, ...args];

      stderr.writeln(
        '[zfa-exec] Running: ${cli.executable} ${executableArgs.join(' ')}',
      );
      final stopwatch = Stopwatch()..start();

      final environment = Map<String, String>.from(Platform.environment)
        ..addAll(cli.extraEnvironment);

      final result = await Process.run(
        cli.executable,
        executableArgs,
        workingDirectory: Directory.current.path,
        environment: environment,
      );

      stopwatch.stop();
      stderr.writeln(
        '[zfa-exec] Completed in ${stopwatch.elapsedMilliseconds}ms (exit ${result.exitCode})',
      );

      final output = result.stdout.toString();
      final error = result.stderr.toString();

      if (result.exitCode != 0) {
        // Include both streams — CLIs often print the real error to stdout
        final details = [
          if (error.isNotEmpty) error,
          if (output.isNotEmpty) output,
        ].join('\n');
        return 'Error (exit ${result.exitCode}): $details';
      }

      return output.isNotEmpty ? output : 'Success';
    } catch (e, stack) {
      stderr.writeln('Process error: $e\n$stack');
      return 'Error: $e';
    }
  }

  /// Resolve how to invoke the zfa CLI.
  ///
  /// Preference order:
  /// 1. Compiled binary next to this MCP server (Zed extension scenario)
  /// 2. Compiled binary in the current directory
  /// 3. Compiled `zfa` binary in PATH
  /// 4. `zfa` in PATH (pub global activation script — slower JIT, but works)
  /// 5. `dart run zuraffa:zfa` when the current project depends on zuraffa
  /// 6. `dart pub global run zuraffa:zfa` when zuraffa is globally activated
  ///
  /// Throws a [StateError] when no working CLI can be found. It never falls
  /// back to echoing the would-be command — an honest error beats a tool
  /// that silently pretends to succeed.
  Future<_ResolvedCli> _resolveCli() async {
    final selfPath = Platform.resolvedExecutable;
    final selfDir = File(selfPath).parent.path;
    stderr.writeln('[zfa-resolve] MCP server at: $selfPath');
    stderr.writeln('[zfa-resolve] Looking for CLI in: $selfDir');

    // 1. Check for compiled binary next to this MCP server (Zed extension scenario)
    // Look for exact name first, then platform-specific names (zfa-macos-arm64, etc.)
    final candidates = ['zfa', 'zuraffa'];
    // Add platform-specific binary names from Zed extension downloads
    try {
      final entries = Directory(selfDir).listSync();
      for (final entry in entries) {
        final name = entry.uri.pathSegments.last;
        if (name.startsWith('zfa-') && entry is File) {
          candidates.add(name);
        }
      }
    } catch (_) {}

    for (final name in candidates) {
      final candidate = File('$selfDir/$name');
      if (await candidate.exists()) {
        // Don't use ourselves as the CLI
        try {
          if (candidate.resolveSymbolicLinksSync() != selfPath) {
            stderr.writeln(
              '[zfa-resolve] ✓ Found CLI binary: ${candidate.path}',
            );
            return _ResolvedCli(candidate.path);
          }
        } catch (_) {}
      }
    }

    // 2. Check for compiled binary in current directory
    final currentDir = Directory.current.path;
    for (final name in ['zfa', 'zuraffa']) {
      final localExe = File('$currentDir/$name');
      if (await localExe.exists()) {
        // Only use if it's a real binary, not a shell script
        if (await _isCompiledBinary(localExe.path)) {
          stderr.writeln(
            '[zfa-resolve] ✓ Found compiled binary: ${localExe.path}',
          );
          return _ResolvedCli(localExe.path);
        }
      }
    }

    // 3. Check for zfa in PATH
    final whichResult = await Process.run('which', ['zfa']);
    if (whichResult.exitCode == 0) {
      final zfaPath = whichResult.stdout.toString().trim();
      if (zfaPath.isNotEmpty) {
        if (await _isCompiledBinary(zfaPath)) {
          stderr.writeln('[zfa-resolve] ✓ Found compiled zfa in PATH');
          return _ResolvedCli(zfaPath);
        }
        // 4. Pub global activation script (JIT — slower, but correct).
        // The script shells out to `dart`, so make sure dart is reachable.
        final dartPath = await _findDartExecutable();
        if (dartPath != null) {
          stderr.writeln(
            '[zfa-resolve] ✓ Found zfa activation script in PATH (JIT)',
          );
          return _ResolvedCli(
            zfaPath,
            extraEnvironment: _pathWithDart(dartPath),
          );
        }
        stderr.writeln(
          '[zfa-resolve] ⚠ zfa script found in PATH but dart is unavailable',
        );
      }
    }

    // The remaining fallbacks require dart
    final dartPath = await _findDartExecutable();
    if (dartPath != null) {
      // 5. Current project depends on zuraffa — run the pinned version
      final pubspecFile = File('${Directory.current.path}/pubspec.yaml');
      if (await pubspecFile.exists()) {
        final pubspecContent = await pubspecFile.readAsString();
        if (pubspecContent.contains('zuraffa:')) {
          stderr.writeln(
            '[zfa-resolve] ✓ Using dart run zuraffa:zfa (project dependency)',
          );
          return _ResolvedCli(
            dartPath,
            prefixArgs: const ['run', 'zuraffa:zfa'],
          );
        }
      }

      // 6. Globally activated zuraffa — works from any directory
      try {
        final globalList = await Process.run(dartPath, [
          'pub',
          'global',
          'list',
        ]);
        if (globalList.exitCode == 0 &&
            globalList.stdout.toString().contains('zuraffa')) {
          stderr.writeln(
            '[zfa-resolve] ✓ Using dart pub global run zuraffa:zfa (JIT)',
          );
          return _ResolvedCli(
            dartPath,
            prefixArgs: const ['pub', 'global', 'run', 'zuraffa:zfa'],
          );
        }
      } catch (_) {}
    }

    // Never echo the command — report an actionable error instead.
    throw StateError(
      'zuraffa CLI (zfa) not found. Install it with '
      '`dart pub global activate zuraffa` (and ensure ~/.pub-cache/bin is in '
      'PATH), add zuraffa as a dev_dependency to this project, or place a '
      'compiled zfa binary next to the MCP server.',
    );
  }

  /// Locate the dart executable, even when it is not in PATH.
  ///
  /// Spec 1509-toolchain-path-portable: resolution is delegated to
  /// [DartToolchainResolver] (PATH-first, environment-declared —
  /// ZURAFFA_DART_BIN / ZURAFFA_TOOLCHAIN_HINTS / FLUTTER_ROOT) so the
  /// toolchain works in any environment, including ones without Flutter
  /// at a hardcoded location (issue #1509, exit 127). The single-probe
  /// cache contract is preserved.
  Future<String?> _findDartExecutable() async {
    if (_dartProbeDone) return _cachedDartPath;
    _dartProbeDone = true;

    final resolved = await _dartResolver.resolve();
    if (resolved != null) return _cachedDartPath = resolved;

    return null;
  }

  /// Environment overrides that put dart's directory on PATH, so pub global
  /// activation scripts (which invoke `dart`) work even when the MCP server
  /// itself was launched without dart in PATH.
  Map<String, String> _pathWithDart(String dartPath) {
    final dartDir = File(dartPath).parent.path;
    final currentPath = Platform.environment['PATH'] ?? '';
    if (currentPath.split(':').contains(dartDir)) return const {};
    return {'PATH': '$dartDir:$currentPath'};
  }

  /// Check if a file is a compiled binary (not a shell script)
  Future<bool> _isCompiledBinary(String path) async {
    try {
      final file = File(path);
      final bytes = await file.openRead(0, 4).first;
      // Shell scripts start with '#!' (0x23 0x21)
      if (bytes.length >= 2 && bytes[0] == 0x23 && bytes[1] == 0x21) {
        return false;
      }
      return true;
    } catch (_) {
      return false;
    }
  }

  /// Create a success response
  Map<String, dynamic> _success(dynamic id, Map<String, dynamic> result) {
    return {'jsonrpc': '2.0', 'result': result, 'id': id};
  }

  /// Create an error response
  Map<String, dynamic> _error(dynamic id, int code, String message) {
    return {
      'jsonrpc': '2.0',
      'error': {'code': code, 'message': message},
      'id': id,
    };
  }

  /// List available resources (generated files)
  Future<Map<String, dynamic>> _listResources(dynamic id) async {
    try {
      // Return cached results if available and fresh
      if (_resourcesCache != null &&
          _resourcesCacheTime != null &&
          DateTime.now().difference(_resourcesCacheTime!) < _cacheDuration) {
        return {
          'jsonrpc': '2.0',
          'result': {'resources': _resourcesCache!.take(_maxFiles).toList()},
          'id': id,
        };
      }

      final collected = <Map<String, dynamic>>[];
      final listingFuture = _doResourceListing(collected);

      // Use a longer timeout for IDE restart scenarios, but return partial results
      final cached = await listingFuture.timeout(
        const Duration(seconds: 30),
        onTimeout: () {
          // Return whatever we've collected so far (partial results)
          stderr.writeln(
            'Resource listing timeout, returning ${collected.length} partial results',
          );
          return collected.take(_maxFiles).toList();
        },
      );

      _resourcesCache = cached;
      _resourcesCacheTime = DateTime.now();

      return {
        'jsonrpc': '2.0',
        'result': {'resources': _resourcesCache},
        'id': id,
      };
    } catch (e, st) {
      st.toString();

      stderr.writeln('Error listing resources: $e');
      return _error(id, -32603, 'Failed to list resources: ${e.toString()}');
    }
  }

  /// Read a resource's contents
  Future<Map<String, dynamic>> _readResource(
    dynamic id,
    Map<String, dynamic> params,
  ) async {
    final uri = params['uri'] as String?;

    if (uri == null) {
      return _error(id, -32602, 'Missing uri parameter');
    }

    try {
      final file = File(uri.replaceFirst('file://', ''));
      if (!await file.exists()) {
        return _error(id, -32602, 'Resource not found: $uri');
      }

      final contents = await file.readAsString();

      return {
        'jsonrpc': '2.0',
        'result': {
          'contents': [
            {'uri': uri, 'mimeType': 'text/dart', 'text': contents},
          ],
        },
        'id': id,
      };
    } catch (e, st) {
      st.toString();

      return _error(id, -32603, 'Error reading resource: ${e.toString()}');
    }
  }

  /// Scan a directory and add found Dart files to resources
  Future<void> _scanDirectory(
    String dirPath,
    List<Map<String, dynamic>> resources, {
    String prefix = '',
  }) async {
    try {
      final dir = Directory(dirPath);
      if (!await dir.exists()) return;

      // List with timeout - wrap in try-catch to skip slow directories
      try {
        final entities = await dir.list().toList().timeout(
          const Duration(milliseconds: 300),
          onTimeout: () => [],
        );

        for (final entity in entities) {
          try {
            if (entity is File && entity.path.endsWith('.dart')) {
              final relativePath = entity.path.replaceFirst('$dirPath/', '');
              final name = relativePath
                  .replaceAll('/', '.')
                  .replaceAll('.dart', '');

              resources.add({
                'uri': 'file://${entity.path}',
                'name': name,
                'description': '$prefix$relativePath',
                'mimeType': 'text/dart',
              });
            }
          } catch (_) {
            // Skip problematic files silently
          }
        }
      } catch (_) {
        // Skip slow or problematic directories silently
      }
    } catch (_) {
      // Skip problematic directories silently
    }
  }

  /// Perform actual resource listing with timeouts
  Future<List<Map<String, dynamic>>> _doResourceListing(
    List<Map<String, dynamic>> collected,
  ) async {
    // Scan common ZFA directories for Dart files (single level only)
    final directories = [
      'lib/src/domain/repositories',
      'lib/src/domain/usecases',
      'lib/src/data/datasources',
      'lib/src/data/repositories',
      'lib/src/presentation',
    ];

    // Scan directories sequentially to reduce overhead
    for (final dirPath in directories) {
      await _scanDirectory(dirPath, collected);
      if (collected.length >= _maxFiles) break;
    }

    // Scan entities directory if we haven't hit the limit
    if (collected.length < _maxFiles) {
      await _scanDirectory(
        'lib/src/domain/entities',
        collected,
        prefix: 'entity/',
      );
    }

    return collected.take(_maxFiles).toList();
  }

  Future<String> _runPluginTool(
    String toolName,
    Map<String, dynamic> args,
  ) async {
    for (final plugin in PluginRegistry.instance.plugins) {
      for (final capability in plugin.capabilities) {
        if ('zuraffa_${plugin.id}_${capability.name}' == toolName) {
          final result = await capability.execute(args);
          if (!result.success) {
            throw Exception(result.message ?? 'Plugin execution failed');
          }
          final buffer = <String>[];
          if (result.message != null) buffer.add(result.message!);
          if (result.files.isNotEmpty) {
            buffer.add('Modified files:');
            for (final file in result.files) {
              buffer.add('- $file');
            }
          }
          if (result.data != null) {
            buffer.add('Data: ${jsonEncode(result.data)}');
          }
          // SPEC 1105 (issue #1105): every zuraffa_<plugin>_<capability>
          // tool call closes with the canonical verdict envelope as the
          // LAST line — the tool-call boundary lifts it into
          // structuredContent (the CLI envelope convention).
          buffer.add(
            VerdictEnvelope(
              command: 'zfa ${plugin.id} ${capability.name}',
              verdict: result.success ? VerdictKind.pass : VerdictKind.fail,
              exitClass: result.success ? 0 : 1,
              subject: VerdictSubject(
                kind: plugin.id,
                id: args['name']?.toString(),
              ),
              details: {
                if (result.message != null) 'message': result.message!,
                if (result.files.isNotEmpty) 'files': result.files,
                if (result.warnings.isNotEmpty) 'warnings': result.warnings,
              },
            ).toJsonLine(),
          );
          return '${buffer.join('\n')}\n';
        }
      }
    }
    throw Exception('Tool not found in plugins: $toolName');
  }
}

/// A resolved zfa CLI invocation: the executable to spawn, any arguments
/// that must precede the CLI args (e.g. `pub global run zuraffa:zfa`), and
/// environment overrides needed for the child process.
class _ResolvedCli {
  final String executable;
  final List<String> prefixArgs;
  final Map<String, String> extraEnvironment;

  const _ResolvedCli(
    this.executable, {
    this.prefixArgs = const [],
    this.extraEnvironment = const {},
  });
}
