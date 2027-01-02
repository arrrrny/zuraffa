
# Changelog

## Unreleased — deprecation window for the `zuraffa_flutter_testing` import path

The E2E testing drivers moved to the dev-only `zuraffa_flutter_testing`
companion package (issues #2079 / #2521). During the deprecation window the
legacy import path keeps working:

- Old path: `package:zuraffa_flutter/zuraffa_flutter_testing.dart`
- Companion path: `package:zuraffa_flutter_testing/zuraffa_flutter_testing.dart`

`lib/zuraffa_flutter_testing.dart` is a thin re-export of the companion, so
existing #2001 consumers keep compiling.

Consumers add the companion to their dev dependencies:

```yaml
dev_dependencies:
  zuraffa_flutter_testing: <companion version>
```

The legacy barrel is removed in a later major, after the window has been
announced and consumers have migrated (issue #2530).
