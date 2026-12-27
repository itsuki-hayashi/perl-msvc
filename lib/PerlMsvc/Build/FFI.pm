package PerlMsvc::Build::FFI;

use strict;
use warnings;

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
    my (%arg) = @_;
    for my $key (qw(root out stage run)) {
        croak "Missing $key for libffi preparation"
            unless defined $arg{$key};
    }
    croak 'run must be a code reference' unless ref $arg{run} eq 'CODE';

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
    ) or croak "Cannot stage libffi license in $license_dir: $!";
    my $native_license_dir
        = File::Spec->catdir( $arg{stage}, 'licenses', 'native' );
    copy( $lock_file,
        File::Spec->catfile( $native_license_dir, 'lock.json' ) )
        or croak "Cannot stage native lock in $native_license_dir: $!";
    return $prefix;
}

sub build_options {
    my (%arg) = @_;
    my $prefix = $arg{prefix} // croak 'Missing libffi prefix';
    _check_libffi($prefix);
    my $pkgconfig = File::Spec->catdir( $prefix, 'lib', 'pkgconfig' );
    croak "Missing libffi pkg-config file in $pkgconfig"
        unless -s File::Spec->catfile( $pkgconfig, 'libffi.pc' );
    my $include = File::Spec->catdir( $prefix, 'include' );
    my $lib     = File::Spec->catdir( $prefix, 'lib' );
    my $bin     = File::Spec->catdir( $prefix, 'bin' );

    # MSVC accepts semicolon-separated INCLUDE and LIB paths with spaces.
    # Alien::Base::Wrapper does not preserve such paths in -L flags.
    return {
        env => {
            PKG_CONFIG_PATH => $pkgconfig,
            INCLUDE         => $include . ';' . ( $ENV{INCLUDE} // q{} ),
            LIB             => $lib . ';' .     ( $ENV{LIB}     // q{} ),
            PATH            => $bin . ';' .     ( $ENV{PATH}    // q{} ),
        },
        unset_env     => ['ALIEN_INSTALL_TYPE'],
        makefile_args => [],
    };
}

sub bundle_dll {
    my (%arg) = @_;
    for my $key (qw(stage prefix)) {
        croak "Missing $key for libffi DLL bundling"
            unless defined $arg{$key};
    }
    my @xs_dlls;
    find(
        {   no_chdir => 1,
            wanted   => sub {
                return unless -f $File::Find::name;
                push @xs_dlls, $File::Find::name
                    if $File::Find::name
                    =~ m{[\\/]auto[\\/]FFI[\\/]Platypus[\\/]Platypus\.dll\z}ix;
            }
        },
        $arg{stage}
    );
    croak 'Expected one FFI::Platypus XS DLL, found ' . scalar @xs_dlls
        unless @xs_dlls == 1;
    my $source = File::Spec->catfile( $arg{prefix}, 'bin', 'libffi-8.dll' );
    croak "Missing libffi runtime DLL $source" unless -s $source;
    my $destination
        = File::Spec->catfile( dirname( $xs_dlls[0] ), 'libffi-8.dll' );
    copy( $source, $destination )
        or croak "Cannot stage $destination: $!";
    return $destination;
}

sub _read_lock {
    my ($path) = @_;
    open my $fh, '<:raw', $path or croak "Cannot read $path: $!";
    local $/ = undef;
    my $body = <$fh>;
    close $fh or croak "Cannot close $path: $!";
    my $lock = eval { decode_json($body) }
        or croak "Invalid native lock $path: $@";
    croak 'Native lock needs a libraries array'
        unless ref $lock->{libraries} eq 'ARRAY';
    my @entries = grep { $_->{id} eq 'libffi' } @{ $lock->{libraries} };
    croak 'Native lock must pin exactly one libffi archive'
        unless @entries == 1;
    my $entry = $entries[0];

    for my $key (qw(id version archive architecture provider sha256 url)) {
        croak "Missing $key for libffi in native lock"
            unless defined $entry->{$key};
    }
    croak 'libffi native archive must be x64'
        unless $entry->{architecture} eq 'x64';
    croak 'Invalid libffi version'
        unless $entry->{version} =~ /\A\d+\.\d+\.\d+\z/x;
    croak 'Unsafe libffi archive name'
        unless $entry->{archive}
        =~ /\Alibffi-[A-Za-z0-9_.+-]+-x86-64bit-msvc-binaries\.zip\z/x;
    croak 'Invalid libffi SHA-256'
        unless $entry->{sha256} =~ /\A[0-9a-f]{64}\z/x;
    my $expected_url
        = 'https://github.com/libffi/libffi/releases/download/v'
        . $entry->{version} . '/'
        . $entry->{archive};
    croak 'Invalid libffi release URL'
        unless $entry->{url} eq $expected_url;
    return $entry;
}

sub _cached_archive {
    my ( $entry, $cache, $arg ) = @_;
    my $archive = File::Spec->catfile( $cache, $entry->{archive} );
    if ( -f $archive ) {
        _check_hash( $archive, $entry->{sha256} );
        return $archive;
    }
    my $temp = "$archive.$$";
    unlink $temp if -e $temp;
    my $script
        = "\$ErrorActionPreference = 'Stop'; \$ProgressPreference = 'SilentlyContinue'; "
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
            or croak "Cannot cache $archive: $!";
    } or do {
        my $error = $@;
        unlink $temp if -f $temp;
        croak $error;
    };
    return $archive;
}

sub _ps_quote {
    my ($value) = @_;
    $value =~ s/'/''/gx;
    return "'$value'";
}

sub _check_hash {
    my ( $path, $wanted ) = @_;
    open my $fh, '<:raw', $path or croak "Cannot read $path: $!";
    my $got = Digest::SHA->new(256)->addfile($fh)->hexdigest;
    close $fh or croak "Cannot close $path: $!";
    croak "SHA-256 mismatch for $path: expected $wanted, got $got"
        unless $got eq $wanted;
    return;
}

sub _extract_libffi {
    my ( $archive, $prefix ) = @_;
    my $reader = IO::Uncompress::Unzip->new($archive)
        or croak "Cannot open $archive: $UnzipError";
    my %needed = map { $_ => 1 } keys %ARCHIVE_PATH;
    for ( ;; ) {
        my $name = $reader->getHeaderInfo->{Name};
        croak "Unexpected libffi archive entry $name"
            unless exists $ARCHIVE_PATH{$name};
        croak "Duplicate libffi archive entry $name"
            unless delete $needed{$name};
        my $path = File::Spec->catfile( $prefix, @{ $ARCHIVE_PATH{$name} } );
        make_path( dirname($path) );
        open my $fh, '>:raw', $path
            or croak "Cannot create $path: $!";
        my $data;
        while (1) {
            my $size = $reader->read($data);
            croak "ZIP read error in $archive: $UnzipError" if $size < 0;
            last                                            if $size == 0;
            print {$fh} $data or croak "Cannot write $path: $!";
        }
        close $fh or croak "Cannot close $path: $!";
        last unless $reader->nextStream();
    }
    croak 'Missing libffi archive entries: ' . join( ', ', sort keys %needed )
        if %needed;
    return;
}

sub _check_libffi {
    my ($prefix) = @_;
    for my $name (
        qw(include/ffi.h include/ffitarget.h lib/libffi-8.lib bin/libffi-8.dll)
        )
    {
        my $path = File::Spec->catfile( $prefix, split m{/}x, $name );
        croak "Missing libffi file $path" unless -s $path;
    }
    return;
}

sub _write_pkgconfig {
    my ( $prefix, $version ) = @_;
    my $dir  = File::Spec->catdir( $prefix, 'lib', 'pkgconfig' );
    my $file = File::Spec->catfile( $dir, 'libffi.pc' );
    make_path($dir);
    my $normalized = abs_path($prefix)
        or croak "Cannot resolve libffi prefix $prefix";
    $normalized =~ tr{\\}{/};
    my $body
        = "prefix=$normalized\n"
        . 'exec_prefix=${prefix}' . "\n"
        . 'libdir=${exec_prefix}/lib' . "\n"
        . 'includedir=${prefix}/include' . "\n"
        . "Name: libffi\nDescription: libffi MSVC x64\n"
        . "Version: $version\n"
        . "Libs: libffi-8.lib\n"
        . "Cflags:\n";
    open my $fh, '>:raw', $file
        or croak "Cannot write $file: $!";
    print {$fh} $body or croak "Cannot write $file: $!";
    close $fh         or croak "Cannot close $file: $!";
    return;
}

sub _remove_owned_tree {
    my ( $tree, $work ) = @_;
    return unless -d $tree;
    my $work_path = abs_path($work);
    my $tree_path = abs_path($tree);
    croak "Cannot resolve libffi work directory $tree"
        unless defined $work_path && defined $tree_path;
    $work_path =~ tr{\\}{/};
    $tree_path =~ tr{\\}{/};
    croak "Refusing to remove path outside libffi work directory: $tree"
        unless index( lc $tree_path, lc( $work_path . '/' ) ) == 0;
    remove_tree($tree);
    croak "Cannot remove $tree" if -e $tree;
    return;
}

1;
