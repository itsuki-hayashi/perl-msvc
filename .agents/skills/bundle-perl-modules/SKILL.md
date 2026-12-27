---
name: bundle-perl-modules
description: Add or update bundled CPAN distributions and their native dependencies in this project's portable Perl packages. Use when changing dependency locks, XS builds, native library layout, or package validation.
---

# Bundle Perl modules

Trace each requested distribution through its runtime, configure, build, and test dependencies. Distinguish modules already supplied by the target Perl from distributions that need to be bundled. Record exact release URLs and SHA-256 hashes for non-core sources, verify cached downloads before extraction, and keep ordinary builds from resolving unpinned versions.

Keep the host orchestrator limited to Perl core modules. Build and test CPAN distributions with the target Perl and compatible MSVC tools for the package architecture. Install into the staged site tree, and check that generated scripts use the project's relocatable launchers. Keep host Perl headers, import libraries, and XS binaries out of the package.

For each native dependency, identify its consumers and the files needed at configure, compile, link, and runtime. Build it for the same architecture and compiler runtime as the target Perl. Include development files only when their location or documented configuration lets a relocated CPAN or XS build discover them; verify that discovery with a real build. Choose runtime DLL placement based on how each consumer loads it. An app-local location beside a consumer XS DLL is suitable only when Windows loading behavior supports it. Test loading from a moved package with a clean `PATH` and with a conflicting DLL on `PATH`; do not rely on adding private DLL directories to the global `PATH`.

Check the same staged tree in each package format. Verify module loads, relevant network or certificate behavior, native DLL identity, absence of build-machine paths, and an XS build against the relocated package. Update package documentation and third-party notices when the dependency set changes.
