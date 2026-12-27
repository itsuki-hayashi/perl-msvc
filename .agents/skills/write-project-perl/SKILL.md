---
name: write-project-perl
description: Write or refactor this project's Perl build orchestration and tests using its core-only host Perl constraint, MSVC workflow, and relocatable package conventions.
---

# Write project Perl

Read the relevant build module, `build.pl`, `README.md`, `.perltidyrc`, and `.perlcriticrc` before changing build behavior. Keep `build.pl` focused on options and orchestration; put substantial source, build, staging, and verification work in small modules with clear inputs and errors. Avoid abstractions that have no second use or hide the actual command sequence.

Host-side code must use Perl core modules. Run target module builds with the target Perl and MSVC environment; never reuse host Perl XS binaries, headers, or libraries. Use list-form subprocess calls for commands and localize environment changes to the command that needs them. Handle Windows paths with `File::Spec` and avoid hardcoded build or install prefixes in packaged output.

Use `strict` and `warnings`, lexical variables and filehandles, three-argument `open`, checked I/O, and meaningful error messages. Keep functions short enough to expose their responsibility. Preserve the Portable::Dist based launcher generation and the existing relocation checks when refactoring. Add a focused test for a behavior that could otherwise regress, rather than a test that only repeats implementation details.

Format and critique changed project Perl files with the `check-project-perl` skill before finishing. Do not format or critique vendored upstream source as part of a project code change.
