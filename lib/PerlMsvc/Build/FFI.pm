package PerlMsvc::Build::FFI;

use strict;
use warnings;
use English qw(-no_match_vars);
sub SHA256_BITS () { return 256; }
sub DOLLAR_SIGN () { return q{$}; }
our $VERSION = '0.1.0';

use Carp                  qw(croak);
use Cwd                   qw(abs_path);
use Digest::SHA           ();
use Encode                qw(encode);
use Exporter              qw(import);
use File::Basename        qw(dirname);
use File::Copy            qw(copy);
use File::Find            qw(find);
use File::Path            qw(make_path remove_tree);
use File::Spec            ();
use IO::Uncompress::Unzip qw($UnzipError);
use JSON::PP              qw(decode_json);
use MIME::Base64          qw(encode_base64);
use PerlMsvc::Build::Util ();

our @EXPORT_OK = qw(prepare_libffi build_options bundle_dll);

my %ARCHIVE_PATH = (
    'ffi.h'        => [qw(include ffi.h)],
    'ffitarget.h'  => [qw(include ffitarget.h)],
    'libffi-8.dll' => [qw(bin libffi-8.dll)],
    'libffi-8.lib' => [qw(lib libffi-8.lib)],
    'libffi-8.exp' => [qw(lib libffi-8.exp)],
    'LICENSE'      => ['LICENSE'],
);

sub prepare_libffi {
    my (%arg) = @ARG;
    for my $key (qw(root out stage run)) {
        if ( !( defined $arg{$key} ) ) {
            croak "Missing $key for libffi preparation";
        }
    }
    if ( !( ref $arg{run} eq 'CODE' ) ) {
        croak 'run must be a code reference';
    }

    my $lock_file = File::Spec->catfile( $arg{root}, 'native-lock.json' );
    my $entry     = _read_lock($lock_file);
    my $cache     = File::Spec->catdir( $arg{out}, 'native-cache' );
    my $work      = File::Spec->catdir( $arg{out}, 'work', 'native' );
    my $prefix    = File::Spec->catdir( $work,     'libffi' );
    make_path( $cache, $work );

    my $archive = _cached_archive( $entry, $cache, \%arg );
    _remove_owned_tree( $prefix, $work );
    make_path($prefix);
    _extract_libffi( $archive, $prefix );
    _check_libffi($prefix);
    _write_pkgconfig( $prefix, $entry->{version} );

    my $license_dir
        = File::Spec->catdir( $arg{stage}, 'licenses', 'native', 'libffi' );
    make_path($license_dir);
    copy(
        File::Spec->catfile( $prefix,      'LICENSE' ),
        File::Spec->catfile( $license_dir, 'LICENSE' )
    ) or croak "Cannot stage libffi license in $license_dir: $OS_ERROR";
    my $native_license_dir
        = File::Spec->catdir( $arg{stage}, 'licenses', 'native' );
    copy( $lock_file,
        File::Spec->catfile( $native_license_dir, 'lock.json' ) )
        or croak "Cannot stage native lock in $native_license_dir: $OS_ERROR";
    return $prefix;
}

sub build_options {
    my (%arg) = @ARG;
    my $prefix = $arg{prefix} // croak 'Missing libffi prefix';
    _check_libffi($prefix);
    my $pkgconfig = File::Spec->catdir( $prefix, 'lib', 'pkgconfig' );
    if ( !( -s File::Spec->catfile( $pkgconfig, 'libffi.pc' ) ) ) {
        croak "Missing libffi pkg-config file in $pkgconfig";
    }
    my $include = File::Spec->catdir( $prefix, 'include' );
    my $lib     = File::Spec->catdir( $prefix, 'lib' );
    my $bin     = File::Spec->catdir( $prefix, 'bin' );

    # MSVC accepts semicolon-separated INCLUDE and LIB paths with spaces.
    # Alien::Base::Wrapper does not preserve such paths in -L flags.
    return {
        env => {
            PKG_CONFIG_PATH => $pkgconfig,
            INCLUDE         => $include . q{;} . ( $ENV{INCLUDE} // q{} ),
            LIB             => $lib . q{;} .     ( $ENV{LIB}     // q{} ),
            PATH            => $bin . q{;} .     ( $ENV{PATH}    // q{} ),
        },
        unset_env     => ['ALIEN_INSTALL_TYPE'],
        makefile_args => [],
    };
}

sub bundle_dll {
    my (%arg) = @ARG;
    for my $key (qw(stage prefix)) {
        if ( !( defined $arg{$key} ) ) {
            croak "Missing $key for libffi DLL bundling";
        }
    }
    my @xs_dlls;
    find(
        {   no_chdir => 1,
            wanted   => sub {
                if ( !( -f $File::Find::name ) ) {
                    return;
                }
                if ( $File::Find::name
                    =~ m{[\\/]auto[\\/]FFI[\\/]Platypus[\\/]Platypus[.]dll\z}ixms
                    )
                {
                    push @xs_dlls, $File::Find::name;
                }
            }
        },
        $arg{stage}
    );
    if ( !( @xs_dlls == 1 ) ) {
        croak 'Expected one FFI::Platypus XS DLL, found ' . scalar @xs_dlls;
    }
    my $source = File::Spec->catfile( $arg{prefix}, 'bin', 'libffi-8.dll' );
    if ( !( -s $source ) ) {
        croak "Missing libffi runtime DLL $source";
    }
    my $destination
        = File::Spec->catfile( dirname( $xs_dlls[0] ), 'libffi-8.dll' );
    copy( $source, $destination )
        or croak "Cannot stage $destination: $OS_ERROR";
    return $destination;
}

sub _read_lock {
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
    my @entries = grep { $ARG->{id} eq 'libffi' } @{ $lock->{libraries} };
    if ( !( @entries == 1 ) ) {
        croak 'Native lock must pin exactly one libffi archive';
    }
    my $entry = $entries[0];

    for my $key (qw(id version archive architecture provider sha256 url)) {
        if ( !( defined $entry->{$key} ) ) {
            croak "Missing $key for libffi in native lock";
        }
    }
    if ( !( $entry->{architecture} eq 'x64' ) ) {
        croak 'libffi native archive must be x64';
    }
    if ( !( $entry->{version} =~ /\A\d+[.]\d+[.]\d+\z/xms ) ) {
        croak 'Invalid libffi version';
    }
    if (!(  $entry->{archive}
            =~ /\Alibffi-[[:alnum:]_.+-]+-x86-64bit-msvc-binaries[.]zip\z/xms
        )
        )
    {
        croak 'Unsafe libffi archive name';
    }
    if ( !( $entry->{sha256} =~ /\A[[:xdigit:]]{64}\z/xms ) ) {
        croak 'Invalid libffi SHA-256';
    }
    my $expected_url
        = 'https://github.com/libffi/libffi/releases/download/v'
        . $entry->{version} . q{/}
        . $entry->{archive};
    if ( !( $entry->{url} eq $expected_url ) ) {
        croak 'Invalid libffi release URL';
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
            $arg->{root},      'powershell.exe',  '-NoProfile',
            '-NonInteractive', '-EncodedCommand', $encoded
        );
        _check_hash( $temp, $entry->{sha256} );
        rename $temp, $archive
            or croak "Cannot cache $archive: $OS_ERROR";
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

sub _extract_libffi {
    my ( $archive, $prefix ) = @ARG;
    my $reader = IO::Uncompress::Unzip->new($archive)
        or croak "Cannot open $archive: $UnzipError";
    my %needed = map { $ARG => 1 } keys %ARCHIVE_PATH;
    while (1) {
        my $name = $reader->getHeaderInfo->{Name};
        if ( !( exists $ARCHIVE_PATH{$name} ) ) {
            croak "Unexpected libffi archive entry $name";
        }
        if ( !( delete $needed{$name} ) ) {
            croak "Duplicate libffi archive entry $name";
        }
        my $path = File::Spec->catfile( $prefix, @{ $ARCHIVE_PATH{$name} } );
        make_path( dirname($path) );
        open my $fh, '>:raw', $path
            or croak "Cannot create $path: $OS_ERROR";
        PerlMsvc::Build::Util::copy_unzip_entry( $reader, $fh, $archive );
        close $fh or croak "Cannot close $path: $OS_ERROR";
        if ( !( $reader->nextStream() ) ) { last; }
    }
    if (%needed) {
        croak 'Missing libffi archive entries: ' . join q{, },
            sort keys %needed;
    }
    return;
}

sub _check_libffi {
    my ($prefix) = @ARG;
    for my $name (
        qw(include/ffi.h include/ffitarget.h lib/libffi-8.lib bin/libffi-8.dll)
        )
    {
        my $path = File::Spec->catfile( $prefix, split m{/}xms, $name );
        if ( !( -s $path ) ) {
            croak "Missing libffi file $path";
        }
    }
    return;
}

sub _write_pkgconfig {
    my ( $prefix, $version ) = @ARG;
    my $dir  = File::Spec->catdir( $prefix, 'lib', 'pkgconfig' );
    my $file = File::Spec->catfile( $dir, 'libffi.pc' );
    make_path($dir);
    my $normalized = abs_path($prefix)
        or croak "Cannot resolve libffi prefix $prefix";
    $normalized =~ tr{\\}{/};
    my $body
        = "prefix=$normalized\n"
        . q{exec_prefix=}
        . DOLLAR_SIGN
        . q<{prefix}> . "\n"
        . q{libdir=}
        . DOLLAR_SIGN
        . q<{exec_prefix}/lib> . "\n"
        . q{includedir=}
        . DOLLAR_SIGN
        . q<{prefix}/include> . "\n"
        . "Name: libffi\nDescription: libffi MSVC x64\n"
        . "Version: $version\n"
        . "Libs: libffi-8.lib\n"
        . "Cflags:\n";
    open my $fh, '>:raw', $file
        or croak "Cannot write $file: $OS_ERROR";
    print {$fh} $body or croak "Cannot write $file: $OS_ERROR";
    close $fh         or croak "Cannot close $file: $OS_ERROR";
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
        croak "Cannot resolve libffi work directory $tree";
    }
    $work_path =~ tr{\\}{/};
    $tree_path =~ tr{\\}{/};
    if ( !( index( lc $tree_path, lc( $work_path . q{/} ) ) == 0 ) ) {
        croak "Refusing to remove path outside libffi work directory: $tree";
    }
    remove_tree($tree);
    if ( -e $tree ) {
        croak "Cannot remove $tree";
    }
    return;
}

1;
