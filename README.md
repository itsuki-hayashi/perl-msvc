# Perl MSVC

A native Windows Perl distribution and embeddable SDK, built with the Microsoft Visual C/C++ toolchain.

Perl MSVC aims to provide a comprehensive, reproducible Perl environment for Windows users and a first-class integration path for developers building native C and C++ applications with MSVC, CMake, MSBuild, and vcpkg.

> **Project status:** Early development. The architecture, build interfaces, packages, and installation features described here are planned targets and may change before the first release.

## Goals

- Build Perl, bundled native dependencies, and compatible XS extensions using the Microsoft C/C++ toolchain.
- Use Perl itself as the primary language for build orchestration, dependency management, testing, and release packaging, using an existing full installation of the latest stable Perl release.
- Distribute ready-to-use Windows installers and portable archives.
- Provide an embeddable Perl interpreter, development headers, import libraries, and CMake integration.
- Publish a versioned vcpkg port for native C and C++ applications.
- Pin upstream source revisions and CPAN distribution archives for reproducible builds.
- Preserve compatibility with upstream Perl, CPAN, and established Perl development workflows.
- Support modern Windows architectures and maintain a documented binary compatibility policy.

## Distribution channels

| Package | Intended audience | Contents |
| --- | --- | --- |
| MSI installer | Windows users and Perl developers | Interpreter, standard library, selected CPAN modules, and optional development components |
| Portable ZIP | Users who prefer an installation-free environment | Relocatable Perl runtime and selected dependencies |
| SDK ZIP | Native application developers | Interpreter libraries, headers, runtime modules, and build-system integration |
| vcpkg port | C and C++ developers | Buildable Perl interpreter and SDK integrated with the consumer's dependency graph |
| Source archive | Distribution maintainers | Pinned sources, patches, and build recipes |

The MSI distribution and embedding SDK share the same core Perl build infrastructure. They may use different dependency configurations to suit their respective deployment environments.

## Architecture

```mermaid
flowchart TD
    P[Existing stable host Perl] --> D[Perl build orchestrator]
    A[Pinned upstream Git submodules] --> D
    B[CPAN archive lockfiles] --> D
    D --> E[Native dependencies]
    D --> F[Target Perl core]
    E --> G[Distribution staging]
    F --> G
    B --> G
    F --> H[SDK staging]
    G --> I[MSI installer]
    G --> J[Portable ZIP]
    H --> K[SDK ZIP]
    H --> L[vcpkg package]
```

## Repository layout

```text
perl-msvc/
├── .github/             # CI, release automation, and project configuration
├── upstream/            # Pinned upstream Git submodules
│   ├── perl/
│   └── ...              # Native third-party libraries
├── patches/             # Downstream patches applied to working copies
├── build/
│   ├── lib/             # Shared Perl build modules
│   │   └── PerlMSVC/
│   │       └── Build/
│   │           ├── Toolchain.pm
│   │           ├── Sources.pm
│   │           ├── Dependencies.pm
│   │           ├── Perl.pm
│   │           ├── CPAN.pm
│   │           └── Packaging.pm
│   ├── recipes/         # Component-specific Perl build recipes (.pl)
│   ├── cmake/           # CMake integration and package templates
│   └── templates/
├── config/
│   ├── profiles/        # Core, standard, full, and embedding configurations
│   └── architectures/   # Architecture and toolchain configuration
├── cpan/
│   ├── profiles/        # Sets of bundled CPAN distributions
│   ├── locks/           # Pinned versions and archive checksums
│   └── recipes/         # Module-specific Perl build recipes (.pl)
├── distribution/        # Runtime staging and distribution layout
├── sdk/                 # Embedding SDK and integration examples
├── installer/
│   └── wix/             # Windows Installer project and configuration
├── ports/
│   └── perl-msvc/       # vcpkg port
├── versions/            # Git-based vcpkg registry version database
├── triplets/            # Optional vcpkg triplets
├── tests/               # Integration, ABI, CPAN, and installer tests
├── tools/               # Perl-based dependency updates and release utilities
├── docs/                # Developer and user documentation
├── out/                 # Generated files (not tracked)
├── .gitmodules
├── build.pl             # Primary build orchestration entry point
├── vcpkg.json
├── vcpkg-configuration.json
└── README.md
```

## Upstream dependencies

Perl itself and selected native libraries are maintained as Git submodules under `upstream/`. The superproject pins each submodule to an exact commit.

Candidate bundled libraries include OpenSSL, zlib, Zstandard, bzip2, XZ Utils, libffi, libxml2, libxslt, Expat, SQLite, and libcurl. The final dependency set will be determined by the requirements of the distribution's supported CPAN modules and features.

Downstream modifications are maintained separately in `patches/` rather than committed to upstream submodule working trees. Builds operate on prepared source copies.

CPAN distributions are pinned through archive versions and checksums rather than requiring every module to maintain a Git repository.

## Build from source

### Prerequisites

The intended development environment consists of:

- Windows with a supported Microsoft C++ toolchain.
- Visual Studio or Visual Studio Build Tools with the Desktop development with C++ workload.
- An appropriate Windows SDK.
- An existing, working installation of the latest stable Perl release, including its full set of core modules, available on `PATH`.
- Git.
- NMAKE and the MSVC compiler toolchain.
- CMake and Ninja.
- WiX Toolset for MSI packaging.

Perl itself is built using its upstream MSVC-compatible Windows build system. Third-party libraries use their respective supported build systems, with Perl coordinating the build rather than a PowerShell-based orchestration layer.

### Building Perl with Perl

Perl MSVC uses an existing host Perl interpreter to build a new Perl distribution. The project intentionally does not implement its own bootstrap system or require PowerShell build scripts.

1. **Validate the host environment:** The existing Perl interpreter runs `build.pl`, checks the required core modules and toolchain, and verifies the pinned sources.
2. **Build native dependencies:** Perl build recipes configure, compile, test, and stage the required third-party C and C++ libraries.
3. **Build target Perl:** The orchestrator invokes upstream Perl's MSVC-compatible Windows build system, retaining its normal internal build steps, including `miniperl` where required by upstream.
4. **Build the distribution:** The orchestrator coordinates compatible XS and CPAN module builds using the target Perl and its configuration whenever it can run on the build host, then performs testing and packaging.

The host Perl remains separate from the target distribution. It is a build-time tool, not a component of the resulting package, and does not need to have been compiled with the same compiler or for the same configuration as the target Perl. Host Perl headers, libraries, and compiled XS modules must not be mixed into the target distribution.

The build orchestrator should depend only on Perl core modules, such as `Getopt::Long`, `File::Spec`, `File::Path`, `File::Copy`, `Digest::SHA`, and `JSON::PP`, so developers do not need to install additional CPAN modules before building. Perl recipes invoke MSVC, NMAKE, CMake, Ninja, WiX, and other native tools as needed.

All project-owned build orchestration is written in Perl. NMAKE remains a native build backend for upstream Perl and compatible XS extensions, invoked by the Perl orchestrator. The upstream build system is retained rather than rewritten.

The following examples describe the planned build interface.

### Clone the repository

Replace `OWNER` with the GitHub owner of this repository.

```bat
git clone --recurse-submodules https://github.com/OWNER/perl-msvc.git
cd perl-msvc
```

For an existing clone, initialize or synchronize its pinned dependencies with:

```bat
git submodule update --init --recursive
```

### Build the distribution

From an appropriate Visual Studio Developer Command Prompt, confirm that the existing stable Perl installation is available:

```bat
perl -v
```

Invoke the Perl build entry point directly:

```bat
rem Build the minimal Perl runtime.
perl build.pl --target core --arch x64

rem Build the relocatable Perl core ZIP, including XS development files.
perl build.pl --target portable --arch x64

rem Build the comprehensive Perl distribution.
perl build.pl --target distribution --arch x64 --profile full

rem Package the staged Perl core as a Windows Installer package.
perl build.pl --target msi --arch x64

rem Build the native embedding SDK.
perl build.pl --target sdk --arch x64

rem Build and test all components.
perl build.pl --target all --arch x64 --profile full --test
```

Generated artifacts are staged under `out/`, keeping tracked sources and submodule working trees clean. The existing host Perl installation is not modified by the build.

The `portable` target produces `out/perl-msvc-5.44.0-x64.zip`. Extract it to a writable directory and run `bin\perl.exe` directly. The bundled batch utilities locate Perl relative to their own directory; the packaged `ExtUtils::PL2Bat` generates the same relative lookup for later scripts installed under `site\bin`. The ZIP contains Perl core, its utilities, headers, and import libraries, so a user with a compatible x64 MSVC toolchain can install CPAN and XS modules into the extracted tree. A compatible Microsoft Visual C++ Redistributable is required on the target PC. OpenSSL and other third-party distributions are not part of this first ZIP.

The build script checks the pinned Perl revision, copies source into `out/work/`, invokes upstream NMAKE, and verifies the staged distribution after relocation. Pass `--test` to run the upstream Perl test target as well.

The `msi` target packages the existing `out/stage/perl-msvc-5.44.0-x64` tree as `out/perl-msvc-5.44.0-x64.msi` and runs WiX MSI validation. Build the `portable` target first to create that tree. MSI packaging requires WiX Toolset v7 with `WixToolset.UI.wixext` version 7.0.1 installed (`wix extension add WixToolset.UI.wixext/7.0.1`). Set `WIX_EXE` to the full path of `wix.exe` if it is not installed at `C:\Program Files\WiX Toolset v7.0\bin\wix.exe`.

### Build profiles

| Profile | Intended contents |
| --- | --- |
| Core | Perl interpreter, core modules, and essential utilities |
| Standard | Core runtime plus common networking, database, and development modules |
| Full | Comprehensive distribution including additional CPAN and native dependencies |
| Embedding | Interpreter library, development headers, runtime modules, and SDK metadata |

### Architecture and ABI

The initial target is x64 Windows with dynamic MSVC runtime linkage. ARM64, x86, debug builds, and static embedding require separate validation before they can be advertised as supported.

The project aims to document binary compatibility across Perl releases, architecture, MSVC toolset, CRT linkage, interpreter configuration, and debug/release variants. XS extensions must be rebuilt whenever an incompatible ABI changes.

## Installing Perl

Once release packages are available, download the appropriate MSI or portable ZIP from the repository's GitHub Releases page.

The current MSI installs Perl core. Its setup screen offers an all-users install under `C:\Program Files\Perl` or a current-user install under `%LOCALAPPDATA%\Programs\Perl`. The `.pl` association checkbox is optional and off by default. It registers Perl MSVC as a handler for `.pl` files; Windows may retain a user's existing default-app choice. Installing for all users requires administrator approval. The target PC needs a compatible Microsoft Visual C++ Redistributable.

After installation, run Perl from the chosen install directory. For an all-users installation:

```bat
"C:\Program Files\Perl\bin\perl.exe" --version
"C:\Program Files\Perl\bin\perl.exe" -V
"C:\Program Files\Perl\bin\cpan.bat"
```

The distribution aims to support building compatible XS modules locally using MSVC and to allow user-local CPAN installations without requiring administrator privileges.

## Embedding Perl

The SDK is intended to expose the upstream Perl embedding API to native C and C++ projects. It will include the corresponding interpreter library, development headers, and required Perl runtime resources.

### vcpkg

The repository is designed to act as a custom Git-based vcpkg registry.

In a consuming application's `vcpkg.json`:

```json
{
  "name": "my-application",
  "version-string": "1.0.0",
  "dependencies": [
    "perl-msvc"
  ]
}
```

In its `vcpkg-configuration.json`:

```json
{
  "registries": [
    {
      "kind": "git",
      "repository": "https://github.com/OWNER/perl-msvc",
      "baseline": "<registry-commit-sha>",
      "packages": [
        "perl-msvc"
      ]
    }
  ]
}
```

Replace the owner and baseline placeholders with the published registry details once available.

The port will consume a versioned source bundle instead of relying on submodules being present in the registry's checked-out port tree. As with the standalone build, it will require a working full host Perl with core modules and invoke the same shared Perl build recipes, independently of the target interpreter being packaged. The port should validate this prerequisite and report an actionable error if Perl is unavailable. Native dependencies will be declared through vcpkg where appropriate to integrate with the application's dependency graph.

### CMake

The SDK's proposed CMake interface is:

```cmake
cmake_minimum_required(VERSION 3.25)

project(MyApplication LANGUAGES C CXX)

find_package(PerlMSVC CONFIG REQUIRED)

add_executable(myapp main.cpp)

target_link_libraries(myapp PRIVATE PerlMSVC::Perl)
```

The imported target is intended to expose the corresponding include directories, interpreter library, and required compile definitions. Applications must also deploy the Perl runtime modules and any required native DLLs.

## Reproducibility and security

The project aims to record the following for each release:

- Upstream Git submodule commit hashes.
- CPAN distribution versions and archive checksums.
- Downstream patch revisions.
- Host Perl version and configuration, with an explicit host Perl version pinned for CI and release builds.
- MSVC and Windows SDK versions.
- Architecture, build profile, and ABI configuration.
- Third-party license information.
- Source bundle and release artifact checksums.

Dependency acquisition should be separated from compilation so that prepared sources can be built and tested without network access.

Release targets include a software bill of materials (SBOM), checksums, and signed MSI installers. Byte-for-byte reproducibility is a goal to be verified, not an existing guarantee.

## Testing

The intended release validation includes:

- Upstream Perl test suite.
- Clean builds using a full stable host Perl installation without additional CPAN modules.
- Validation that no host Perl binaries, headers, libraries, or XS extensions leak into the target distribution.
- Bundled CPAN module tests.
- Native C and C++ embedding tests.
- Compilation and loading of compatible XS extensions.
- Independent vcpkg consumer builds.
- Runtime relocation and Windows paths containing spaces or Unicode characters.
- MSI clean installation, upgrade, and uninstallation.
- Runtime testing on a clean Windows installation without Visual Studio.

## Roadmap

- [ ] Pin and build upstream Perl with MSVC.
- [ ] Establish the Perl build orchestrator and host environment validation.
- [ ] Establish the native dependency build infrastructure.
- [ ] Define reproducible CPAN distribution profiles.
- [ ] Produce the first portable Perl distribution.
- [x] Implement the first Perl core MSI with WiX.
- [ ] Publish the native embedding SDK and CMake package.
- [ ] Publish the versioned vcpkg registry.
- [ ] Validate compatible XS module development.
- [ ] Establish ABI documentation and release provenance.
- [ ] Evaluate ARM64 support and static embedding.

## Contributing

Contributions are welcome, particularly in the areas of:

- Windows and MSVC build infrastructure.
- Perl-based build orchestration and reusable Perl build modules.
- Perl core and XS module compatibility.
- Native library integration.
- Installer development.
- CMake, MSBuild, and vcpkg integration.
- Reproducible builds, testing, and release engineering.

When updating an upstream dependency, preserve its exact pinned revision, document any required downstream patches, and test affected distribution and SDK configurations.

## License

The license for the project-owned build and packaging infrastructure will be established in the project's `LICENSE` file.

Perl, bundled CPAN distributions, and third-party native libraries retain their respective upstream licenses. Distribution packages must include applicable notices and satisfy their redistribution obligations.

Perl MSVC is an independent project and is not an official distribution of the Perl project or Microsoft.

## References

- [Perl upstream source repository](https://github.com/Perl/perl5)
- [Perl documentation](https://perldoc.perl.org/)
- [Perl embedding documentation](https://perldoc.perl.org/perlembed)
- [CPAN](https://www.cpan.org/)
- [Microsoft vcpkg documentation](https://learn.microsoft.com/vcpkg/)
- [vcpkg Git registry documentation](https://learn.microsoft.com/vcpkg/consume/git-registries)
- [WiX Toolset](https://wixtoolset.org/)
