package PerlMsvc::Build::Native;

use strict;
use warnings;
use English qw(-no_match_vars);
sub SHA256_BITS ()               { return 256; }
sub SHARED_WRITABLE_FILE_MODE () { return oct '666'; }
sub AT_SIGN ()                   { return q{@}; }
sub BACKSLASH ()                 { return q{\\}; }
our $VERSION = '0.1.0';

use Archive::Tar          ();
use Carp                  qw(croak);
use Cwd                   qw(abs_path getcwd);
use Digest::SHA           ();
use Encode                qw(encode);
use Exporter              qw(import);
use File::Basename        qw(dirname);
use File::Copy            qw(copy);
use File::Find            qw(find);
use File::Path            qw(make_path remove_tree);
use File::Spec            ();
use JSON::PP              qw(decode_json);
use MIME::Base64          qw(encode_base64);
use PerlMsvc::Build::Util qw(capture copy_tree run_in);

our @EXPORT_OK = qw(prepare_for_entry bundle_for_entry);

my %prepared;
my %preparers = (
    'berkeley-db' => \&_prepare_berkeley_db,
    xz            => \&_prepare_xz,
    libxml2       => \&_prepare_libxml2,
    libxslt       => \&_prepare_libxslt,
    libssh2       => \&_prepare_libssh2,
);

sub prepare_for_entry {
    my (%arg) = @ARG;
    for my $key (qw(root out stage entry target_perl openssl_prefix run)) {
        if ( !( defined $arg{$key} ) ) {
            croak "Missing $key for native CPAN build";
        }
    }
    if ( !( ref $arg{run} eq 'CODE' ) ) {
        croak 'run must be a code reference';
    }
    if ( !( ref $arg{entry} eq 'HASH' ) ) {
        croak 'Invalid CPAN entry for native build';
    }
    my $kind    = $arg{entry}{native} // croak 'Missing native kind';
    my $prepare = $preparers{$kind}
        or croak "Unsupported native kind $kind";

    my $work   = File::Spec->catdir( $arg{out}, 'work', 'native' );
    my $prefix = File::Spec->catdir( $work,     $kind );
    my $key    = join q{|}, $kind, File::Spec->rel2abs( $arg{stage} );
    if ( !( $prepared{$key} ) ) {
        $prepare->( \%arg, $work, $prefix );
        $prepared{$key} = 1;
    }
    if ( $kind eq 'libxml2' ) {
        _check_libxml2($prefix);
        return _xml2_options( $prefix, $arg{entry} );
    }
    if ( $kind eq 'libxslt' ) {
        _check_libxslt($prefix);
        return _xslt_options( $prefix, \%arg );
    }
    if ( $kind eq 'libssh2' ) {
        _check_libssh2($prefix);
        return _ssh2_options( $prefix, \%arg );
    }
    if ( $kind eq 'xz' ) {
        _check_xz($prefix);
        return {
            prefix => $prefix,
            env    => {
                LIBLZMA_INCLUDE => File::Spec->catdir( $prefix, 'include' ),
                LIBLZMA_LIB     => File::Spec->catdir( $prefix, 'lib' ),
                PATH            => File::Spec->catdir( $prefix, 'bin' ) . q{;}
                    . ( $ENV{PATH} // q{} ),
            },
            unset_env     => [],
            makefile_args => [],
        };
    }
    _check_berkeley_db($prefix);
    my $include = File::Spec->catdir( $prefix, 'include' );
    my $lib     = File::Spec->catdir( $prefix, 'lib' );
    my $bin     = File::Spec->catdir( $prefix, 'bin' );
    return {
        prefix => $prefix,
        env    => {
            BERKELEYDB_INCLUDE => $include,
            BERKELEYDB_LIB     => $lib,
            BERKELEYDB_NAME    => '-llibdb53',
            DB_FILE_INCLUDE    => $include,
            DB_FILE_LIB        => $lib,
            DB_FILE_NAME       => '-llibdb53',
            PATH               => $bin . q{;} . ( $ENV{PATH} // q{} ),
        },
        unset_env     => [],
        makefile_args => [],
    };
}

sub bundle_for_entry {
    my (%arg) = @ARG;
    for my $key (qw(stage entry prefix)) {
        if ( !( defined $arg{$key} ) ) {
            croak "Missing $key for native DLL bundling";
        }
    }
    if ( !( ref $arg{entry} eq 'HASH' ) ) {
        croak 'Invalid CPAN entry for native DLL bundling';
    }
    my $kind = $arg{entry}{native} // croak 'Missing native kind';
    if ( !( $preparers{$kind} ) ) {
        croak "Unsupported native kind $kind";
    }
    if ( $kind eq 'xz' ) {
        return _bundle_xz(%arg);
    }
    if ( $kind eq 'libxml2' || $kind eq 'libxslt' ) {
        return _bundle_xml(%arg);
    }
    if ( $kind eq 'libssh2' ) {
        return _bundle_ssh2(%arg);
    }
    _check_berkeley_db( $arg{prefix} );
    my $name = $arg{entry}{name} // croak 'Missing CPAN distribution name';
    my $module
        = $name =~ /\ADB_File-/xms    ? 'DB_File'
        : $name =~ /\ABerkeleyDB-/xms ? 'BerkeleyDB'
        :         croak "No Berkeley DB XS mapping for $name";
    my @xs;
    find(
        {   no_chdir => 1,
            wanted   => sub {
                if ( !( -f $File::Find::name ) ) {
                    return;
                }
                if ( $File::Find::name
                    =~ m{[\\/]auto[\\/]\Q$module\E[\\/]\Q$module\E[.]dll\z}ixms
                    )
                {
                    push @xs, $File::Find::name;
                }
            }
        },
        $arg{stage}
    );
    if ( !( @xs == 1 ) ) {
        croak "Expected one $module XS DLL, found " . scalar @xs;
    }
    my $source = File::Spec->catfile( $arg{prefix}, 'bin', 'libdb53.dll' );
    my $dest   = File::Spec->catfile( dirname( $xs[0] ), 'libdb53.dll' );
    _copy_required( $source, $dest );
    return $dest;
}

sub _bundle_xz {
    my (%arg) = @ARG;
    _check_xz( $arg{prefix} );
    my $name = $arg{entry}{name} // croak 'Missing CPAN distribution name';
    if ( !( $name =~ /\ACompress-Raw-Lzma-/xms ) ) {
        croak "No liblzma XS mapping for $name";
    }
    my @xs;
    find(
        {   no_chdir => 1,
            wanted   => sub {
                if ( !( -f $File::Find::name ) ) {
                    return;
                }
                if ( $File::Find::name
                    =~ m{[\\/]auto[\\/]Compress[\\/]Raw[\\/]Lzma[\\/]Lzma[.]dll\z}ixms
                    )
                {
                    push @xs, $File::Find::name;
                }
            }
        },
        $arg{stage}
    );
    if ( !( @xs == 1 ) ) {
        croak 'Expected one Compress::Raw::Lzma XS DLL, found ' . scalar @xs;
    }
    my $source = File::Spec->catfile( $arg{prefix}, 'bin', 'liblzma.dll' );
    my $dest   = File::Spec->catfile( dirname( $xs[0] ), 'liblzma.dll' );
    _copy_required( $source, $dest );
    return $dest;
}

sub _xml2_options {
    my ( $prefix, $entry ) = @ARG;
    my $name = $entry->{name} // croak 'Missing CPAN distribution name';
    if ( !( $name =~ /\A(?:Alien-Libxml2|XML-LibXML)-/xms ) ) {
        croak "No libxml2 build mapping for $name";
    }
    my $bin = File::Spec->catdir( $prefix, 'bin' );
    my $pkg = File::Spec->catdir( $prefix, 'lib', 'pkgconfig' );
    return {
        prefix => $prefix,
        env    => {
            PATH            => $bin . q{;} . ( $ENV{PATH}            // q{} ),
            PKG_CONFIG_PATH => $pkg . q{;} . ( $ENV{PKG_CONFIG_PATH} // q{} ),
            PERL_MSVC_LIBXML2_DLL =>
                File::Spec->catfile( $bin, 'libxml2.dll' ),
        },
        unset_env     => [qw(VCPKG_ROOT VCPKG_DEFAULT_TRIPLET)],
        makefile_args => [],
    };
}

sub _xslt_options {
    my ( $prefix, $arg ) = @ARG;
    my $name = $arg->{entry}{name} // croak 'Missing CPAN distribution name';
    if ( !( $name =~ /\AXML-LibXSLT-/xms ) ) {
        croak "No libxslt build mapping for $name";
    }
    my $xml = File::Spec->catdir( $arg->{out}, 'work', 'native', 'libxml2' );
    _check_libxml2($xml);
    my $inc = join q{ },
        '-I' . File::Spec->catdir( $prefix, 'include' ),
        '-I' . File::Spec->catdir( $xml, 'include', 'libxml2' );
    my $libs = join q{ },
        '-L' . File::Spec->catdir( $prefix, 'lib' ),
        '-L' . File::Spec->catdir( $xml,    'lib' ),
        '-llibxslt', '-llibexslt', '-llibxml2', '-lzlib';
    return {
        prefix => $prefix,
        env    => {
            PATH => join( q{;},
                File::Spec->catdir( $prefix, 'bin' ),
                File::Spec->catdir( $xml,    'bin' ),
                ( $ENV{PATH} // q{} ) ),
        },
        unset_env     => [],
        makefile_args => [ "INC=$inc", "LIBS=$libs" ],
    };
}

sub _ssh2_options {
    my ( $prefix, $arg ) = @ARG;
    my $name = $arg->{entry}{name} // croak 'Missing CPAN distribution name';
    if ( !( $name =~ /\ANet-SSH2-/xms ) ) {
        croak "No libssh2 build mapping for $name";
    }
    my $staged
        = File::Spec->catdir( $arg->{stage}, 'site', 'native', 'libssh2' );
    return {
        prefix => $prefix,
        env    => {
            PATH => File::Spec->catdir( $prefix, 'bin' ) . q{;}
                . ( $ENV{PATH} // q{} ),
        },
        unset_env     => [qw(LIBSSH2_INC LIBSSH2_LIB LIBSSH2_LDARGS)],
        makefile_args => [
            'inc=' . File::Spec->catdir( $staged, 'include' ),
            'lib=' . File::Spec->catdir( $staged, 'lib' ),
        ],
    };
}

sub _bundle_ssh2 {
    my (%arg) = @ARG;
    _check_libssh2( $arg{prefix} );
    my $name = $arg{entry}{name} // croak 'Missing CPAN distribution name';
    if ( !( $name =~ /\ANet-SSH2-/xms ) ) {
        croak "No libssh2 XS mapping for $name";
    }
    my @xs;
    find(
        {   no_chdir => 1,
            wanted   => sub {
                if ( !( -f $File::Find::name ) ) {
                    return;
                }
                if ( $File::Find::name
                    =~ m{[\\/]auto[\\/]Net[\\/]SSH2[\\/]SSH2[.]dll\z}ixms )
                {
                    push @xs, $File::Find::name;
                }
            }
        },
        $arg{stage}
    );
    if ( !( @xs == 1 ) ) {
        croak 'Expected one Net::SSH2 XS DLL, found ' . scalar @xs;
    }
    my $dest_dir = dirname( $xs[0] );
    for my $name (qw(libssh2.dll libcrypto-3-x64.dll)) {
        _copy_required(
            File::Spec->catfile( $arg{prefix}, 'bin', $name ),
            File::Spec->catfile( $dest_dir,    $name )
        );
    }
    return $dest_dir;
}

sub _bundle_xml {
    my (%arg) = @ARG;
    my $name  = $arg{entry}{name} // croak 'Missing CPAN distribution name';
    my $kind  = $arg{entry}{native};
    if ( $name =~ /\AAlien-Libxml2-/xms && $kind eq 'libxml2' ) {
        return _patch_alien_libxml2(%arg);
    }
    my $module
        = $name =~ /\AXML-LibXML-/xms  ? 'LibXML'
        : $name =~ /\AXML-LibXSLT-/xms ? 'LibXSLT'
        :                                croak "No XML XS mapping for $name";
    my $xs_name = $module eq 'LibXSLT' ? 'LibXSLT.xs' : 'LibXML';
    my @xs;
    find(
        {   no_chdir => 1,
            wanted   => sub {
                if ( !( -f $File::Find::name ) ) {
                    return;
                }
                if ( $File::Find::name
                    =~ m{[\\/]auto[\\/]XML[\\/]\Q$module\E[\\/]\Q$xs_name\E[.]dll\z}ixms
                    )
                {
                    push @xs, $File::Find::name;
                }
            }
        },
        $arg{stage}
    );
    if ( !( @xs == 1 ) ) {
        croak "Expected one XML::$module XS DLL, found " . scalar @xs;
    }
    my $xml
        = $kind eq 'libxml2'
        ? $arg{prefix}
        : File::Spec->catdir( dirname( dirname( $arg{prefix} ) ),
        'native', 'libxml2' );
    _check_libxml2($xml);
    my @sources = ( File::Spec->catfile( $xml, 'bin', 'libxml2.dll' ) );
    if ( $kind eq 'libxslt' ) {
        _check_libxslt( $arg{prefix} );
        push @sources,
            File::Spec->catfile( $arg{prefix}, 'bin', 'libxslt.dll' ),
            File::Spec->catfile( $arg{prefix}, 'bin', 'libexslt.dll' );
    }
    for my $source (@sources) {
        my ($filename) = $source =~ m{([^\\/]+)\z}xms;
        my $dest = File::Spec->catfile( dirname( $xs[0] ), $filename );
        _copy_required( $source, $dest );
    }
    return dirname( $xs[0] );
}

sub _patch_alien_libxml2 {
    my (%arg) = @ARG;
    my $module = File::Spec->catfile( $arg{stage}, 'site', 'lib',
        'Alien', 'Libxml2.pm' );
    if ( !( -s $module ) ) {
        croak "Missing Alien::Libxml2 module $module";
    }
    open my $fh, '<:raw', $module or croak "Cannot read $module: $OS_ERROR";
    local $INPUT_RECORD_SEPARATOR = undef;
    my $body = <$fh>;
    close $fh or croak "Cannot close $module: $OS_ERROR";
    if ( !( $body =~ /sub\s+_msvc_native_prefix\b/xms ) ) {
        my $root
            = dirname( dirname( dirname( dirname( $arg{prefix} ) ) ) );
        my $patch = File::Spec->catfile( $root, 'patches',
            'Alien-Libxml2-0.20-relocatable.patch' );
        if ( !( -s $patch ) ) {
            croak "Missing Alien::Libxml2 relocation patch $patch";
        }
        my $relative = File::Spec->abs2rel(
            File::Spec->catdir( $arg{stage}, 'site', 'lib' ), $root );
        $relative =~ tr{\\}{/};
        local $ENV{GIT_CONFIG_COUNT} = 0;
        run_in( $root, 'git', 'apply', '--check',
            "--directory=$relative", $patch );
        run_in( $root, 'git', 'apply', "--directory=$relative", $patch );
    }
    _sanitize_alien_xml_metadata(%arg);
    return $module;
}

sub _sanitize_alien_xml_metadata {
    my (%arg) = @ARG;
    my $path = File::Spec->catfile(
        $arg{stage}, 'site', 'lib',           'auto',
        'share',     'dist', 'Alien-Libxml2', '_alien',
        'alien.json'
    );
    open my $in, '<:raw', $path or croak "Cannot read $path: $OS_ERROR";
    local $INPUT_RECORD_SEPARATOR = undef;
    my $body = <$in>;
    close $in or croak "Cannot close $path: $OS_ERROR";
    my $data = eval { decode_json($body) }
        or croak "Invalid Alien::Libxml2 metadata $path: $EVAL_ERROR";
    if (!(     ( $data->{install_type} // q{} ) eq 'system'
            && ( $data->{version} // q{} ) =~ /\A2[.]14[.]6\s*\z/xms
        )
        )
    {
        croak 'Alien::Libxml2 did not select the pinned system library';
    }

    if (   ( $data->{cflags} // q{} ) ne q{}
        || ( $data->{libs} // q{} ) ne q{} )
    {
        my $prefix = lc _cmake_path( $arg{prefix} );
        for my $key (qw(cflags libs)) {
            my $value = lc _cmake_path( $data->{$key} // q{} );
            if ( index( $value, $prefix ) < 0 ) {
                croak "Alien::Libxml2 $key uses a different library";
            }
        }
    }
    for my $key (qw(cflags cflags_static libs libs_static prefix)) {
        $data->{$key} = q{};
    }
    if ( ref $data->{legacy} eq 'HASH' ) {
        $data->{legacy}{original_prefix} = q{};
    }
    chmod SHARED_WRITABLE_FILE_MODE, $path
        or croak "Cannot make $path writable: $OS_ERROR";
    my $encoder = JSON::PP->new;
    $encoder->canonical;
    $encoder->pretty;
    open my $out, '>:raw', $path or croak "Cannot write $path: $OS_ERROR";
    print {$out} $encoder->encode($data)
        or croak "Cannot write $path: $OS_ERROR";
    close $out or croak "Cannot close $path: $OS_ERROR";
    return;
}

sub _prepare_berkeley_db {
    my ( $arg, $work, $prefix ) = @ARG;
    my $lock_file = File::Spec->catfile( $arg->{root}, 'native-lock.json' );
    my $entry     = _read_berkeley_db_entry($lock_file);
    my $cache     = File::Spec->catdir( $arg->{out}, 'native-cache' );
    make_path( $work, $cache );
    my $archive = _cached_archive( $entry, $cache, $arg );
    _remove_owned_tree( $prefix, $work );
    my $source_dir = File::Spec->catdir( $prefix, 'source' );
    make_path($source_dir);
    my $source
        = _extract_source( $archive, $source_dir, 'db-' . $entry->{version} );
    _patch_berkeley_db( $source, $arg );
    my $project = File::Spec->catdir( $source, 'build_windows', 'VS10' );
    $arg->{run}->(
        $project,                   'msbuild', 'db.vcxproj', '/nologo',
        '/p:Configuration=Release', '/p:Platform=x64',
        '/p:PlatformToolset=v145',  '/m'
    );

    my $build
        = File::Spec->catdir( $source, 'build_windows', 'x64', 'Release' );
    my $include = File::Spec->catdir( $prefix, 'include' );
    my $lib     = File::Spec->catdir( $prefix, 'lib' );
    my $bin     = File::Spec->catdir( $prefix, 'bin' );
    make_path( $include, $lib, $bin );
    _copy_required( File::Spec->catfile( $source, 'build_windows', 'db.h' ),
        File::Spec->catfile( $include, 'db.h' ) );
    _copy_required(
        File::Spec->catfile( $build, 'libdb53.lib' ),
        File::Spec->catfile( $lib,   'libdb53.lib' )
    );
    _copy_required(
        File::Spec->catfile( $build, 'libdb53.dll' ),
        File::Spec->catfile( $bin,   'libdb53.dll' )
    );
    _check_berkeley_db($prefix);
    _stage_native_development( $prefix, $arg->{stage}, 'berkeley-db',
        [qw(libdb53.lib)], [qw(libdb53.dll)] );

    my $licenses = File::Spec->catdir( $arg->{stage}, 'licenses',
        'native', 'berkeley-db' );
    make_path($licenses);
    _copy_required(
        File::Spec->catfile( $source,   'LICENSE' ),
        File::Spec->catfile( $licenses, 'LICENSE' )
    );
    _copy_required(
        $lock_file,
        File::Spec->catfile(
            $arg->{stage}, 'licenses', 'native', 'lock.json'
        )
    );
    return;
}

sub _prepare_xz {
    my ( $arg, $work, $prefix ) = @ARG;
    my $lock_file = File::Spec->catfile( $arg->{root}, 'native-lock.json' );
    my $entry     = _read_xz_entry($lock_file);
    my $cache     = File::Spec->catdir( $arg->{out}, 'native-cache' );
    make_path( $work, $cache );
    my $archive = _cached_archive( $entry, $cache, $arg );
    _remove_owned_tree( $prefix, $work );
    my $source_dir = File::Spec->catdir( $prefix, 'source' );
    make_path($source_dir);
    my $source
        = _extract_source( $archive, $source_dir, 'xz-' . $entry->{version} );
    my $build = File::Spec->catdir( $prefix, 'build' );
    my @cmake = (
        'cmake',                  '-S',
        $source,                  '-B',
        $build,                   '-G',
        'NMake Makefiles',        '-DCMAKE_BUILD_TYPE=Release',
        '-DBUILD_SHARED_LIBS=ON', '-DXZ_NLS=OFF',
        '-DXZ_TOOL_XZ=OFF',       '-DXZ_TOOL_XZDEC=OFF',
        '-DXZ_TOOL_LZMADEC=OFF',  '-DXZ_TOOL_LZMAINFO=OFF',
        '-DXZ_DOC=OFF',           '-DCMAKE_INSTALL_PREFIX=' . $prefix,
    );
    $arg->{run}->( $arg->{root}, @cmake );
    $arg->{run}
        ->( $arg->{root}, 'cmake', '--build', $build, '--target', 'liblzma' );

    for my $component (qw(liblzma_Runtime liblzma_Development)) {
        $arg->{run}->(
            $arg->{root},  'cmake', '--install', $build,
            '--component', $component
        );
    }
    _check_xz($prefix);
    _stage_native_development( $prefix, $arg->{stage}, 'xz',
        [qw(lzma.lib)], [qw(liblzma.dll)] );

    my $licenses
        = File::Spec->catdir( $arg->{stage}, 'licenses', 'native', 'xz' );
    make_path($licenses);
    for my $name (
        qw(COPYING COPYING.0BSD COPYING.GPLv2 COPYING.GPLv3 COPYING.LGPLv2.1))
    {
        _copy_required(
            File::Spec->catfile( $source,   $name ),
            File::Spec->catfile( $licenses, $name )
        );
    }
    _copy_required(
        $lock_file,
        File::Spec->catfile(
            $arg->{stage}, 'licenses', 'native', 'lock.json'
        )
    );
    return;
}

sub _prepare_libxml2 {
    my ( $arg, $work, $prefix ) = @ARG;
    my $lock_file = File::Spec->catfile( $arg->{root}, 'native-lock.json' );
    my $entry = _read_gnome_entry( $lock_file, 'libxml2', '2.14.6', '2.14' );
    my $zlib  = File::Spec->catdir( $work, 'zlib' );
    for my $name (qw(include/zlib.h lib/zlib.lib)) {
        my $file = File::Spec->catfile( $zlib, split m{/}xms, $name );
        if ( !( -s $file ) ) {
            croak "Missing libxml2 build dependency $file";
        }
    }
    my $cache = File::Spec->catdir( $arg->{out}, 'native-cache' );
    make_path( $work, $cache );
    my $archive = _cached_archive( $entry, $cache, $arg );
    _remove_owned_tree( $prefix, $work );
    my $source_dir = File::Spec->catdir( $prefix, 'source' );
    make_path($source_dir);
    my $source
        = _extract_xz_source( $archive, $source_dir,
        'libxml2-' . $entry->{version},
        $arg->{run} );
    my $build = File::Spec->catdir( $prefix, 'build' );
    $arg->{run}->(
        $arg->{root},
        'cmake',
        '-S',
        $source,
        '-B',
        $build,
        '-G',
        'NMake Makefiles',
        '-DCMAKE_BUILD_TYPE=Release',
        '-DBUILD_SHARED_LIBS=ON',
        '-DLIBXML2_WITH_PYTHON=OFF',
        '-DLIBXML2_WITH_TESTS=OFF',
        '-DLIBXML2_WITH_PROGRAMS=OFF',
        '-DLIBXML2_WITH_ICONV=OFF',
        '-DLIBXML2_WITH_LZMA=OFF',
        '-DLIBXML2_WITH_LEGACY=ON',
        '-DLIBXML2_WITH_ZLIB=ON',
        '-DZLIB_LIBRARY='
            . _cmake_path( File::Spec->catfile( $zlib, 'lib', 'zlib.lib' ) ),
        '-DZLIB_INCLUDE_DIR='
            . _cmake_path( File::Spec->catdir( $zlib, 'include' ) ),
        '-DCMAKE_INSTALL_PREFIX=' . _cmake_path($prefix),
    );
    $arg->{run}
        ->( $arg->{root}, 'cmake', '--build', $build, '--target', 'LibXml2' );
    $arg->{run}->( $arg->{root}, 'cmake', '--install', $build );
    _write_xml2_config( File::Spec->catdir( $prefix, 'bin' ),
        $entry->{version} );
    _check_libxml2($prefix);
    _stage_native_development( $prefix, $arg->{stage}, 'libxml2',
        [qw(libxml2.lib)], [qw(libxml2.dll xml2-config.bat)] );
    _stage_gnome_license( $source, $arg->{stage}, 'libxml2', $lock_file );
    return;
}

sub _prepare_libxslt {
    my ( $arg, $work, $prefix ) = @ARG;
    prepare_for_entry( %{$arg},
        entry => { name => 'XML-LibXML-2.0213', native => 'libxml2' }, );
    my $lock_file = File::Spec->catfile( $arg->{root}, 'native-lock.json' );
    my $entry = _read_gnome_entry( $lock_file, 'libxslt', '1.1.43', '1.1' );
    my $cache = File::Spec->catdir( $arg->{out}, 'native-cache' );
    make_path( $work, $cache );
    my $archive = _cached_archive( $entry, $cache, $arg );
    _remove_owned_tree( $prefix, $work );
    my $source_dir = File::Spec->catdir( $prefix, 'source' );
    make_path($source_dir);
    my $source
        = _extract_xz_source( $archive, $source_dir,
        'libxslt-' . $entry->{version},
        $arg->{run} );
    my $build = File::Spec->catdir( $prefix, 'build' );
    my $xml   = File::Spec->catdir( $work,   'libxml2' );
    _check_libxml2($xml);
    $arg->{run}->(
        $arg->{root},
        'cmake',
        '-S',
        $source,
        '-B',
        $build,
        '-G',
        'NMake Makefiles',
        '-DCMAKE_BUILD_TYPE=Release',
        '-DBUILD_SHARED_LIBS=ON',
        '-DLIBXSLT_WITH_PROGRAMS=OFF',
        '-DLIBXSLT_WITH_PYTHON=OFF',
        '-DLIBXSLT_WITH_TESTS=OFF',
        '-DCMAKE_PREFIX_PATH=' . _cmake_path($xml),
        '-DCMAKE_INSTALL_PREFIX=' . _cmake_path($prefix),
    );
    $arg->{run}->(
        $arg->{root}, 'cmake',   '--build', $build,
        '--target',   'LibXslt', 'LibExslt'
    );
    $arg->{run}->( $arg->{root}, 'cmake', '--install', $build );
    _copy_required(
        File::Spec->catfile( $work,   'zlib', 'lib', 'zlib.lib' ),
        File::Spec->catfile( $prefix, 'lib',  'zlib.lib' )
    );
    _check_libxslt($prefix);
    _stage_native_development(
        $prefix, $arg->{stage}, 'libxslt',
        [qw(libxslt.lib libexslt.lib zlib.lib)],
        [qw(libxslt.dll libexslt.dll)]
    );
    _stage_gnome_license( $source, $arg->{stage}, 'libxslt', $lock_file );
    return;
}

sub _prepare_libssh2 {
    my ( $arg, $work, $prefix ) = @ARG;
    my $lock_file = File::Spec->catfile( $arg->{root}, 'native-lock.json' );
    my $entry     = _read_libssh2_entry($lock_file);
    my $zlib      = File::Spec->catdir( $work, 'zlib' );
    for my $name (qw(include/zlib.h lib/zlib.lib)) {
        my $file = File::Spec->catfile( $zlib, split m{/}xms, $name );
        if ( !( -s $file ) ) {
            croak "Missing libssh2 build dependency $file";
        }
    }
    my $openssl = $arg->{openssl_prefix};
    for my $name (
        qw(include/openssl/crypto.h lib/libssl.lib lib/libcrypto.lib bin/libcrypto-3-x64.dll)
        )
    {
        my $file = File::Spec->catfile( $openssl, split m{/}xms, $name );
        if ( !( -s $file ) ) {
            croak "Missing libssh2 build dependency $file";
        }
    }
    my $cache = File::Spec->catdir( $arg->{out}, 'native-cache' );
    make_path( $work, $cache );
    my $archive = _cached_archive( $entry, $cache, $arg );
    _remove_owned_tree( $prefix, $work );
    my $source_dir = File::Spec->catdir( $prefix, 'source' );
    make_path($source_dir);
    my $source = _extract_source( $archive, $source_dir,
        'libssh2-' . $entry->{version} );
    my $build = File::Spec->catdir( $prefix, 'build' );
    $arg->{run}->(
        $arg->{root},
        'cmake',
        '-S',
        $source,
        '-B',
        $build,
        '-G',
        'NMake Makefiles',
        '-DCMAKE_BUILD_TYPE=Release',
        '-DBUILD_STATIC_LIBS=OFF',
        '-DBUILD_SHARED_LIBS=ON',
        '-DBUILD_EXAMPLES=OFF',
        '-DBUILD_TESTING=OFF',
        '-DCRYPTO_BACKEND=OpenSSL',
        '-DOPENSSL_ROOT_DIR=' . _cmake_path($openssl),
        '-DZLIB_LIBRARY='
            . _cmake_path( File::Spec->catfile( $zlib, 'lib', 'zlib.lib' ) ),
        '-DZLIB_INCLUDE_DIR='
            . _cmake_path( File::Spec->catdir( $zlib, 'include' ) ),
        '-DCMAKE_INSTALL_PREFIX=' . _cmake_path($prefix),
    );
    $arg->{run}->(
        $arg->{root}, 'cmake', '--build', $build,
        '--target',   'libssh2_shared'
    );
    $arg->{run}->( $arg->{root}, 'cmake', '--install', $build );
    copy_tree(
        File::Spec->catdir( $openssl, 'include', 'openssl' ),
        File::Spec->catdir( $prefix,  'include', 'openssl' )
    );
    my $lib = File::Spec->catdir( $prefix, 'lib' );
    _copy_required(
        File::Spec->catfile( $lib, 'libssh2.lib' ),
        File::Spec->catfile( $lib, 'ssh2.lib' )
    );
    _copy_required( File::Spec->catfile( $zlib, 'lib', 'zlib.lib' ),
        File::Spec->catfile( $lib, 'z.lib' ) );

    for my $name (qw(ssl crypto)) {
        _copy_required(
            File::Spec->catfile( $openssl, 'lib', "lib$name.lib" ),
            File::Spec->catfile( $lib,     "$name.lib" ) );
    }
    _copy_required(
        File::Spec->catfile( $openssl, 'bin', 'libcrypto-3-x64.dll' ),
        File::Spec->catfile( $prefix,  'bin', 'libcrypto-3-x64.dll' )
    );
    _check_libssh2($prefix);
    _stage_native_development(
        $prefix, $arg->{stage}, 'libssh2',
        [qw(libssh2.lib ssh2.lib z.lib ssl.lib crypto.lib)],
        [qw(libssh2.dll libcrypto-3-x64.dll)]
    );
    my $licenses = File::Spec->catdir( $arg->{stage}, 'licenses',
        'native', 'libssh2' );
    make_path($licenses);
    _copy_required(
        File::Spec->catfile( $source,   'COPYING' ),
        File::Spec->catfile( $licenses, 'COPYING' )
    );
    _copy_required(
        $lock_file,
        File::Spec->catfile(
            $arg->{stage}, 'licenses', 'native', 'lock.json'
        )
    );
    return;
}

sub _patch_berkeley_db {
    my ( $source, $arg ) = @ARG;
    my $patch = File::Spec->catfile( $arg->{root}, 'patches',
        'berkeley-db-5.3.28-msvc-v145.patch' );
    if ( !( -s $patch ) ) {
        croak "Missing Berkeley DB MSVC patch $patch";
    }
    my $relative = File::Spec->abs2rel( $source, $arg->{root} );
    $relative =~ tr{\\}{/};
    local $ENV{GIT_CONFIG_COUNT} = 0;
    $arg->{run}->(
        $arg->{root},            'git', 'apply', '--check',
        "--directory=$relative", $patch
    );
    $arg->{run}
        ->( $arg->{root}, 'git', 'apply', "--directory=$relative", $patch );
    return;
}

sub _read_berkeley_db_entry {
    my ($path) = @ARG;
    open my $fh, '<:raw', $path or croak "Cannot read $path: $OS_ERROR";
    local $INPUT_RECORD_SEPARATOR = undef;
    my $body = <$fh>;
    close $fh or croak "Cannot close $path: $OS_ERROR";
    my $lock = eval { decode_json($body) }
        or croak "Invalid native lock $path: $EVAL_ERROR";
    if ( !( ref $lock->{libraries} eq 'ARRAY' ) ) {
        croak 'Native lock needs a libraries array';
    }
    my @entries = grep {
        ref $ARG eq 'HASH'
            && ( $ARG->{id} // q{} ) eq 'berkeley-db'
    } @{ $lock->{libraries} };
    if ( !( @entries == 1 ) ) {
        croak 'Native lock needs exactly one Berkeley DB entry';
    }
    my $entry = $entries[0];

    for my $key (qw(id version archive architecture provider sha256 url)) {
        if ( !( defined $entry->{$key} ) ) {
            croak "Missing $key for Berkeley DB in native lock";
        }
    }
    if ( !( $entry->{architecture} eq 'x64' ) ) {
        croak 'Berkeley DB source must target x64';
    }
    if ( !( $entry->{version} eq '5.3.28' ) ) {
        croak 'Unexpected Berkeley DB source version';
    }
    if ( !( $entry->{archive} eq 'db-' . $entry->{version} . '.tar.gz' ) ) {
        croak 'Unsafe Berkeley DB archive name';
    }
    if ( !( $entry->{sha256} =~ /\A[[:xdigit:]]{64}\z/xms ) ) {
        croak 'Invalid Berkeley DB SHA-256';
    }
    if (!(    $entry->{url} eq 'https://download.oracle.com/berkeley-db/'
            . $entry->{archive}
        )
        )
    {
        croak 'Invalid Berkeley DB source URL';
    }
    return $entry;
}

sub _read_xz_entry {
    my ($path) = @ARG;
    open my $fh, '<:raw', $path or croak "Cannot read $path: $OS_ERROR";
    local $INPUT_RECORD_SEPARATOR = undef;
    my $body = <$fh>;
    close $fh or croak "Cannot close $path: $OS_ERROR";
    my $lock = eval { decode_json($body) }
        or croak "Invalid native lock $path: $EVAL_ERROR";
    if ( !( ref $lock->{libraries} eq 'ARRAY' ) ) {
        croak 'Native lock needs a libraries array';
    }
    my @entries = grep { ref $ARG eq 'HASH' && ( $ARG->{id} // q{} ) eq 'xz' }
        @{ $lock->{libraries} };
    if ( !( @entries == 1 ) ) {
        croak 'Native lock needs exactly one xz entry';
    }
    my $entry = $entries[0];

    for my $key (qw(id version archive architecture provider sha256 url)) {
        if ( !( defined $entry->{$key} ) ) {
            croak "Missing $key for xz in native lock";
        }
    }
    if ( !( $entry->{architecture} eq 'x64' ) ) {
        croak 'xz source must target x64';
    }
    if ( !( $entry->{version} eq '5.8.3' ) ) {
        croak 'Unexpected xz source version';
    }
    if ( !( $entry->{archive} eq 'xz-' . $entry->{version} . '.tar.gz' ) ) {
        croak 'Unsafe xz archive name';
    }
    if ( !( $entry->{sha256} =~ /\A[[:xdigit:]]{64}\z/xms ) ) {
        croak 'Invalid xz SHA-256';
    }
    if (!(    $entry->{url} eq 'https://github.com/tukaani-project/xz/'
            . 'releases/download/v'
            . $entry->{version} . q{/}
            . $entry->{archive}
        )
        )
    {
        croak 'Invalid xz source URL';
    }
    return $entry;
}

sub _read_gnome_entry {
    my ( $path, $id, $version, $series ) = @ARG;
    open my $fh, '<:raw', $path or croak "Cannot read $path: $OS_ERROR";
    local $INPUT_RECORD_SEPARATOR = undef;
    my $body = <$fh>;
    close $fh or croak "Cannot close $path: $OS_ERROR";
    my $lock = eval { decode_json($body) }
        or croak "Invalid native lock $path: $EVAL_ERROR";
    if ( !( ref $lock->{libraries} eq 'ARRAY' ) ) {
        croak 'Native lock needs a libraries array';
    }
    my @entries = grep { ref $ARG eq 'HASH' && ( $ARG->{id} // q{} ) eq $id }
        @{ $lock->{libraries} };
    if ( !( @entries == 1 ) ) {
        croak "Native lock needs exactly one $id entry";
    }
    my $entry = $entries[0];

    for my $key (qw(id version archive architecture provider sha256 url)) {
        if ( !( defined $entry->{$key} ) ) {
            croak "Missing $key for $id in native lock";
        }
    }
    if ( !( $entry->{architecture} eq 'x64' ) ) {
        croak "$id source must target x64";
    }
    if ( !( $entry->{version} eq $version ) ) {
        croak "Unexpected $id source version";
    }
    if ( !( $entry->{archive} eq "$id-$version.tar.xz" ) ) {
        croak "Unsafe $id archive name";
    }
    if ( !( $entry->{sha256} =~ /\A[[:xdigit:]]{64}\z/xms ) ) {
        croak "Invalid $id SHA-256";
    }
    if (!(  $entry->{url} eq 'https://download.gnome.org/sources/'
            . "$id/$series/$id-$version.tar.xz"
        )
        )
    {
        croak "Invalid $id source URL";
    }
    return $entry;
}

sub _read_libssh2_entry {
    my ($path) = @ARG;
    open my $fh, '<:raw', $path or croak "Cannot read $path: $OS_ERROR";
    local $INPUT_RECORD_SEPARATOR = undef;
    my $body = <$fh>;
    close $fh or croak "Cannot close $path: $OS_ERROR";
    my $lock = eval { decode_json($body) }
        or croak "Invalid native lock $path: $EVAL_ERROR";
    if ( !( ref $lock->{libraries} eq 'ARRAY' ) ) {
        croak 'Native lock needs a libraries array';
    }
    my @entries
        = grep { ref $ARG eq 'HASH' && ( $ARG->{id} // q{} ) eq 'libssh2' }
        @{ $lock->{libraries} };
    if ( !( @entries == 1 ) ) {
        croak 'Native lock needs exactly one libssh2 entry';
    }
    my $entry = $entries[0];

    for my $key (qw(id version archive architecture provider sha256 url)) {
        if ( !( defined $entry->{$key} ) ) {
            croak "Missing $key for libssh2 in native lock";
        }
    }
    if ( !( $entry->{architecture} eq 'x64' ) ) {
        croak 'libssh2 source must target x64';
    }
    if ( !( $entry->{version} eq '1.11.1' ) ) {
        croak 'Unexpected libssh2 source version';
    }
    if (
        !( $entry->{archive} eq 'libssh2-' . $entry->{version} . '.tar.gz' ) )
    {
        croak 'Unsafe libssh2 archive name';
    }
    if ( !( $entry->{sha256} =~ /\A[[:xdigit:]]{64}\z/xms ) ) {
        croak 'Invalid libssh2 SHA-256';
    }
    if (!(    $entry->{url} eq 'https://libssh2.org/download/'
            . $entry->{archive}
        )
        )
    {
        croak 'Invalid libssh2 source URL';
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
        or croak "Cannot read native source archive $archive";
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
            croak "Unexpected native archive entry $name";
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
        croak "Native archive did not create $source";
    }
    return $source;
}

sub _extract_xz_source {
    my ( $archive, $target, $root, $run ) = @ARG;
    my $system_root = $ENV{SystemRoot} // $ENV{WINDIR}
        // croak 'Missing Windows system root for tar.exe';
    my $tar = File::Spec->catfile( $system_root, 'System32', 'tar.exe' );
    if ( !( -x $tar ) ) {
        croak "Missing Windows tar.exe at $tar";
    }
    my @names   = split /\r?\n/xms, capture( $tar, '-tf',  $archive );
    my @verbose = split /\r?\n/xms, capture( $tar, '-tvf', $archive );
    if ( !( @names && @names == @verbose ) ) {
        croak "Archive listing mismatch for $archive";
    }
    for my $index ( 0 .. $#names ) {
        my $name = $names[$index];
        if (   $name =~ m{\A[/\\]}xms
            || $name =~ m{[\\]}xms
            || $name =~ m{\A[[:alpha:]]:}xms
            || $name =~ m{(?:\A|/)[.][.](?:/|\z)}xms )
        {
            croak "Unsafe entry $name in $archive";
        }
        if ( !( $name eq $root || index( $name, "$root/" ) == 0 ) ) {
            croak "Unexpected native archive entry $name";
        }
        if ( !( $verbose[$index] =~ /\A[-d]/xms ) ) {
            croak "Unsafe link or device $name in $archive";
        }
    }
    $run->( $target, $tar, '-xf', $archive, '-C', $target );
    my $source = File::Spec->catdir( $target, $root );
    if ( !( -d $source ) ) {
        croak "Native archive did not create $source";
    }
    return $source;
}

sub _check_berkeley_db {
    my ($prefix) = @ARG;
    for my $name (qw(include/db.h lib/libdb53.lib bin/libdb53.dll)) {
        my $path = File::Spec->catfile( $prefix, split m{/}xms, $name );
        if ( !( -s $path ) ) {
            croak "Missing Berkeley DB build file $path";
        }
    }
    return;
}

sub _check_xz {
    my ($prefix) = @ARG;
    for my $name (qw(include/lzma.h lib/lzma.lib bin/liblzma.dll)) {
        my $path = File::Spec->catfile( $prefix, split m{/}xms, $name );
        if ( !( -s $path ) ) {
            croak "Missing liblzma build file $path";
        }
    }
    return;
}

sub _check_libxml2 {
    my ($prefix) = @ARG;
    for my $name (
        qw(include/libxml2/libxml/parser.h lib/libxml2.lib bin/libxml2.dll bin/xml2-config.bat)
        )
    {
        my $path = File::Spec->catfile( $prefix, split m{/}xms, $name );
        if ( !( -s $path ) ) {
            croak "Missing libxml2 build file $path";
        }
    }
    return;
}

sub _check_libxslt {
    my ($prefix) = @ARG;
    for my $name (
        qw(include/libxslt/xslt.h include/libexslt/exslt.h lib/libxslt.lib lib/libexslt.lib lib/zlib.lib bin/libxslt.dll bin/libexslt.dll)
        )
    {
        my $path = File::Spec->catfile( $prefix, split m{/}xms, $name );
        if ( !( -s $path ) ) {
            croak "Missing libxslt build file $path";
        }
    }
    return;
}

sub _check_libssh2 {
    my ($prefix) = @ARG;
    for my $name (
        qw(include/libssh2.h include/openssl/crypto.h lib/libssh2.lib lib/ssh2.lib lib/z.lib lib/ssl.lib lib/crypto.lib bin/libssh2.dll bin/libcrypto-3-x64.dll)
        )
    {
        my $path = File::Spec->catfile( $prefix, split m{/}xms, $name );
        if ( !( -s $path ) ) {
            croak "Missing libssh2 build file $path";
        }
    }
    return;
}

sub _write_xml2_config {
    my ( $bin, $version ) = @ARG;
    make_path($bin);
    my $path  = File::Spec->catfile( $bin, 'xml2-config.bat' );
    my @lines = (
        AT_SIGN . q{echo off},
        'set "XML2_ROOT=%~dp0.."',
        'if "%~1"=="--version" (echo ' . $version . ' & exit /b 0)',
        q{if "%~1"=="--cflags" (echo -I"%XML2_ROOT%}
            . BACKSLASH
            . q{include}
            . BACKSLASH
            . q{libxml2" & exit /b 0)},
        q{if "%~1"=="--libs" (echo -L"%XML2_ROOT%}
            . BACKSLASH
            . q{lib" -llibxml2 & exit /b 0)},
        'exit /b 1',
    );
    open my $fh, '>:raw', $path or croak "Cannot write $path: $OS_ERROR";
    print {$fh} join( "\r\n", @lines ), "\r\n"
        or croak "Cannot write $path: $OS_ERROR";
    close $fh or croak "Cannot close $path: $OS_ERROR";
    return;
}

sub _stage_native_development {
    my ( $prefix, $stage, $id, $libs, $bins ) = @ARG;
    my $dest = File::Spec->catdir( $stage, 'site', 'native', $id );
    copy_tree(
        File::Spec->catdir( $prefix, 'include' ),
        File::Spec->catdir( $dest,   'include' )
    );
    for my $part ( [ 'lib', $libs ], [ 'bin', $bins ] ) {
        my ( $subdir, $names ) = @{$part};
        my $target = File::Spec->catdir( $dest, $subdir );
        make_path($target);
        for my $name ( @{$names} ) {
            _copy_required(
                File::Spec->catfile( $prefix, $subdir, $name ),
                File::Spec->catfile( $target, $name )
            );
        }
    }
    return;
}

sub _stage_gnome_license {
    my ( $source, $stage, $id, $lock_file ) = @ARG;
    my $licenses = File::Spec->catdir( $stage, 'licenses', 'native', $id );
    make_path($licenses);
    _copy_required(
        File::Spec->catfile( $source,   'Copyright' ),
        File::Spec->catfile( $licenses, 'Copyright' )
    );
    _copy_required( $lock_file,
        File::Spec->catfile( $stage, 'licenses', 'native', 'lock.json' ) );
    return;
}

sub _cmake_path {
    my ($path) = @ARG;
    $path =~ tr{\\}{/};
    return $path;
}

sub _copy_required {
    my ( $source, $dest ) = @ARG;
    if ( !( -s $source ) ) {
        croak "Missing native file $source";
    }
    if ( -e $dest ) {
        chmod SHARED_WRITABLE_FILE_MODE, $dest
            or croak "Cannot make $dest writable: $OS_ERROR";
    }
    copy( $source, $dest ) or croak "Cannot copy $source to $dest: $OS_ERROR";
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
        croak "Cannot resolve Berkeley DB work directory $tree";
    }
    $work_path =~ tr{\\}{/};
    $tree_path =~ tr{\\}{/};
    if ( !( index( lc $tree_path, lc( $work_path . q{/} ) ) == 0 ) ) {
        croak "Refusing to remove path outside native work directory: $tree";
    }
    remove_tree($tree);
    if ( -e $tree ) {
        croak "Cannot remove $tree";
    }
    return;
}

1;
