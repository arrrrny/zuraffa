/// The `zfa tdd gen` argument surface — extracted from `gen_command.dart`
/// so no single file exceeds 1500 LOC (issue #2250).
library;

import 'package:args/args.dart';

import '../models/behavior.dart';
import '../services/tdd_timeout.dart';
import '../services/widget_scaffold.dart';
import '../../../core/project/project_root.dart';
import 'gen_support.dart';
import 'gen_verdict_printer.dart';
import 'gen_batch.dart';

/// Register every flag/option `zfa tdd gen` accepts on [parser].
void registerGenArgs(ArgParser parser) {
  parser.addFlag(
    'json',
    help:
        'Emit a versioned verdict.v1 JSON envelope as the final stdout '
        'line (VISION §5, issue #964).',
    negatable: false,
  );
  parser.addFlag(
    'dry-run',
    abbr: 'n',
    help: 'Plan the test+subject pair without writing anything (FR-009).',
    defaultsTo: false,
    negatable: false,
  );
  parser.addOption(
    'kind',
    allowed: ['acceptance', 'unit', 'widget', 'contract'],
    help:
        'Override the subject kind taken from the test-list row (bug '
        '#830). `widget` emits a testWidgets pair: a view-builder subject '
        'stub plus a widget test that pumps the view inside an app shell '
        'and asserts the acceptance scenario. `contract` (issue #1007) '
        'emits the contract pair: a contract test scaffold that '
        'enumerates the contract\'s cases plus a contract seam subject. '
        'Unknown values are a usage error.',
  );
  parser.addOption(
    'widget-shell',
    allowed: ['zuraffaapp', 'materialapp'],
    help:
        'Widget kind only (issue #912 defect 2): the app shell the '
        'generated widget test pumps the view in. Defaults to zuraffaapp '
        '(zuraffa apps are zuraffa_ui apps); `.zfa.json` `tdd.widgetShell` '
        'sets the project default, this flag wins over it.',
  );
  parser.addFlag(
    'golden',
    help:
        'Widget kind only (bug #830): append a matchesGoldenFile baseline '
        'hook to the generated widget test. Baselines are committed per '
        'platform under test/tdd/goldens/ and refreshed with `flutter test '
        '--update-goldens`.',
    defaultsTo: false,
    negatable: false,
  );
  parser.addFlag(
    'adopt',
    help:
        'Recovery mode (bug #840): when files exist on disk unowned by the '
        'registry (post-crash, post-merge), verify their content matches '
        'the generated artifact shape (provenance header + behavior id), '
        'then register ownership and audit-log the adoption instead of '
        'refusing. Files that do not match the shape are never adopted; '
        'missing halves are generated.',
    defaultsTo: false,
    negatable: false,
  );
  parser.addFlag(
    'repair',
    help:
        'Recovery mode (issue #1495): when the registry RECORDS a file '
        'that is missing from disk (the opposite drift direction of '
        '--adopt), drop the stale record and regenerate. Surviving '
        'halves are kept only after the same generated-shape '
        'verification --adopt uses; the repair is audit-logged '
        '(action "repair"). Owned-and-missing has nothing to clobber, '
        'so regenerating is safe once explicitly requested.',
    defaultsTo: false,
    negatable: false,
  );
  parser.addFlag(
    'all',
    negatable: false,
    help:
        'Batch generation (spec 069 T002): generate EVERY pending row '
        'of the feature\'s test list — or every feature\'s rows when '
        '--feature is omitted — in ONE invocation (one process, one '
        'registry pass per feature). Pairs with `zfa tdd verify-red '
        '--all` to collapse the per-behavior test spawns of the '
        'batched lineage. A refusing row stops ITS FEATURE\'s rows '
        'honestly at that row (already-written pairs stay registered; a '
        're-run is idempotent) and the batch keeps driving the other '
        'features — a refusal in an unrelated feature never starves the '
        'pending pairs of the feature under repair (issue #1975). In '
        'an unscoped batch the refusing row names the scoping lever '
        '(`--feature <feature>`), never a destructive reset of a '
        'feature the caller may not be repairing (issue #1975).',
  );
  parser.addOption(
    'feature',
    help:
        'Feature name (e.g. 044-test-tdd-generation). When set, only '
        'specs/<feature>/tdd/test-list.md is scanned for the behavior id. '
        'When omitted, all feature dirs are scanned and the first match '
        'wins (with a preference for the cwd-matching feature).',
  );
  parser.addOption(
    'project',
    aliases: const ['project-root'],
    help:
        'Project root containing specs/, test/, and lib/. When omitted, the '
        'current working directory is used. Tests pass the temp fixture '
        'root here instead of mutating Directory.current.',
  );
  parser.addOption(
    'timeout',
    help:
        'Wall-clock budget for the whole gen flow, in MINUTES — fractions '
        'allowed (0.5 = 30 seconds, the default), the same unit and '
        'format as every other TDD command\'s --timeout (bug #742). On '
        'expiry the flow stops with outcome=timeout and a non-zero exit '
        'instead of hanging indefinitely (bug #744).',
    defaultsTo: '0.5',
  );
  parser.addOption(
    'i18n-expansion',
    help:
        'Comma-separated expansion locales for the widget lane\'s '
        'optional i18n tier (issue #965), e.g. "de" or "de,fr". The '
        'generated widget test gains one expansion testWidgets per '
        'locale re-asserting keyed surfaces under that locale. Overrides '
        'the .zfa.json `tdd.i18nExpansion` default.',
  );
}

