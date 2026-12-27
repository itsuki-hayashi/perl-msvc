---
name: bundle-perl-modules
description: Add or update CPAN distributions and native libraries in this project's relocatable Perl MSVC ZIP and MSI. Use for dependency locks, XS builds, DLL placement, and package validation.
---

# Bundle Perl modules

Trace the requested module through its runtime, configure, build, and test dependencies before changing the lock. Record exact release URLs and SHA-256 hashes for every non-core distribution. Verify cached downloads before extraction; do not let an ordinary build resolve unpinned CPAN versions.

Keep the host orchestrator limited to Perl core modules. Build and test CPAN distributions with the newly built target Perl and compatible x64 MSVC tools. Install into the stage's site tree, and check that generated scripts use the project's Portable::Dist based relative launchers. Keep host Perl headers, import libraries, and XS binaries out of the package.

For a native library, identify which XS DLL imports it. Stage its headers and MSVC import libraries in a stable private development prefix. Put runtime DLLs beside the consumer XS DLL when Windows loading behavior supports that layout, then test from a moved ZIP with a clean `PATH` and with a conflicting DLL on `PATH`. The bundled OpenSSL DLLs belong beside `Net::SSLeay`'s `SSLeay.dll`; this does not promise automatic loading for future modules that link directly to OpenSSL. Do not add private native DLL directories to the global `PATH` or alter Perl startup loading without a separate design decision.

Check the same staged tree in the ZIP and MSI. Verify module loads, TLS certificate validation where relevant, native DLL identity, the absence of build-machine paths, and an XS build against the relocated package. Update package documentation and third-party notices when the dependency set changes.
