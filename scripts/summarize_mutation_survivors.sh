#!/usr/bin/env bash
# summarize_mutation_survivors.sh — echo the mutation xunit survivor rows (ZFC-017).
#
# A red mutation gate IS the survivor list the next kill-test needs. This helper
# reads the committed mutation-test xunit report(s) and prints the non-passing
# rows to the job log, so a red gate is self-serve with no local repro. It only
# reads/prints — it never changes the gate's exit status.
#
# Per mutation_test 1.8.1 (lib/src/reports/xunit_report.dart): an Undetected
# mutant emits <testcase><failure>, Timeout/NotCovered emit <error>, and a killed
# mutant has no child. The union of failure/error rows is exactly the set of
# non-killed mutants that make the gate red — reported as "non-killed" rather
# than "survivors" to keep undetected (true survivors) distinct from
# timeout/not-covered.
#
# Usage:
#   bash scripts/summarize_mutation_survivors.sh [glob]
#
# `glob` defaults to 'mutation-out/*.xunit.xml'. Distinguishes the empty-glob
# case (no report — e.g. a pre-sweep checkout/pub-get failure) from a genuine
# zero, so a red job never prints a misleading "0 non-killed".
set -euo pipefail

glob="${1:-mutation-out/*.xunit.xml}"

python3 - "$glob" <<'PY'
import glob as globmod
import sys
import xml.etree.ElementTree as ET

pattern = sys.argv[1]
files = globmod.glob(pattern)
if not files:
    print(f'MUTATION: no report found ({pattern})')
    sys.exit(0)

rows = []
for f in files:
    try:
        root = ET.parse(f).getroot()
    except Exception as e:
        print(f'(unparseable report {f}: {e})')
        continue
    for tc in root.iter('testcase'):
        if tc.find('failure') is not None or tc.find('error') is not None:
            rows.append(f"{tc.get('classname', '?')} :: {tc.get('name', '?')}")

if rows:
    print(f'MUTATION: {len(rows)} non-killed (undetected/timeout/not-covered):')
    for r in rows:
        print('  ' + r)
else:
    print('MUTATION: 0 non-killed (undetected/timeout/not-covered)')
PY