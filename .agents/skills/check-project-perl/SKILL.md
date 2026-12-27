---
name: check-project-perl
description: Format and check this project's own Perl files with its Perl::Tidy PBP profile and Perl::Critic configuration. Use after writing or refactoring project Perl code, not for vendored sources.
---

# Check project Perl

Run from the repository root. Use the bundled `perltidy` and `perlcritic` when the staged distribution is available; during bootstrap, use an installed host copy of the tools. Check only project-owned files such as `build.pl` and `lib/PerlMsvc/Build/*.pm`, not `upstream/`, `out/`, or downloaded CPAN sources.

The project's `.perltidyrc` selects `--perl-best-practices`, which enables standard output. Preview formatting with `perltidy --profile=.perltidyrc -st <file>` or apply it with `perltidy --profile=.perltidyrc -nst -b <file>`, inspect the diff, then remove the generated `.bak` file. The `-nst` switch permits in-place formatting while retaining the profile's other settings. Do not add ad hoc switches that override its style rules.

Run `perlcritic --profile .perlcriticrc <file>` on every changed project Perl file. The profile sets severity 3 and the core theme, with a documented exception for interactive terminal detection. Fix violations in project code where practical. If a rule cannot apply to a specific case, explain the reason beside a narrow exception rather than weakening the project profile broadly.

Finish with `perl -c <file>` for syntax and report the exact files checked and any remaining violations. Formatting and lint success do not replace the build and relocation tests.
