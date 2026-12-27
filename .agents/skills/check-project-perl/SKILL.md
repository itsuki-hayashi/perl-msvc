---
name: check-project-perl
description: Format and check this project's own Perl files using its current Perl::Tidy and Perl::Critic configuration. Use after writing or refactoring project Perl code, not for vendored sources.
---

# Check project Perl

Run from the repository root. Use the bundled `perltidy` and `perlcritic` when the staged distribution is available; during bootstrap, use installed host copies. Check project-owned Perl files, not vendored sources, generated output, or downloaded distributions.

Run Perl::Tidy on changed files with the repository's `.perltidyrc` as written. Let that file control formatting, output, in-place edits, and backup behavior; do not add command-line switches that override those settings. Check the command result and inspect the diff before proceeding.

Run Perl::Critic on every changed project Perl file using `.perlcriticrc`. Fix violations in project code where practical. If a rule cannot apply to a specific case, explain the reason beside a narrow exception rather than weakening the project profile broadly.

Finish with a syntax check using the appropriate project include paths. Report the files checked and any remaining violations. Formatting and lint success do not replace build and relocation tests.
