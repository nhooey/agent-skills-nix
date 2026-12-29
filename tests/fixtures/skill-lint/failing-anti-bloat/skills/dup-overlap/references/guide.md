# Detailed guide

Before tagging any release candidate, run the deterministic verification pipeline in an isolated temporary directory without modifying tracked source artifacts in place.
Whenever validation detects drift in manifest schemas, export structured diagnostics with explicit failure codes and human readable remediation hints immediately.
