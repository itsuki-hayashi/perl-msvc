---
name: write-project-perl
description: Write or refactor this project's Perl code with clear module boundaries, idiomatic Perl, and portable build behavior. Use for build scripts, reusable modules, and tests.
---

# Write project Perl

Read the relevant code, project documentation, and applicable configuration before changing behavior. Keep command-line entry points focused on options and orchestration. Put reusable build, staging, and verification work in modules with clear inputs, outputs, and errors; avoid abstractions that hide the actual command sequence.

Apply constraints where they belong. Host-side build code must use Perl core modules so a full host Perl can bootstrap the project. Run target module builds with the target Perl and compatible toolchain; keep host Perl binaries, headers, and XS objects out of the package. Preserve the established relocation and launcher behavior when changing packaging code.

Use `strict` and `warnings`, lexical variables and filehandles, three-argument `open`, checked I/O, and errors that identify the failed operation. Prefer named arguments for functions with several inputs. Use list-form subprocess calls and localize temporary environment changes. Handle paths with `File::Spec` and derive package paths from the running Perl or package root instead of recording the build machine's prefix.

Add focused tests for behavior that could regress, especially after moving an installed package. Run the `check-project-perl` skill on changed Perl files before finishing. Do not format or critique vendored sources as part of a project code change.
