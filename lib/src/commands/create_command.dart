import 'dart:io';

import 'package:args/args.dart';

import 'package:zuraffa_core/zuraffa_core.dart';
import '../utils/file_utils.dart';
import '../utils/string_utils.dart';
import '../utils/logger.dart';
import '../utils/project_flavor.dart';

import '../core/project/project_root.dart';

/// Flutter import emitted into *generated* files.
///
/// Kept as a string constant (never a real import) so this pure-Dart core
/// command file has no `package:flutter/` dependency. See issue #495.
///
/// Flutter 3.47 deprecates `package:flutter/material.dart` in favour of
/// `package:material_ui/material_ui.dart`. Views generated through
/// `createPage` must emit the same import as the view plugin
/// (`view_plugin.dart`) and the regression baselines, which this PR already
/// migrated. See review finding on `issue_512_pure_dart_flutter_import_guard_test.dart`.
const String _flutterMaterialImport =
    "import 'package:material_ui/material_ui.dart';";

class CreateCommand {
  Future<void> execute(List<String> args) async {
    final createParser = _buildArgParser();
    final mainParser = _buildMainParser(createParser);

    try {
      final results = mainParser.parse(args);

      if (results['help']) {
        if (results.command != null && results.command!.name == 'create') {
          _printCreateHelp(createParser);
          exit(0);
        } else {
          _printHelp(mainParser);
          exit(0);
        }
      }

      if (results.command != null) {
        if (results.command!.name == 'create' &&
            results.command!['page'] != null) {
          await _createPage(results.command!['page']);
          exit(0);
        } else if (results.command!.arguments.isEmpty) {
          await _createDefaultArchitectureFolders();
          exit(0);
        } else {
          CliLogger.error('Missing or invalid arguments.');
          _printHelp(mainParser);
          exit(2);
        }
      } else {
        CliLogger.error('Missing or invalid arguments.');
        _printHelp(mainParser);
        exit(2);
      }
    } catch (e, st) {
      st.toString();

      if (e is FormatException) {
        CliLogger.error('Invalid command format: ${e.message}');
      } else if (e is FileSystemException) {
        CliLogger.error('File system error: ${e.message}');
      } else if (e is ArgumentError) {
        CliLogger.error('Invalid argument: ${e.message}');
      } else {
        CliLogger.error('Unexpected error: ${e.toString()}');
      }
      _printHelp(mainParser);
      exit(2);
    }
  }

  ArgParser _buildMainParser(ArgParser createParser) {
    final parser = ArgParser();
    parser.addCommand('create', createParser);
    parser.addFlag(
      'help',
      abbr: 'h',
      help: 'Show this message and exit.',
      negatable: false,
    );
    return parser;
  }

  ArgParser _buildArgParser() {
    final create = ArgParser();
    create.addOption('page', abbr: 'p', help: 'Creates page with given value.');
    create.addFlag(
      'help',
      abbr: 'h',
      help: 'Show this message and exit.',
      negatable: false,
    );
    return create;
  }

  Future<void> _createDefaultArchitectureFolders() async {
    CliLogger.info('Creating Architecture Folders...');
    var dir = '${ProjectRoot.safeCurrentPath()}/lib/src/';

    try {
      await Future.wait([
        Directory('${dir}app/pages').create(recursive: true),
        Directory('${dir}app/widgets').create(recursive: true),
        Directory('${dir}app/utils').create(recursive: true),
        File('${dir}app/navigator.dart').create(recursive: true),
        Directory('${dir}data/repositories').create(recursive: true),
        Directory('${dir}data/helpers').create(recursive: true),
        File('${dir}data/constants.dart').create(recursive: true),
        Directory('${dir}device/repositories').create(recursive: true),
        Directory('${dir}device/utils').create(recursive: true),
        Directory('${dir}domain/entities').create(recursive: true),
        Directory('${dir}domain/usecases').create(recursive: true),
        Directory('${dir}domain/repositories').create(recursive: true),
      ]);

      CliLogger.success('Architecture folders created successfully!');
    } catch (e, st) {
      CliLogger.error('Failed to create architecture folders: $e');
      Error.throwWithStackTrace(e, st);
    }
  }

  /// Testable entry point for `zfa create --page <name>`.
  ///
  /// [root] overrides the project root used for both flavor detection and file
  /// output (defaults to the current project). Exposed so regression tests can
  /// drive the page flow against an explicit sandbox.
  Future<void> createPage(String name, {String? root}) =>
      _createPage(name, root: root);

  Future<void> _createPage(String name, {String? root}) async {
    final projectRoot = root ?? ProjectRoot.safeCurrentPath();

    if (!_isValidPageName(name)) {
      CliLogger.error(
        'Invalid page name "$name". Use snake_case format (e.g., "user_profile")',
      );
      exit(1);
    }

    if (await _pageExists(name, root: projectRoot)) {
      CliLogger.error('Page "$name" already exists.');
      exit(1);
    }

    // #512: a generated page is a Flutter page (CleanView / Controller /
    // Presenter all extend zuraffa_flutter base classes). In a pure-Dart
    // target package (pubspec.yaml without a `flutter:` dependency) emitting
    // these files violates Constitution VII (Engine Purity) and breaks
    // `dart analyze`. Skip with a clear warning. (No pubspec found => unknown
    // flavor => preserve historical Flutter generation.)
    final flavor = await detectProjectFlavor(projectRoot, FileSystem.create());
    if (flavor == ProjectFlavor.pureDart) {
      print(
        '⚠️ Skipping page creation: target project is a pure-Dart package '
        '(no `flutter:` in pubspec.yaml). Generated pages are Flutter widgets '
        'that depend on zuraffa_flutter (Constitution VII: Engine Purity). '
        'Run `zfa create --page <name>` inside a Flutter project.',
      );
      return;
    }

    CliLogger.info('Creating page: $name');
    final dir = '$projectRoot/lib/src/app/pages/$name/$name';

    try {
      await Future.wait([
        _createFile('${dir}_presenter.dart', _presenterContent(name)),
        _createFile('${dir}_controller.dart', _controllerContent(name)),
        _createFile('${dir}_view.dart', _viewContent(name)),
      ]);

      CliLogger.success('Page "$name" created successfully!');
    } catch (e, st) {
      CliLogger.error('Error creating page: $e');
      Error.throwWithStackTrace(e, st);
    }
  }

  String _viewContent(String name) {
    var pascalCaseName = StringUtils.convertToPascalCase(name);

    return '''
$_flutterMaterialImport
import 'package:zuraffa/zuraffa.dart';

import '${name}_controller.dart';

class ${pascalCaseName}View extends CleanView {
  const ${pascalCaseName}View({super.key});

  @override
  State<StatefulWidget> createState() {
    return _${pascalCaseName}ViewState(
      ${pascalCaseName}Controller(),
    );
  }
}

class _${pascalCaseName}ViewState extends CleanViewState<${pascalCaseName}View, ${pascalCaseName}Controller, void> {
  _${pascalCaseName}ViewState(${pascalCaseName}Controller controller) : super(controller);

  @override
  Widget get view {
    return const Placeholder();
  }
}
  ''';
  }

  String _controllerContent(String name) {
    var pascalCaseName = StringUtils.convertToPascalCase(name);
    return '''
import 'package:zuraffa/zuraffa.dart';

import '${name}_presenter.dart';

class ${pascalCaseName}Controller extends Controller {
  final ${pascalCaseName}Presenter _presenter;

  ${pascalCaseName}Controller() : _presenter = ${pascalCaseName}Presenter();

  @override
  void initListeners() {
    // TODO: Implement initListeners
  }
}
  ''';
  }

  String _presenterContent(String name) {
    var pascalCaseName = StringUtils.convertToPascalCase(name);
    return '''
import 'package:zuraffa/zuraffa.dart' as clean;

class ${pascalCaseName}Presenter extends clean.Presenter {
  @override
  void dispose() {
    // TODO: Implement dispose
  }
}
  ''';
  }

  Future<void> _createFile(String path, String content) async {
    await FileUtils.writeFile(path, content, 'create_command', force: true);
    final fileName = path.split('/').last;
    CliLogger.info('Created $fileName');
  }

  bool _isValidPageName(String name) {
    return RegExp(r'^[a-z][a-z0-9_]*[a-z0-9]$').hasMatch(name);
  }

  Future<bool> _pageExists(String name, {String? root}) {
    final base = root ?? ProjectRoot.safeCurrentPath();
    final dir = Directory('$base/lib/src/app/pages/$name');
    return dir.exists();
  }

  void _printHelp(ArgParser parser) {
    print('''
🚀 Zuraffa CLI

A command-line tool for generating Clean Architecture components in Flutter projects.

USAGE:
  ${parser.usage}

COMMANDS:
  generate    Generate architecture components (pages, entities, use cases)
  create      Create architecture folders and files

EXAMPLES:
  zfa create --page user_profile
  zfa create

For more information about a specific command, run:
  zfa <command> --help
''');
  }

  void _printCreateHelp(ArgParser parser) {
    print('''
🚀 Zuraffa CLI - Create Command

Creates architecture related folders and files.

USAGE:
  ${parser.usage}

OPTIONS:
  -p, --page <name>    Creates a page with the given name (snake_case format)

EXAMPLES:
  zfa create --page user_profile
  zfa create --page product_detail
  zfa create
''');
  }
}
