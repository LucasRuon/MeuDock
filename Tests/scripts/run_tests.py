#!/usr/bin/env python3
"""Builds the tests and runs the test bundle once: it holds both Swift Testing and XCTest.

Fails when a test fails or when tests went missing: there were 97 Swift Testing tests and
24 XCTest tests when English became the source language. Extra arguments go to `swift build`.
"""
import glob, os, re, subprocess, sys

os.chdir(os.path.join(os.path.dirname(os.path.abspath(__file__)), "..", ".."))
build = ["swift", "build", "--build-tests", *sys.argv[1:]]
if subprocess.run(build).returncode:
    sys.exit("FAILED: the tests do not build")
folder = subprocess.run([*build, "--show-bin-path"], check=True, capture_output=True, text=True).stdout.strip()
bundles = glob.glob(os.path.join(folder, "*.xctest"))
if len(bundles) != 1:
    sys.exit(f"FAILED: expected one test bundle in {folder}, found {bundles}")
xctest = subprocess.run(["xcrun", "--find", "xctest"], check=True, capture_output=True, text=True).stdout.strip()
run = subprocess.run([xctest, bundles[0]], stdout=subprocess.PIPE, stderr=subprocess.STDOUT, text=True, errors="replace")
print(run.stdout)

failed = run.returncode != 0
# Only the summaries of a green run match, so a failure counts as zero tests.
for name, minimum, summary in (("Swift Testing", 97, r"Test run with (\d+) tests? in \d+ suites? passed"),
                               ("XCTest", 24, r"Executed (\d+) tests?, with 0 failures")):
    count = max((int(n) for n in re.findall(summary, run.stdout)), default=0)
    failed = failed or count < minimum
    print(f"{'ok' if count >= minimum else 'FAILED'} {name}: {count} tests, at least {minimum} expected")
sys.exit(1 if failed else 0)
