package PerlMsvc::Build::MathNative;

use strict;
use warnings;
use English qw(-no_match_vars);
sub EXPECTED_ITEM_COUNT () { return 4; }
sub SHA256_BITS ()         { return 256; }
sub WRITABLE_FILE_MODE ()  { return oct '644'; }
sub DOLLAR_SIGN ()         { return q{$}; }
our $VERSION = '0.1.0';

use Archive::Tar          ();
use Carp                  qw(croak);
use Cwd                   qw(abs_path getcwd);
use Digest::SHA           ();
use Encode                qw(encode);
use File::Basename        qw(basename dirname);
use File::Compare         qw(compare);
use File::Copy            qw(copy);
use File::Find            qw(find);
use File::Path            qw(make_path remove_tree);
use File::Spec            ();
use JSON::PP              qw(decode_json);
use MIME::Base64          qw(encode_base64);
use PerlMsvc::Build::Util qw(copy_tree);

my %prepared;
my %runtime_dll = (
    gmp  => 'libgmp-6.dll',
    mpfr => 'libmpfr-6.dll',
    mpc  => 'libmpc-3.dll',
);

sub prepare_for_entry {
    my (%arg) = @ARG;
    for my $key (qw(root out stage entry run)) {
        if ( !( defined $arg{$key} ) ) {
            croak "Missing $key for native math build";
        }
    }
    if ( !( ref $arg{run} eq 'CODE' ) ) {
        croak 'run must be a code reference';
    }
    if ( !( ref $arg{entry} eq 'HASH' ) ) {
        croak 'Invalid CPAN entry for native math build';
    }
    my $kind = $arg{entry}{native} // croak 'Missing native kind';
    if ( !( $kind eq 'gmp' || $kind eq 'mpfr' || $kind eq 'mpc' ) ) {
        croak "Unsupported native math kind $kind";
    }

    my $work = File::Spec->catdir( $arg{out}, 'work', 'native' );
    my @needs
        = $kind eq 'gmp'  ? qw(gmp)
        : $kind eq 'mpfr' ? qw(gmp mpfr)
        :                   qw(gmp mpfr mpc);
    my $stage_key = File::Spec->rel2abs( $arg{stage} );
    for my $need (@needs) {
        my $key = "$stage_key:$need";
        if ( $prepared{$key} ) { next; }
        my $native_prefix = File::Spec->catdir( $work, $need );
        if ( $need eq 'gmp' ) {
            _prepare_gmp( \%arg, $work, $native_prefix );
        }
        elsif ( $need eq 'mpfr' ) {
            _prepare_mpfr( \%arg, $work, $native_prefix );
        }
        else {
            _prepare_mpc( \%arg, $work, $native_prefix );
        }
        $prepared{$key} = 1;
    }
    my $prefix = File::Spec->catdir( $work, $kind );
    _check_math_prefix( $prefix, $kind );
    my $include = File::Spec->catdir( $prefix, 'include' );
    my $lib     = File::Spec->catdir( $prefix, 'lib' );
    my $bin     = File::Spec->catdir( $prefix, 'bin' );
    return {
        prefix => $prefix,
        env    => {
            PERL_MSVC_GMP_PREFIX  => File::Spec->catdir( $work, 'gmp' ),
            PERL_MSVC_MPFR_PREFIX => File::Spec->catdir( $work, 'mpfr' ),
            PERL_MSVC_MPC_PREFIX  => File::Spec->catdir( $work, 'mpc' ),
            INCLUDE => $include . q{;} . ( $ENV{INCLUDE} // q{} ),
            LIB     => $lib . q{;} .     ( $ENV{LIB}     // q{} ),
            CL      => '/D__GMP_LIBGMP_DLL=1 ' . ( $ENV{CL} // q{} ),
            PATH    => $bin . q{;} . ( $ENV{PATH} // q{} ),
        },
        unset_env     => [],
        makefile_args => [],
    };
}

sub bundle_for_entry {
    my (%arg) = @ARG;
    for my $key (qw(stage entry prefix)) {
        if ( !( defined $arg{$key} ) ) {
            croak "Missing $key for native math DLL bundling";
        }
    }
    if ( !( ref $arg{entry} eq 'HASH' ) ) {
        croak 'Invalid CPAN entry for native math DLL bundling';
    }
    my $kind = $arg{entry}{native} // croak 'Missing native kind';
    if ( !( $kind eq 'gmp' || $kind eq 'mpfr' || $kind eq 'mpc' ) ) {
        croak "Unsupported native math kind $kind";
    }
    _check_math_prefix( $arg{prefix}, $kind );
    my $name = $arg{entry}{name} // croak 'Missing CPAN distribution name';
    my @libraries = _libraries_for($kind);
    _stage_runtime_dlls( \%arg, \@libraries );
    _stage_sdk( \%arg, $kind, \@libraries );
    _bundle_xs( \%arg, $name, \@libraries );
    return;
}

sub _libraries_for {
    my ($kind) = @ARG;
    if ( $kind eq 'gmp' ) {
        return ('gmp');
    }
    if ( $kind eq 'mpfr' ) {
        return ( 'gmp', 'mpfr' );
    }
    if ( $kind eq 'mpc' ) {
        return ( 'gmp', 'mpfr', 'mpc' );
    }
    croak "Unsupported native math kind $kind";
}

sub _stage_runtime_dlls {
    my ( $arg, $libraries ) = @ARG;
    for my $library ( @{$libraries} ) {
        my $file = $runtime_dll{$library};
        _copy_required(
            File::Spec->catfile( $arg->{prefix}, 'bin', $file ),
            File::Spec->catfile( $arg->{stage},  'bin', $file )
        );
    }
    for my $library ( @{$libraries} ) {
        my $legacy
            = File::Spec->catfile( $arg->{stage}, 'bin', "$library.dll" );
        if ( !( -f $legacy ) ) { next; }
        chmod WRITABLE_FILE_MODE, $legacy
            or croak
            "Cannot make obsolete math DLL writable: $legacy: $OS_ERROR";
        unlink $legacy
            or croak "Cannot remove obsolete math DLL $legacy: $OS_ERROR";
    }
    return;
}

sub _stage_sdk {
    my ( $arg, $kind, $libraries ) = @ARG;
    my $sdk = File::Spec->catdir( $arg->{stage}, 'site', 'lib',
        'auto', 'share', 'native', $kind );
    my $sdk_include = File::Spec->catdir( $sdk, 'include' );
    my $sdk_lib     = File::Spec->catdir( $sdk, 'lib' );
    make_path( $sdk_include, $sdk_lib );
    for my $library ( @{$libraries} ) {
        my $header = "$library.h";
        my $import = "$library.lib";
        _copy_required(
            File::Spec->catfile( $arg->{prefix}, 'include', $header ),
            File::Spec->catfile( $sdk_include,   $header ) );
        _copy_required( File::Spec->catfile( $arg->{prefix}, 'lib', $import ),
            File::Spec->catfile( $sdk_lib, $import ) );
    }
    if ( $kind eq 'gmp' ) {
        _copy_required(
            File::Spec->catfile( $arg->{prefix}, 'lib', 'libgmp.lib' ),
            File::Spec->catfile( $sdk_lib, 'libgmp.lib' )
        );
    }
    return;
}

sub _bundle_xs {
    my ( $arg, $name, $libraries ) = @ARG;
    my %module_for = (
        'Math-GMP'            => 'Math/GMP',
        'Math-BigInt-GMP'     => 'Math/BigInt/GMP',
        'Math-Prime-Util-GMP' => 'Math/Prime/Util/GMP',
        'Math-MPFR'           => 'Math/MPFR',
        'Math-MPC'            => 'Math/MPC',
    );
    for my $dist ( sort keys %module_for ) {
        if ( !( $name =~ /\A\Q$dist\E-/xms ) ) { next; }
        my $module = $module_for{$dist};
        my @parts  = split m{/}xms, $module;
        my $stem   = $parts[-1];
        my @dirs   = _xs_directories( $arg->{stage}, $module, $stem );
        for my $dir (@dirs) {
            for my $library ( @{$libraries} ) {
                my $file = $runtime_dll{$library};
                _copy_required(
                    File::Spec->catfile( $arg->{prefix}, 'bin', $file ),
                    File::Spec->catfile( $dir, $file ) );
            }
        }
        last;
    }
    return;
}

sub _xs_directories {
    my ( $stage, $module, $stem ) = @ARG;
    my $root
        = File::Spec->catdir( $stage, 'site', 'lib', 'auto', split m{/}xms,
        $module );
    if ( !( -d $root ) ) {
        croak "Missing $module XS directory $root";
    }
    my $primary = File::Spec->catfile( $root, "$stem.dll" );
    if ( !( -s $primary ) ) {
        croak "Missing $module XS DLL $primary";
    }
    my %is_native = map { lc($ARG) => 1 } values %runtime_dll;
    my %dirs;
    find(
        {   no_chdir => 1,
            wanted   => sub {
                if ( !( -f $File::Find::name ) ) {
                    return;
                }
                my $file = basename($File::Find::name);
                if ( !( $file =~ /[.]dll\z/ixms ) ) {
                    return;
                }
                if ( $is_native{ lc $file } ) {
                    return;
                }
                $dirs{ dirname($File::Find::name) } = 1;
            }
        },
        $root
    );
    my @directories = sort keys %dirs;
    return @directories;
}

sub _prepare_gmp {
    my ( $arg, $work, $prefix ) = @ARG;
    my $entry = _read_lock_entry( $arg->{root}, 'gmp' );
    if ( _reuse_prefix( $arg, $prefix, $entry ) ) {
        return;
    }
    my $cache = File::Spec->catdir( $arg->{out}, 'native-cache' );
    make_path( $work, $cache );
    my $archive = _cached_archive( $entry, $cache, $arg );
    _remove_owned_tree( $prefix, $work );
    my $source_dir = File::Spec->catdir( $prefix, 'source' );
    make_path($source_dir);
    my $root   = 'gmp-win-3b18a8f5dc43b5dd84cffda96385c5a6dd5cb1d5';
    my $source = _extract_source( $archive, $source_dir, $root );
    my $project
        = File::Spec->catfile( $source, 'vs-projects', 'gmp', 'gmp.vcxproj' );
    $arg->{run}->(
        $source,                        'msbuild',
        $project,                       '/nologo',
        '/p:Configuration=Release dll', '/p:Platform=x64',
        '/p:PlatformToolset=v145',      '/p:TargetName=libgmp-6',
        '/m'
    );
    my $built = File::Spec->catdir( $source, 'vs-projects', 'gmp',
        'x64', 'Release dll' );
    my $include = File::Spec->catdir( $prefix, 'include' );
    my $lib     = File::Spec->catdir( $prefix, 'lib' );
    my $bin     = File::Spec->catdir( $prefix, 'bin' );
    make_path( $include, $lib, $bin );
    _copy_required(
        File::Spec->catfile( $source,  'vs-projects', 'gmp', 'gmp.h' ),
        File::Spec->catfile( $include, 'gmp.h' ) );

    for my $name (qw(gmp.lib libgmp.lib)) {
        _copy_required(
            File::Spec->catfile( $built, 'gmpdll.lib' ),
            File::Spec->catfile( $lib,   $name )
        );
    }
    _copy_required(
        File::Spec->catfile( $built, 'libgmp-6.dll' ),
        File::Spec->catfile( $bin,   'libgmp-6.dll' )
    );
    _check_math_prefix( $prefix, 'gmp' );

    my $licenses
        = File::Spec->catdir( $arg->{stage}, 'licenses', 'native', 'gmp' );
    make_path($licenses);
    for my $name (qw(COPYINGv2 COPYINGv3 COPYING.LESSERv3)) {
        _copy_required(
            File::Spec->catfile( $source,   'packages', 'gmp', $name ),
            File::Spec->catfile( $licenses, $name ) );
    }
    _copy_required(
        File::Spec->catfile( $source,   'LICENSE' ),
        File::Spec->catfile( $licenses, 'gmp-win-LICENSE' )
    );
    _copy_required(
        File::Spec->catfile( $arg->{root}, 'native-lock.json' ),
        File::Spec->catfile(
            $arg->{stage}, 'licenses', 'native', 'lock.json'
        )
    );
    _write_prefix_stamp( $prefix, $entry );
    return;
}

sub _prepare_mpfr {
    my ( $arg, $work, $prefix ) = @ARG;
    my $gmp_prefix = File::Spec->catdir( $work, 'gmp' );
    _check_math_prefix( $gmp_prefix, 'gmp' );
    my $entry = _read_lock_entry( $arg->{root}, 'mpfr' );
    if ( _reuse_prefix( $arg, $prefix, $entry ) ) {
        return;
    }
    my $cache = File::Spec->catdir( $arg->{out}, 'native-cache' );
    make_path( $work, $cache );
    my $archive = _cached_archive( $entry,                 $cache, $arg );
    my $overlay = _cached_archive( _overlay_entry($entry), $cache, $arg );
    _remove_owned_tree( $prefix, $work );
    my $source_dir = File::Spec->catdir( $prefix, 'source' );
    make_path($source_dir);
    my $source      = _extract_source( $archive, $source_dir, 'mpfr-4.2.1' );
    my $overlay_dir = File::Spec->catdir( $source_dir, 'overlay' );
    make_path($overlay_dir);
    my $overlay_source = _extract_source( $overlay, $overlay_dir,
        'mpfr-9b527f1f461379e8c41dbd337b69067901859754' );
    copy_tree(
        File::Spec->catdir( $overlay_source, 'build.vs22' ),
        File::Spec->catdir( $source,         'build.vs22' )
    );

    my $mpir_dir
        = File::Spec->catdir( $source_dir, 'mpir', 'dll', 'x64', 'Release' );
    make_path($mpir_dir);
    _copy_required( File::Spec->catfile( $gmp_prefix, 'include', 'gmp.h' ),
        File::Spec->catfile( $mpir_dir, 'gmp.h' ) );
    _copy_required(
        File::Spec->catfile( $gmp_prefix, 'lib', 'gmp.lib' ),
        File::Spec->catfile( $mpir_dir,   'mpir.lib' )
    );
    _write_text(
        File::Spec->catfile( $mpir_dir, 'config.h' ),
        "#define HAVE_LITTLE_ENDIAN 1\n#define HAVE_STDARG 1\n"
    );
    my $project = File::Spec->catfile( $source, 'build.vs22',
        'dll_mpfr', 'dll_mpfr.vcxproj' );
    _patch_mpfr_project($project);
    $arg->{run}->(
        $source,                    'msbuild',
        $project,                   '/nologo',
        '/p:Configuration=Release', '/p:Platform=x64',
        '/p:PlatformToolset=v145',  '/p:TargetName=libmpfr-6',
        '/m'
    );
    my $built = File::Spec->catdir( $source, 'build.vs22',
        'dll', 'x64', 'Release' );
    my $include = File::Spec->catdir( $prefix, 'include' );
    my $lib     = File::Spec->catdir( $prefix, 'lib' );
    my $bin     = File::Spec->catdir( $prefix, 'bin' );
    make_path( $include, $lib, $bin );
    _copy_math_dependencies( $gmp_prefix, $prefix, 'gmp' );
    _copy_required(
        File::Spec->catfile( $source,  'src', 'mpfr.h' ),
        File::Spec->catfile( $include, 'mpfr.h' )
    );
    _copy_required(
        File::Spec->catfile( $built, 'libmpfr-6.lib' ),
        File::Spec->catfile( $lib,   'mpfr.lib' )
    );
    _copy_required(
        File::Spec->catfile( $built, 'libmpfr-6.dll' ),
        File::Spec->catfile( $bin,   'libmpfr-6.dll' )
    );
    _check_math_prefix( $prefix, 'mpfr' );

    _stage_math_licenses(
        arg     => $arg,
        id      => 'mpfr',
        source  => $source,
        overlay => File::Spec->catfile(
            $overlay_source, 'build.vs22', 'readme.txt'
        ),
    );
    _write_prefix_stamp( $prefix, $entry );
    return;
}

sub _prepare_mpc {
    my ( $arg, $work, $prefix ) = @ARG;
    my $mpfr_prefix = File::Spec->catdir( $work, 'mpfr' );
    _check_math_prefix( $mpfr_prefix, 'mpfr' );
    my $entry = _read_lock_entry( $arg->{root}, 'mpc' );
    if ( _reuse_prefix( $arg, $prefix, $entry ) ) {
        return;
    }
    my $cache = File::Spec->catdir( $arg->{out}, 'native-cache' );
    make_path( $work, $cache );
    my $archive = _cached_archive( $entry,                 $cache, $arg );
    my $overlay = _cached_archive( _overlay_entry($entry), $cache, $arg );
    _remove_owned_tree( $prefix, $work );
    my $source_dir = File::Spec->catdir( $prefix, 'source' );
    make_path($source_dir);
    my $source      = _extract_source( $archive, $source_dir, 'mpc-1.3.1' );
    my $overlay_dir = File::Spec->catdir( $source_dir, 'overlay' );
    make_path($overlay_dir);
    my $overlay_source = _extract_source( $overlay, $overlay_dir,
        'mpc-d34d34127794cbbd7f24f58d175fa139172c1644' );
    copy_tree(
        File::Spec->catdir( $overlay_source, 'build.vc' ),
        File::Spec->catdir( $source,         'build.vc' )
    );
    my $mpir_dir
        = File::Spec->catdir( $source_dir, 'mpir', 'dll', 'x64', 'Release' );
    my $mpfr_dll
        = File::Spec->catdir( $source_dir, 'mpfr', 'dll', 'x64', 'Release' );
    my $mpfr_src = File::Spec->catdir( $source_dir, 'mpfr', 'src' );
    make_path( $mpir_dir, $mpfr_dll, $mpfr_src );
    _copy_required( File::Spec->catfile( $mpfr_prefix, 'include', 'gmp.h' ),
        File::Spec->catfile( $mpir_dir, 'gmp.h' ) );
    _copy_required(
        File::Spec->catfile( $mpfr_prefix, 'lib', 'gmp.lib' ),
        File::Spec->catfile( $mpir_dir,    'mpir.lib' )
    );
    _copy_required( File::Spec->catfile( $mpfr_prefix, 'include', 'mpfr.h' ),
        File::Spec->catfile( $mpfr_src, 'mpfr.h' ) );
    _copy_required(
        File::Spec->catfile( $mpfr_prefix, 'lib', 'mpfr.lib' ),
        File::Spec->catfile( $mpfr_dll,    'mpfr.lib' )
    );
    my $config_header = join "\n",
        '#define HAVE_STDLIB_H 1',
        '#define HAVE_STDINT_H 1',
        '#define HAVE_STRING_H 1',
        '#define HAVE_LOCALECONV 1',
        '#define PACKAGE_VERSION "1.3.1"',
        '#define VERSION "1.3.1"',
        q{};
    _write_text( File::Spec->catfile( $source, 'src', 'config.h' ),
        $config_header );
    make_path( File::Spec->catdir( $source, 'dll', 'x64', 'Release' ) );
    my $project = File::Spec->catfile( $source, 'build.vc',
        'mpc_dll', 'mpc_dll.vcxproj' );
    _patch_mpc_project($project);
    $arg->{run}->(
        $source,                    'msbuild',
        $project,                   '/nologo',
        '/p:Configuration=Release', '/p:Platform=x64',
        '/p:PlatformToolset=v145',  '/p:TargetName=libmpc-3',
        '/m:1'
    );
    my $built
        = File::Spec->catdir( $source, 'build.vc', 'dll', 'x64', 'Release' );
    my $include = File::Spec->catdir( $prefix, 'include' );
    my $lib     = File::Spec->catdir( $prefix, 'lib' );
    my $bin     = File::Spec->catdir( $prefix, 'bin' );
    make_path( $include, $lib, $bin );
    _copy_math_dependencies( $mpfr_prefix, $prefix, 'mpfr' );
    _copy_required(
        File::Spec->catfile( $source,  'src', 'mpc.h' ),
        File::Spec->catfile( $include, 'mpc.h' )
    );
    _copy_required(
        File::Spec->catfile( $built, 'libmpc-3.lib' ),
        File::Spec->catfile( $lib,   'mpc.lib' )
    );
    _copy_required(
        File::Spec->catfile( $built, 'libmpc-3.dll' ),
        File::Spec->catfile( $bin,   'libmpc-3.dll' )
    );
    _check_math_prefix( $prefix, 'mpc' );

    _stage_math_licenses(
        arg     => $arg,
        id      => 'mpc',
        source  => $source,
        overlay =>
            File::Spec->catfile( $overlay_source, 'build.vc', 'readme.txt' ),
    );
    _write_prefix_stamp( $prefix, $entry );
    return;
}

sub _reuse_prefix {
    my ( $arg, $prefix, $entry ) = @ARG;
    if ( !( -d $prefix ) ) {
        return 0;
    }
    my $stamp = File::Spec->catfile( $prefix, '.source-lock' );
    if ( !( -s $stamp ) ) {
        return 0;
    }
    if ( !( _read_text($stamp) eq _prefix_stamp($entry) ) ) {
        return 0;
    }
    if (!(  eval {
                _check_math_prefix( $prefix, $entry->{id} );
                1;
            }
        )
        )
    {
        return 0;
    }
    my @notices
        = $entry->{id} eq 'gmp'
        ? qw(COPYINGv2 COPYINGv3 COPYING.LESSERv3 gmp-win-LICENSE)
        : $entry->{id} eq 'mpfr'
        ? qw(COPYING COPYING.LESSER msvc-projects-readme.txt)
        : qw(COPYING.LESSER msvc-projects-readme.txt);
    my $license_dir = File::Spec->catdir( $arg->{stage},
        'licenses', 'native', $entry->{id} );
    for my $name (@notices) {
        if ( !( -s File::Spec->catfile( $license_dir, $name ) ) ) {
            return 0;
        }
    }
    my $lock = File::Spec->catdir( $arg->{stage}, 'licenses', 'native' );
    make_path($lock);
    _copy_required( File::Spec->catfile( $arg->{root}, 'native-lock.json' ),
        File::Spec->catfile( $lock, 'lock.json' ) );
    return 1;
}

sub _write_prefix_stamp {
    my ( $prefix, $entry ) = @ARG;
    _write_text( File::Spec->catfile( $prefix, '.source-lock' ),
        _prefix_stamp($entry) );
    return;
}

sub _prefix_stamp {
    my ($entry) = @ARG;
    return join( q{:},
        $entry->{id},
        $entry->{version},
        $entry->{sha256},
        $entry->{build_sha256} // q{},
        @runtime_dll{qw(gmp mpfr mpc)},
        ( $entry->{id} eq 'gmp' ? ()              : qw(stdarg-1) ),
        ( $entry->{id} eq 'mpc' ? qw(eta-1 pdb-1) : () ) ) . "\n";
}

sub _copy_math_dependencies {
    my ( $from, $to, $kind ) = @ARG;
    my @libraries = $kind eq 'gmp' ? qw(gmp) : qw(gmp mpfr);
    for my $library (@libraries) {
        for my $pair (
            [ 'include', "$library.h" ],
            [ 'lib',     "$library.lib" ],
            [ 'bin',     $runtime_dll{$library} ],
            )
        {
            _copy_required(
                File::Spec->catfile( $from, @{$pair} ),
                File::Spec->catfile( $to,   @{$pair} )
            );
        }
    }
    return;
}

sub _stage_math_licenses {
    my (%arg) = @ARG;
    my $licenses = File::Spec->catdir( $arg{arg}{stage}, 'licenses',
        'native', $arg{id} );
    make_path($licenses);
    my @notices
        = $arg{id} eq 'mpfr'
        ? qw(COPYING COPYING.LESSER)
        : qw(COPYING.LESSER);
    for my $name (@notices) {
        _copy_required(
            File::Spec->catfile( $arg{source}, $name ),
            File::Spec->catfile( $licenses,    $name )
        );
    }
    _copy_required( $arg{overlay},
        File::Spec->catfile( $licenses, 'msvc-projects-readme.txt' ) );
    _copy_required(
        File::Spec->catfile( $arg{arg}{root}, 'native-lock.json' ),
        File::Spec->catfile(
            $arg{arg}{stage}, 'licenses', 'native', 'lock.json'
        )
    );
    return;
}

sub _overlay_entry {
    my ($entry) = @ARG;
    for my $key (qw(build_archive build_sha256 build_url)) {
        if ( !( defined $entry->{$key} ) ) {
            croak "Missing $key for $entry->{id} MSVC project overlay";
        }
    }
    if ( !( $entry->{build_sha256} =~ /\A[[:xdigit:]]{64}\z/xms ) ) {
        croak "Invalid $entry->{id} overlay SHA-256";
    }
    if ( !( $entry->{build_archive} =~ /\A[[:alnum:]_.-]+\z/xms ) ) {
        croak "Unsafe $entry->{id} overlay archive name";
    }
    if ( !( $entry->{build_url} =~ m{\Ahttps://}xms ) ) {
        croak "Unpinned $entry->{id} overlay URL";
    }
    return {
        archive => $entry->{build_archive},
        sha256  => $entry->{build_sha256},
        url     => $entry->{build_url},
    };
}

sub _patch_mpfr_project {
    my ($path) = @ARG;
    my $body = _read_text($path);
    for my $file (qw(get_float16 set_float16 trigamma)) {
        my $line  = qq{    <ClCompile Include="..\\..\\src\\$file.c" />};
        my $count = () = $body =~ /\Q$line\E/gxms;
        if ( !( $count == 1 ) ) {
            croak "Expected one $file source in $path, found $count";
        }
        $body =~ s/^\Q$line\E\r?\n//xms;
    }
    my $old
        = q{    <ClCompile Include="..} . q{\\} . q{..} . q{\\} . q{src}
        . q{\\}
        . q{exp3.c" />};
    my $new
        = $old . "\n"
        . q{    <ClCompile Include="..} . q{\\} . q{..} . q{\\} . q{src}
        . q{\\}
        . q{extract.c" />};
    if ( index( $body, $old ) < 0 ) {
        croak "Missing exp3 source in $path";
    }
    $body =~ s/\Q$old\E/$new/xms;
    my $removed = ( $body =~ s/;MPFR_HAVE_GMP_IMPL//gxms );
    if ( !( $removed == EXPECTED_ITEM_COUNT ) ) {
        croak "Expected four GMP internals flags in $path, found $removed";
    }
    my $pdb_setting
        = q{<ProgramDataBaseFileName>}
        . DOLLAR_SIGN
        . q{(OutDir)}
        . DOLLAR_SIGN
        . q{(TargetName).pdb</ProgramDataBaseFileName>};
    my $pdb
        = ( $body
            =~ s/\Q$pdb_setting\E/<DebugInformationFormat>None<\/DebugInformationFormat>/gxms
        );
    if ( !( $pdb == 2 ) ) {
        croak "Expected two release PDB settings in $path, found $pdb";
    }
    _write_text( $path, $body );
    return;
}

sub _patch_mpc_project {
    my ($path) = @ARG;
    my $body = _read_text($path);
    my $old
        = q{    <ClCompile Include="..} . q{\\} . q{..} . q{\\} . q{src}
        . q{\\}
        . q{exp.c" />};
    my $new = qq{    <ClCompile Include="..\\..\\src\\eta.c" />\n} . $old;
    if ( index( $body, $old ) < 0 ) {
        croak "Missing exp source in $path";
    }
    if ( index( $body, 'src\\eta.c' ) >= 0 ) {
        croak "MPC eta source already present in $path";
    }
    $body =~ s/\Q$old\E/$new/xms;
    my $release_x64
        = q{<ItemDefinitionGroup Condition="'}
        . DOLLAR_SIGN
        . q{(Configuration)|}
        . DOLLAR_SIGN
        . q{(Platform)'=='Release|x64'">};
    my $start = index $body, $release_x64;
    if ( $start < 0 ) {
        croak "Missing MPC Release x64 settings in $path";
    }
    if ( index( $body, $release_x64, $start + length $release_x64 ) >= 0 ) {
        croak "Duplicate MPC Release x64 settings in $path";
    }
    my $closing_tag = '</ItemDefinitionGroup>';
    my $end         = index $body, $closing_tag, $start;
    if ( $end < 0 ) {
        croak "Unclosed MPC Release x64 settings in $path";
    }
    my $block = substr $body, $start, $end + length($closing_tag) - $start;
    my $old_pdb
        = '<DebugInformationFormat>ProgramDatabase</DebugInformationFormat>';
    my $new_pdb = '<DebugInformationFormat>None</DebugInformationFormat>';
    my $pdb     = ( $block =~ s/\Q$old_pdb\E/$new_pdb/gxms );
    if ( !( $pdb == 1 ) ) {
        croak "Expected one MPC Release x64 PDB setting in $path, found $pdb";
    }
    substr $body, $start, $end + length($closing_tag) - $start, $block;
    _write_text( $path, $body );
    return;
}

sub _read_text {
    my ($path) = @ARG;
    open my $fh, '<:raw', $path or croak "Cannot read $path: $OS_ERROR";
    local $INPUT_RECORD_SEPARATOR = undef;
    my $body = <$fh>;
    close $fh or croak "Cannot close $path: $OS_ERROR";
    return $body;
}

sub _write_text {
    my ( $path, $body ) = @ARG;
    open my $fh, '>:raw', $path or croak "Cannot write $path: $OS_ERROR";
    print {$fh} $body or croak "Cannot write $path: $OS_ERROR";
    close $fh         or croak "Cannot close $path: $OS_ERROR";
    return;
}

sub _read_lock_entry {
    my ( $root, $id ) = @ARG;
    my $path = File::Spec->catfile( $root, 'native-lock.json' );
    open my $fh, '<:raw', $path or croak "Cannot read $path: $OS_ERROR";
    local $INPUT_RECORD_SEPARATOR = undef;
    my $body = <$fh>;
    close $fh or croak "Cannot close $path: $OS_ERROR";
    my $lock = eval { decode_json($body) }
        or croak "Invalid native lock $path: $EVAL_ERROR";
    if ( !( ref $lock->{libraries} eq 'ARRAY' ) ) {
        croak 'Native lock needs a libraries array';
    }
    my @matches = grep { ref $ARG eq 'HASH' && ( $ARG->{id} // q{} ) eq $id }
        @{ $lock->{libraries} };
    if ( !( @matches == 1 ) ) {
        croak "Native lock needs exactly one $id entry";
    }
    my $entry = $matches[0];

    for my $key (qw(id version archive architecture provider sha256 url)) {
        if ( !( defined $entry->{$key} ) ) {
            croak "Missing $key for $id in native lock";
        }
    }
    if ( !( $entry->{architecture} eq 'x64' ) ) {
        croak "$id source must target x64";
    }
    if ( !( $entry->{sha256} =~ /\A[[:xdigit:]]{64}\z/xms ) ) {
        croak "Invalid $id SHA-256";
    }
    if ( !( $entry->{archive} =~ /\A[[:alnum:]_.-]+\z/xms ) ) {
        croak "Unsafe $id archive name";
    }
    if ( !( $entry->{url} =~ m{\Ahttps://}xms ) ) {
        croak "Unpinned $id source URL";
    }
    return $entry;
}

sub _cached_archive {
    my ( $entry, $cache, $arg ) = @ARG;
    my $archive = File::Spec->catfile( $cache, $entry->{archive} );
    if ( -f $archive ) {
        _check_hash( $archive, $entry->{sha256} );
        return $archive;
    }
    my $temp = "$archive.$PID";
    if ( -e $temp ) {
        unlink $temp;
    }
    my $script
        = q{$}
        . q{ErrorActionPreference = 'Stop'; } . q{$}
        . q{ProgressPreference = 'SilentlyContinue'; }
        . 'Invoke-WebRequest -UseBasicParsing -Uri '
        . _ps_quote( $entry->{url} )
        . ' -OutFile '
        . _ps_quote($temp);
    my $encoded = encode_base64( encode( 'UTF-16LE', $script ), q{} );
    eval {
        $arg->{run}->(
            $arg->{root}, 'powershell.exe', '-NoProfile', '-NonInteractive',
            '-EncodedCommand', $encoded
        );
        _check_hash( $temp, $entry->{sha256} );
        rename $temp, $archive or croak "Cannot cache $archive: $OS_ERROR";
    } or do {
        my $error = $EVAL_ERROR;
        if ( -f $temp ) {
            unlink $temp;
        }
        croak $error;
    };
    return $archive;
}

sub _ps_quote {
    my ($value) = @ARG;
    $value =~ s/'/''/gxms;
    return "'$value'";
}

sub _check_hash {
    my ( $path, $wanted ) = @ARG;
    open my $fh, '<:raw', $path or croak "Cannot read $path: $OS_ERROR";
    my $got = Digest::SHA->new(SHA256_BITS)->addfile($fh)->hexdigest;
    close $fh or croak "Cannot close $path: $OS_ERROR";
    if ( !( $got eq $wanted ) ) {
        croak "SHA-256 mismatch for $path: expected $wanted, got $got";
    }
    return;
}

sub _extract_source {
    my ( $archive, $target, $root ) = @ARG;
    my $tar = Archive::Tar->new( $archive, 1 )
        or croak "Cannot read native math source archive $archive";
    for my $item ( $tar->get_files ) {
        my $name = $item->full_path;
        if (   $name =~ m{\A[/\\]}xms
            || $name =~ m{[\\]}xms
            || $name =~ m{\A[[:alpha:]]:}xms
            || $name =~ m{(?:\A|/)[.][.](?:/|\z)}xms )
        {
            croak "Unsafe entry $name in $archive";
        }
        if ( !( $name eq $root || index( $name, "$root/" ) == 0 ) ) {
            croak "Unexpected native math archive entry $name";
        }
        if ( $item->is_symlink || $item->is_hardlink ) {
            croak "Unsafe link $name in $archive";
        }
    }
    my $before = getcwd();
    chdir $target or croak "Cannot enter $target: $OS_ERROR";
    my $okay  = eval { $tar->extract or croak "Cannot extract $archive"; 1 };
    my $error = $EVAL_ERROR;
    chdir $before or croak "Cannot return to $before: $OS_ERROR";
    if ( !($okay) ) {
        croak $error;
    }
    my $source = File::Spec->catdir( $target, $root );
    if ( !( -d $source ) ) {
        croak "Native math archive did not create $source";
    }
    return $source;
}

sub _check_math_prefix {
    my ( $prefix, $kind ) = @ARG;
    my @libraries
        = $kind eq 'gmp'  ? qw(gmp)
        : $kind eq 'mpfr' ? qw(gmp mpfr)
        : $kind eq 'mpc'  ? qw(gmp mpfr mpc)
        :                   croak "Unsupported native math kind $kind";
    for my $library (@libraries) {
        for my $name ( "include/$library.h", "lib/$library.lib",
            "bin/$runtime_dll{$library}" )
        {
            my $path = File::Spec->catfile( $prefix, split m{/}xms, $name );
            if ( !( -s $path ) ) {
                croak "Missing $kind build file $path";
            }
        }
    }
    return;
}

sub _copy_required {
    my ( $source, $dest ) = @ARG;
    if ( !( -s $source ) ) {
        croak "Missing native math file $source";
    }
    if ( -f $dest && compare( $source, $dest ) == 0 ) {
        return;
    }
    if ( -e $dest ) {
        chmod WRITABLE_FILE_MODE, $dest
            or croak "Cannot make $dest writable: $OS_ERROR";
    }
    copy( $source, $dest ) or croak "Cannot copy $source to $dest: $OS_ERROR";
    if ( !( compare( $source, $dest ) == 0 ) ) {
        croak "Native math copy differs from source: $dest";
    }
    return;
}

sub _remove_owned_tree {
    my ( $tree, $work ) = @ARG;
    if ( !( -d $tree ) ) {
        return;
    }
    my $work_path = abs_path($work);
    my $tree_path = abs_path($tree);
    if ( !( defined $work_path && defined $tree_path ) ) {
        croak "Cannot resolve native math work directory $tree";
    }
    $work_path =~ tr{\\}{/};
    $tree_path =~ tr{\\}{/};
    if ( !( index( lc $tree_path, lc( $work_path . q{/} ) ) == 0 ) ) {
        croak
            "Refusing to remove path outside native math work directory: $tree";
    }
    remove_tree($tree);
    if ( -e $tree ) {
        croak "Cannot remove $tree";
    }
    return;
}

1;
