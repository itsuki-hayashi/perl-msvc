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
| MSI installer | Windows users and Perl developers | Interpreter, standard library, the required 441-distribution bundle, and optional development components |
| Portable ZIP | Users who prefer an installation-free environment | Relocatable Perl runtime and the same required distribution bundle |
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
├── .agents/skills/      # Project agent workflows
├── upstream/            # Pinned Perl, OpenSSL, and Strawberry sources
├── lib/PerlMsvc/Build/  # Perl build, packaging, and verification modules
├── installer/wix/       # WiX MSI source
├── t/                   # HTTPS verification and test certificates
├── out/                 # Generated files and CPAN archive cache (not tracked)
├── cpan-lock.json       # Exact CPAN archives and SHA-256 hashes
├── strawberry-5.42-target.json # Required distribution names and load checks
├── native-lock.json     # Exact native library archives and SHA-256 hashes
├── build.pl             # Perl build entry point
├── .gitmodules
├── vcpkg.json
├── vcpkg-configuration.json
└── README.md
```

## Upstream dependencies

Perl itself and selected native libraries are maintained as Git submodules under `upstream/`. The superproject pins each submodule to an exact commit.

The core distribution builds the pinned OpenSSL 3.5.10 source as shared MSVC libraries. PostgreSQL and MySQL client libraries, libffi 3.8.3, and Expat 2.11.0 come from exact, hash-verified x64 archives recorded in `native-lock.json`. The same lock pins the Berkeley DB, xz, libgd, GMP, MPFR, MPC, libxml2, libxslt, libssh2, Tcl/Tk 9.1.0, giflib 6.1.3, and Prima GDI+ header sources needed by the expanded CPAN bundle. Their build recipes use the x64 MSVC toolchain and stage the required notices. The patched Term::ReadLine::Gnu source is pinned as a submodule and builds its vendored GNU Readline with MSVC.

Downstream modifications are maintained separately in `patches/` rather than committed to upstream submodule working trees. Builds operate on prepared source copies.

CPAN distributions are pinned through archive versions and checksums rather than requiring every module to maintain a Git repository.

## Build from source

### Prerequisites

The intended development environment consists of:

- Windows 11 or Windows Server 2025 with a supported Microsoft C++ toolchain.
- Visual Studio 2026 or Visual Studio Build Tools 2026 with the v145 x64 toolset and Desktop development with C++ workload, required by the pinned Term::ReadLine::Gnu fork.
- The x64 `clang-cl` LLVM toolset from Visual Studio 2026, required to compile PDL 2.106's C99 complex code.
- An appropriate Windows SDK.
- An existing, working Perl installation with its full set of core modules, available on `PATH`.
- Git.
- NMAKE and the MSVC compiler toolchain.
- NASM for the OpenSSL x64 build.
- Windows PowerShell for HTTPS downloads when the CPAN cache is incomplete.
- WiX Toolset for MSI packaging.

Perl itself is built using its upstream MSVC-compatible Windows build system. Third-party libraries use their respective supported build systems, with Perl coordinating the build rather than a PowerShell-based orchestration layer.

### Building Perl with Perl

Perl MSVC uses an existing host Perl interpreter to build a new Perl distribution. The project intentionally does not implement its own bootstrap system or require PowerShell build scripts.

1. **Validate the host environment:** The existing Perl interpreter runs `build.pl`, checks the required core modules and toolchain, and verifies the pinned sources.
2. **Prepare native dependencies:** Perl build recipes compile pinned source where supported and extract the required client files from hash-verified vendor archives.
3. **Build target Perl:** The orchestrator invokes upstream Perl's MSVC-compatible Windows build system, retaining its normal internal build steps, including `miniperl` where required by upstream.
4. **Build the distribution:** The orchestrator coordinates compatible XS and CPAN module builds using the target Perl and its configuration whenever it can run on the build host, then performs testing and packaging.

The host Perl remains separate from the target distribution. It is a build-time tool, not a component of the resulting package, and does not need to have been compiled with the same compiler or for the same configuration as the target Perl. Host Perl headers, libraries, and compiled XS modules must not be mixed into the target distribution.

The build orchestrator should depend only on Perl core modules, such as `Getopt::Long`, `File::Spec`, `File::Path`, `File::Copy`, `Digest::SHA`, and `JSON::PP`, so developers do not need to install additional CPAN modules before building. Perl recipes invoke MSVC, NMAKE, CMake, Ninja, WiX, and other native tools as needed.

All project-owned build orchestration is written in Perl. NMAKE remains a native build backend for upstream Perl and compatible XS extensions, invoked by the Perl orchestrator. The upstream build system is retained rather than rewritten.

The following commands describe the implemented build interface.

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
rem Build the complete staged Perl distribution.
perl build.pl --target core --arch x64

rem Build and verify the relocatable ZIP, including XS development files.
perl build.pl --target portable --arch x64

rem Resume module installation against an existing Perl and OpenSSL build.
perl build.pl --target modules --arch x64

rem After a failed CPAN build, retry from its printed distribution name.
perl build.pl --target modules --arch x64 --resume DBD-Pg-3.21.2

rem Package the staged Perl distribution as a Windows Installer package.
perl build.pl --target msi --arch x64
```

Generated artifacts are staged under `out/`, keeping tracked sources and submodule working trees clean. The existing host Perl installation is not modified by the build.

The `portable` target produces `out/perl-msvc-5.44.0-x64.zip`. Extract it to a writable directory on Windows 11 or Windows Server 2025 and run `bin\perl.exe` directly. The bundled GNU Readline backend requires those Windows versions. The bundled batch utilities locate Perl relative to their own directory; the packaged `ExtUtils::PL2Bat` generates the same relative lookup for later scripts installed into `bin`. The ZIP contains Perl core and the networking, database, application, and development modules listed in the package scope below, with their locked dependencies. It also contains Perl headers and its import library, so a user with a compatible x64 MSVC toolchain can build XS modules. A compatible Microsoft Visual C++ Redistributable is required on the target PC.

OpenSSL's runtime DLLs are private to their XS consumers under `auto\Net\SSLeay`, `auto\DBD\Pg`, and `auto\DBD\mysql`. PostgreSQL's `libpq.dll` and its support DLLs are private to DBD::Pg; MySQL's `libmysql.dll` is private to DBD::mysql. The pinned `libffi-8.dll` is placed beside `FFI::Platypus`'s XS DLL under `auto\FFI\Platypus`; `libexpat.dll` is placed beside `XML::Parser::Expat`'s XS DLL under `auto\XML\Parser\Expat`. Berkeley DB, libgd, liblzma, libxml2, libxslt, and libssh2 DLLs are placed beside their XS consumers. The GMP, MPFR, and MPC runtime DLLs use names distinct from the Perl XS modules. All OpenSSL consumers receive copies of the same pinned build, because Windows can reuse an already loaded DLL with the same name. Devel::NYTProf links zlib 1.4 as a static MSVC `/MD` library. Native DLL placement is checked with clean and conflicting `PATH` values; private DLL directories are not added to the global `PATH`. Native development files are shipped only when a real relocated CPAN or XS build can discover them. The ZIP does not include database servers, `openssl.exe`, or optional OpenSSL provider modules.

The CPAN source lock records exact archive URLs and SHA-256 hashes. The native lock does the same for native dependency archives. The build downloads missing archives into `out/cpan-cache` and `out/native-cache`, verifies cached and downloaded bytes, and can run without network access when those caches are complete. The host Perl still needs only core modules; installed CPAN modules are built with the newly built target Perl. The ZIP and MSI omit the build inventories, extra README files, and the staged `licenses` directory.

For downstream `DB_File` or `Compress::Raw::Lzma` builds from a package path containing spaces, use an unused drive letter to give their native SDK paths a space-free spelling. Their upstream `Makefile.PL` scripts put include and library paths into compiler flags without quoting them. For example, from a Visual Studio Developer Command Prompt after extracting the ZIP to `C:\Perl SDK with spaces`:

```bat
subst Q: "C:\Perl SDK with spaces"
set DB_FILE_INCLUDE=Q:\site\native\berkeley-db\include
set DB_FILE_LIB=Q:\site\native\berkeley-db\lib
set DB_FILE_NAME=-llibdb53
set LIBLZMA_INCLUDE=Q:\site\native\xz\include
set LIBLZMA_LIB=Q:\site\native\xz\lib
rem Build either module with Q:\bin\perl.exe and the MSVC toolchain.
subst Q: /D
```

Choose a drive letter that is not already in use. Keep the mapping until `nmake install` completes.

The build script checks pinned submodule revisions, copies sources into `out/work/`, invokes upstream NMAKE, builds the locked CPAN modules, and verifies the staged distribution after relocation. The PDL 2.106 build uses Visual Studio's x64 `clang-cl` with a compatibility header and the static Clang builtins library for complex operations; other module builds use `cl.exe`. Pass `--test` to run the upstream Perl, OpenSSL, and selected bundled module test targets as well; the package always runs relocation, SQLite, template, YAML, and local HTTPS checks. If a CPAN module build fails after Perl and OpenSSL finish, `--target modules --resume NAME` retries from that locked distribution using the existing stage and OpenSSL work install; then `--target package` recreates the ZIP from the completed stage.

B::C 1.58 is bundled with B::Flags 0.17 and Opcodes 0.18. Windows source preparation removes Opcodes' GNU Make release rules, fixes `perlcc`'s MSVC compile and link commands, and makes B::C's generated configuration use the running Perl's paths after relocation. From an x64 Visual Studio Developer Command Prompt, `bin\perlcc.bat -o hello.exe hello.pl` compiles a Perl script through B::C's C backend with `cl.exe`; add the package's `bin` directory to `PATH` when running the executable so it can load `perl544.dll`. Package verification builds and runs a small compiled program from the stage, a moved package, and the extracted ZIP. B::C's broad upstream C tests use a GNU-oriented compile harness on Windows, so this bundle uses that focused compiler check instead of running its upstream `nmake test` target. B::C documents additional limitations for programs compiled by the C and CC backends; test each application before distributing its compiled form.

The `msi` target packages the existing `out/stage/perl-msvc-5.44.0-x64` tree as `out/perl-msvc-5.44.0-x64.msi` and runs WiX MSI validation. Build the `portable` target first to create that tree. MSI packaging requires WiX Toolset v7 with `WixToolset.UI.wixext` version 7.0.1 installed (`wix extension add WixToolset.UI.wixext/7.0.1`). Set `WIX_EXE` to the full path of `wix.exe` if it is not installed at `C:\Program Files\WiX Toolset v7.0\bin\wix.exe`.

### GitHub Actions

The `Perl checks` workflow runs on every pull request and push to `master`. It checks every tracked project `.pl` and `.pm` file with the Perl::Tidy and Perl::Critic versions pinned in `cpan-lock.json`, using `.perltidyrc` and `.perlcriticrc`. It caches those tools for the host Perl ABI and pinned versions. Git submodules and downloaded sources are not included.

The release workflow caches the CPAN and native source archives under keys derived from their lockfiles, plus the pinned NASM executable and WiX tool and UI extension. The build verifies archive hashes after restore. Visual Studio is supplied by the selected runner image and located with `vswhere`. Compiled Perl, module, ZIP, and MSI outputs are rebuilt for each release run.

To publish the Windows packages, open **Actions → Build and publish Windows release → Run workflow**, choose `master`, supply a new tag such as `v5.44.0` or `v5.44.0-r1`, and choose whether to run tests. The **Run Perl core, OpenSSL, and enabled CPAN module tests before publishing** checkbox is selected by default. Clearing it skips those upstream test targets; the build still verifies the staged distribution, relocation, portable ZIP, and MSI. The job sets up Strawberry Perl 5.42.0 as its host interpreter and checks its version and key core modules after initializing the MSVC environment. It runs on the Windows Server 2025 Visual Studio 2026 runner, writes `SHA256SUMS.txt`, and creates a GitHub Release at the selected `master` commit with those three files. It rejects an existing tag and does not publish if a selected test or build fails. This workflow currently publishes an unsigned MSI; code signing is a separate release goal.

Test real per-user and per-machine MSI installations on a disposable Windows host after building the package. The machine test requires an elevated shell:

```bat
perl t\verify-msi-install.pl --msi out\perl-msvc-5.44.0-x64.msi --scope user --disposable-host
perl t\verify-msi-install.pl --msi out\perl-msvc-5.44.0-x64.msi --scope machine --disposable-host
```

The user test installs to `%LOCALAPPDATA%\Programs\Perl`, and the machine test installs to `C:\Program Files\Perl`. Both select the optional PATH and `.pl` association components, run the 441-distribution and four-GUI inventories with the installed Perl, and uninstall without repeating the scope options. They check that the selected registry scope gains the PATH entry and association, the other scope stays unchanged, and uninstall removes the installed entries. Install and removal logs remain under `out\msi-test`. Run on a disposable host because installing the MSI can replace another Perl MSVC installation with the same product version.

The MSI product version is exactly `5.44.0` for Perl `5.44.0`, including rebuilt packages of that Perl release. WiX gives each MSI build a new product code and replaces an installed package with the same product version. Windows Installer cannot tell which same-version build is newer, so installing an older build can replace a newer one. An installed MSI from the earlier `5.44.1` or `5.44.2` numbering scheme must be uninstalled before installing this corrected version. The MSI product version changes when the bundled Perl version changes.

### Package scope

The `core`, `portable`, and `msi` targets use one package stage. The required distribution inventory is `strawberry-5.42-target.json`: 441 distribution names supplied from Strawberry Perl 5.42, bundled with this project's Perl 5.44 build. CPAN modules are installed under `site`, which the packaged Perl searches by default; script-only distributions use relocatable launchers. The 127 existing lock entries outside the requested inventory remain part of the bundle, along with any new prerequisites.

The default GUI bundle is listed separately in `gui-target.json`: Prima, Tk, Tcl::Tk, and Win32::GUI. Tcl is bundled as a prerequisite for Tcl::Tk. Package verification checks all four GUI modules in the stage, after relocation, and from the extracted ZIP; the disposable-host MSI test checks them after installation. Creating GUI windows requires an interactive Windows desktop.

The Tcl::Tk binding uses bundled [Tcl/Tk 9.1.0](https://www.tcl-lang.org/software/tcltk/download.html). The native build places Tcl/Tk scripts under `lib` and its native DLLs and shell executables under `site\native\tcltk\bin`, so Perl-loaded Tcl can discover Tk without Tcl environment settings or exposing those binaries on PATH. Source preparation removes Tcl::Tk 1.53's fallback requirement for Tk 8.4. Before building Tk, the native recipe applies the [upstream Windows PointerRoot focus fix](https://core.tcl-lang.org/tk/tktview/ae18a4) to the pinned source copy.

Prima includes GIF support through a static MSVC giflib build; its optional Fribidi, libthai, and OpenMP integrations are disabled. Tk includes its bundled PNG and JPEG support. The optional Win32::GUI Grid extension is skipped because its old MFC code does not build with this MSVC toolchain; the main Win32::GUI extension remains included.

On an interactive Windows desktop, run `out\stage\perl-msvc-5.44.0-x64\bin\perl.exe t\verify-gui-smoke.pl` from the repository root. This opt-in check creates and destroys hidden windows in fresh processes for all four toolkits, exercises Prima GIF and Tk PNG/JPEG output, and runs the Tk focus regression in a separate process. The regular package gates check module loads and native files without requiring a desktop session.

Existing working CPAN pins stay fixed. New entries in `cpan-lock.json` use the latest released CPAN distribution where it builds with this target Perl and MSVC toolchain. If a latest release is incompatible, the lock records why a compatible stable release was selected. Archive hashes and source URLs make the selected versions reproducible.

A package is complete only when the target-Perl verifier resolves every inventory entry to a staged module or script and checks the same stage after relocation, in the extracted ZIP, and in an installed MSI. A source-tree core listing alone is insufficient: `DB_File` is present in Perl's sources but is omitted by the current Windows build and needs a Berkeley DB-backed target build.

Catalyst::Devel 1.42 and its Windows-usable dependencies are bundled so `bin\catalyst.bat` can generate an application with `script\myapp_create.pl`. Building a generated application requires `nmake` from a Visual Studio developer shell. The older Task::Catalyst meta-package is omitted because it requires Starman, which [upstream states does not support Win32](https://metacpan.org/pod/Starman).

The bundle also includes Catalyst::Model::Adaptor, Catalyst::View::TT, Catalyst::View::Email, Catalyst::Controller::ActionRole, CatalystX::Component::Traits, Catalyst::Action::REST, Catalyst::Component::InstancePerContext, Catalyst::Plugin::Authentication, Catalyst::Authentication::Credential::HTTP, Catalyst::ActionRole::ACL, Catalyst::Plugin::I18N, Catalyst::Plugin::StackTrace, and CatalystX::LeakChecker. Catalyst::Plugin::Static::Simple, Catalyst::Plugin::ConfigLoader, and Catalyst::Plugin::Unicode::Encoding were already included. The larger dependency sets for Catalyst::Model::DBIC::Schema, CatalystX::SimpleLogin, Catalyst::Authentication::Store::DBIx::Class, Test::WWW::Mechanize::Catalyst, CatalystX::REPL, and CatalystX::Profile are deferred.

Rose::DB::Object is bundled as another object-relational mapper, with Rose::DB and its required date, SQL, and bit-vector modules. Package verification uses it with the bundled SQLite driver.

The target inventory includes `Win32::EventLog`. Optional Windows Event Log integration through the Sys::Syslog backend also needs registry registration; installing the module does not enable that system integration. Log::Log4perl's ordinary logger initialization works without it.

The pinned `ack` 3.10.0 release has outstanding reports for [CVE-2026-49145 and CVE-2026-49147](https://github.com/beyondgrep/ack3/issues/408). Use care when running it in an untrusted project tree or displaying untrusted filenames until a corrected release is available and pinned here.

### Architecture and ABI

The initial target is x64 Windows with dynamic MSVC runtime linkage. ARM64, x86, debug builds, and static embedding require separate validation before they can be advertised as supported.

The project aims to document binary compatibility across Perl releases, architecture, MSVC toolset, CRT linkage, interpreter configuration, and debug/release variants. XS extensions must be rebuilt whenever an incompatible ABI changes.

PDL 2.106 generates C99 complex types that `cl.exe` cannot compile. New PDL XS extensions that include PDL's complex headers need the x64 `clang-cl` toolset, the package's `site/lib/PDL/Core/pdl-msvc-complex.h` supplied as a forced include (`/FI`), and `clang_rt.builtins-x86_64.lib` from the installed LLVM toolset on the link line. The Clang builtins library is linked statically and does not add a Clang runtime DLL to the package. Regular XS extensions continue to use the target Perl's MSVC configuration.

## Installing Perl

Once release packages are available, download the appropriate MSI or portable ZIP from the repository's GitHub Releases page.

The current MSI installs the same staged package as the ZIP and requires Windows 11 or Windows Server 2025 (or newer). It installs for the current user under `%LOCALAPPDATA%\Programs\Perl` by default; setup also offers an all-users install under `C:\Program Files\Perl`, which requires administrator approval. The **Add Perl\bin to PATH** checkbox is optional and off by default. It updates the current user's PATH for a per-user install or the system PATH for an all-users install. The `.pl` association checkbox is also optional and off by default. It registers Perl MSVC as a handler for `.pl` files and adds `.PL` to PATHEXT in the selected user or machine scope, allowing direct execution in the current PowerShell terminal. A per-user install preserves the effective PATHEXT when creating a user value. Open a new terminal after installing or removing the MSI so it inherits the updated environment; in an existing PowerShell session, `$env:PATHEXT += ';.PL'` enables direct `.pl` execution immediately. Windows may retain a user's existing default-app choice. Windows Installer records which optional components and install scope were used, then removes their PATH, PATHEXT, and association entries from the corresponding scope on uninstall. The target PC needs a compatible Microsoft Visual C++ Redistributable.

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
- Loopback HTTPS checks for HTTP::Tiny and LWP using a test CA, plus rejection against Mozilla::CA.
- Verification that Perl does not load OpenSSL at startup and that Net::SSLeay loads the DLLs beside its XS module.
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
