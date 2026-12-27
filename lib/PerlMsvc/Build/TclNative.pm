package PerlMsvc::Build::TclNative;

use strict;
use warnings;

use Archive::Tar          ();
use Carp                  qw(croak);
use Cwd                   qw(abs_path getcwd);
use Digest::SHA           ();
use Encode                qw(encode);
use Exporter              qw(import);
use File::Copy            qw(copy);
use File::Path            qw(make_path remove_tree);
use File::Spec            ();
use JSON::PP              qw(decode_json);
use MIME::Base64          qw(encode_base64);
use PerlMsvc::Build::Util qw(copy_tree);

our @EXPORT_OK = qw(prepare_for_entry bundle_for_entry);

my %source_pin = (
    tcl86 => {
        archive => 'tcl-core-8.6.19-0bac793.tar.gz',
        commit  => '0bac793f7e9b27b48fe873d84693618f37228bd5',
        id      => 'tcl86',
        root    => 'tcl-0bac793f7e9b27b48fe873d84693618f37228bd5',
        sha256  =>
            '92084bce1edb88c83e98218c0541765ea4c24a621cbe426bd7b8f87aa5ca886f',
        url =>
            'https://codeload.github.com/tcltk/tcl/tar.gz/0bac793f7e9b27b48fe873d84693618f37228bd5',
        version => '8.6.19',
    },
    tk86 => {
        archive => 'tk-core-8.6.19-fc02448.tar.gz',
        commit  => 'fc0244822ecd5c60dca4418549ac61f987ad811a',
        id      => 'tk86',
        root    => 'tk-fc0244822ecd5c60dca4418549ac61f987ad811a',
        sha256  =>
            '58e9f28a8c5f3ee50f7e969beb9e4f68fbf9c14e6df382d9ad104d43efd0c9ba',
        url =>
            'https://codeload.github.com/tcltk/tk/tar.gz/fc0244822ecd5c60dca4418549ac61f987ad811a',
        version => '8.6.19',
    },
);

my %prepared;

sub prepare_for_entry {
    my (%arg) = @_;
    for my $key (qw(root out stage entry target_perl run)) {
        croak "Missing $key for Tcl/Tk native build"
            unless defined $arg{$key};
    }
    croak 'run must be a code reference' unless ref $arg{run} eq 'CODE';
    croak 'Invalid CPAN entry for Tcl/Tk build'
        unless ref $arg{entry} eq 'HASH';
    my $kind = $arg{entry}{native} // croak 'Missing Tcl/Tk native kind';
    croak "Unsupported Tcl/Tk native kind $kind"
        unless $kind eq 'tcl86' || $kind eq 'tk86';

    my $work   = File::Spec->catdir( $arg{out}, 'work', 'native', 'tcltk' );
    my $prefix = File::Spec->catdir( $work,     'install' );
    my $key    = File::Spec->rel2abs($prefix);
    unless ( $prepared{$key} ) {
        _prepare_native( \%arg, $work, $prefix );
        $prepared{$key} = 1;
    }
    _check_prefix($prefix);
    my $tclsh         = File::Spec->catfile( $prefix, 'bin', 'tclsh86t.exe' );
    my @makefile_args = ( '--tclsh=' . $tclsh );
    push @makefile_args, '--no-test-for-tk' if $kind eq 'tk86';
    return {
        prefix => $prefix,
        env    => {
            PATH => File::Spec->catdir( $prefix, 'bin' ) . ';'
                . ( $ENV{PATH} // q{} ),
        },
        unset_env     => [qw(TCL_LIBRARY TK_LIBRARY TCLLIBPATH)],
        makefile_args => \@makefile_args,
    };
}

sub bundle_for_entry {
    my (%arg) = @_;
    for my $key (qw(stage entry prefix)) {
        croak "Missing $key for Tcl/Tk native bundle"
            unless defined $arg{$key};
    }
    croak 'Invalid CPAN entry for Tcl/Tk bundle'
        unless ref $arg{entry} eq 'HASH';
    my $kind = $arg{entry}{native} // croak 'Missing Tcl/Tk native kind';
    croak "Unsupported Tcl/Tk native kind $kind"
        unless $kind eq 'tcl86' || $kind eq 'tk86';
    my $prefix = $arg{prefix};
    _check_prefix($prefix);

    my $stage_bin = File::Spec->catdir( $arg{stage}, 'bin' );
    my $stage_lib = File::Spec->catdir( $arg{stage}, 'lib' );
    make_path( $stage_bin, $stage_lib );
    for my $name (qw(tcl86t.dll tk86t.dll zlib1.dll tclsh86t.exe wish86t.exe))
    {
        _copy_required(
            File::Spec->catfile( $prefix,    'bin', $name ),
            File::Spec->catfile( $stage_bin, $name )
        );
    }
    for my $name (qw(tcl8 tcl8.6 tk8.6 dde1.4 reg1.3)) {
        my $from = File::Spec->catdir( $prefix, 'lib', $name );
        croak "Missing Tcl/Tk script library $from" unless -d $from;
        copy_tree( $from, File::Spec->catdir( $stage_lib, $name ) );
    }

    my $sdk = File::Spec->catdir( $arg{stage}, 'site', 'native', 'tcltk' );
    copy_tree(
        File::Spec->catdir( $prefix, 'include' ),
        File::Spec->catdir( $sdk,    'include' )
    );
    my $sdk_lib = File::Spec->catdir( $sdk, 'lib' );
    make_path($sdk_lib);
    for my $name (qw(tcl86t.lib tclstub86.lib tk86t.lib tkstub86.lib)) {
        _copy_required(
            File::Spec->catfile( $prefix,  'lib', $name ),
            File::Spec->catfile( $sdk_lib, $name )
        );
    }

    my $licenses
        = File::Spec->catdir( $arg{stage}, 'licenses', 'native', 'tcltk' );
    make_path($licenses);
    for my $name (
        qw(tcl-license.terms tk-license.terms zlib-LICENSE libtommath-LICENSE)
        )
    {
        _copy_required(
            File::Spec->catfile( $prefix,   'licenses', $name ),
            File::Spec->catfile( $licenses, $name )
        );
    }
    return;
}

sub _prepare_native {
    my ( $arg, $work, $prefix ) = @_;
    my $lock = _read_lock(
        File::Spec->catfile( $arg->{root}, 'native-lock.json' ) );
    my $stamp  = File::Spec->catfile( $prefix, '.source-sha256' );
    my $wanted = join q{|}, map { $lock->{$_}{sha256} } qw(tcl86 tk86);
    if ( -f $stamp && _read_file($stamp) eq $wanted ) {
        _check_prefix($prefix);
        return;
    }

    my $cache = File::Spec->catdir( $arg->{out}, 'native-cache' );
    make_path($cache);
    my %archive;
    for my $id (qw(tcl86 tk86)) {
        $archive{$id} = _cached_archive( $lock->{$id}, $cache, $arg );
    }
    _remove_owned_tree( $work, $arg->{out} );
    my $source_dir = File::Spec->catdir( $work,       'source' );
    my $tcl_dir    = File::Spec->catdir( $source_dir, 'tcl86' );
    my $tk_dir     = File::Spec->catdir( $source_dir, 'tk86' );
    make_path( $tcl_dir, $tk_dir, $prefix );
    my $tcl_source = _extract_source( $archive{tcl86}, $tcl_dir,
        $source_pin{tcl86}{root} );
    my $tk_source
        = _extract_source( $archive{tk86}, $tk_dir, $source_pin{tk86}{root} );

    my $tcl_win = File::Spec->catdir( $tcl_source, 'win' );
    $arg->{run}->(
        $tcl_win,  'nmake', '/nologo', '-f', 'makefile.vc',
        'release', 'MACHINE=AMD64'
    );
    $arg->{run}->(
        $tcl_win,  'nmake',         '/nologo', '-f', 'makefile.vc',
        'install', 'MACHINE=AMD64', "INSTALLDIR=$prefix"
    );
    my $tk_win = File::Spec->catdir( $tk_source, 'win' );
    $arg->{run}->(
        $tk_win,   'nmake',         '/nologo', '-f', 'makefile.vc',
        'release', 'MACHINE=AMD64', "TCLDIR=$tcl_source"
    );
    $arg->{run}->(
        $tk_win,         'nmake',
        '/nologo',       '-f',
        'makefile.vc',   'install',
        'MACHINE=AMD64', "TCLDIR=$tcl_source",
        "INSTALLDIR=$prefix"
    );

    my $licenses = File::Spec->catdir( $prefix, 'licenses' );
    make_path($licenses);
    for my $entry (
        [ $tcl_source, 'license.terms',       'tcl-license.terms' ],
        [ $tk_source,  'license.terms',       'tk-license.terms' ],
        [ $tcl_source, 'compat/zlib/LICENSE', 'zlib-LICENSE' ],
        [ $tcl_source, 'libtommath/LICENSE',  'libtommath-LICENSE' ]
        )
    {
        my ( $root, $relative, $dest ) = @{$entry};
        _copy_required( File::Spec->catfile( $root, split m{/}x, $relative ),
            File::Spec->catfile( $licenses, $dest ) );
    }
    _check_prefix($prefix);
    _write_file( $stamp, $wanted );
    return;
}

sub _read_lock {
    my ($file) = @_;
    my $body   = _read_file($file);
    my $lock   = eval { decode_json($body) };
    croak "Invalid native lock $file: $@" if $@;
    croak "Native lock lacks libraries: $file"
        unless ref $lock->{libraries} eq 'ARRAY';
    my %entry = map { $_->{id} => $_ } @{ $lock->{libraries} };
    for my $id (qw(tcl86 tk86)) {
        my $got = $entry{$id}
            or croak "Native lock lacks $id source";
        for my $field (qw(id archive version url sha256)) {
            croak "Wrong $id $field in native lock"
                unless defined $got->{$field}
                && $got->{$field} eq $source_pin{$id}{$field};
        }
        croak "Wrong $id architecture in native lock"
            unless $got->{architecture} eq 'x64';
    }
    return \%entry;
}

sub _cached_archive {
    my ( $entry, $cache, $arg ) = @_;
    my $archive = File::Spec->catfile( $cache, $entry->{archive} );
    if ( -f $archive ) {
        _check_hash( $archive, $entry->{sha256} );
        return $archive;
    }
    my $temp = "$archive.$$";
    my $script
        = "\$ErrorActionPreference = 'Stop'; \$ProgressPreference = 'SilentlyContinue'; "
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
        rename $temp, $archive or croak "Cannot cache $archive: $!";
        1;
    } or do {
        my $error = $@;
        unlink $temp if -f $temp;
        croak $error;
    };
    return $archive;
}

sub _extract_source {
    my ( $archive, $target, $root ) = @_;
    my $tar = Archive::Tar->new( $archive, 1 )
        or croak "Cannot read Tcl/Tk source archive $archive";
    for my $item ( $tar->get_files ) {
        my $name = $item->full_path;
        croak "Unsafe entry $name in $archive"
            if $name =~ m{\A[/\\]}x
            || $name =~ m{[\\]}x
            || $name =~ m{\A[A-Za-z]:}x
            || $name =~ m{(?:\A|/)\.\.(?:/|\z)}x;
        croak "Unexpected Tcl/Tk archive entry $name"
            unless $name eq $root || index( $name, "$root/" ) == 0;
        croak "Unsafe link $name in $archive"
            if $item->is_symlink || $item->is_hardlink;
    }
    my $before = getcwd();
    chdir $target or croak "Cannot enter $target: $!";
    my $okay  = eval { $tar->extract or croak "Cannot extract $archive"; 1 };
    my $error = $@;
    chdir $before or croak "Cannot return to $before: $!";
    croak $error unless $okay;
    my $source = File::Spec->catdir( $target, $root );
    croak "Tcl/Tk archive did not create $source" unless -d $source;
    return $source;
}

sub _check_prefix {
    my ($prefix) = @_;
    for my $name (qw(tcl86t.dll tk86t.dll zlib1.dll tclsh86t.exe wish86t.exe))
    {
        my $path = File::Spec->catfile( $prefix, 'bin', $name );
        croak "Missing Tcl/Tk native binary $path" unless -s $path;
    }
    for my $relative (
        'lib/tcl8.6/init.tcl',        'lib/tk8.6/pkgIndex.tcl',
        'lib/tcl86t.lib',             'lib/tk86t.lib',
        'include/tcl.h',              'include/tk.h',
        'licenses/tcl-license.terms', 'licenses/tk-license.terms',
        'licenses/zlib-LICENSE',      'licenses/libtommath-LICENSE'
        )
    {
        my $path = File::Spec->catfile( $prefix, split m{/}x, $relative );
        croak "Missing Tcl/Tk native file $path" unless -s $path;
    }
    return;
}

sub _read_file {
    my ($file) = @_;
    open my $fh, '<:raw', $file or croak "Cannot read $file: $!";
    local $/ = undef;
    my $body = <$fh>;
    close $fh or croak "Cannot close $file: $!";
    return $body;
}

sub _write_file {
    my ( $path, $body ) = @_;
    open my $fh, '>:raw', $path or croak "Cannot write $path: $!";
    print {$fh} $body;
    close $fh or croak "Cannot close $path: $!";
    return;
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

sub _copy_required {
    my ( $source, $dest ) = @_;
    croak "Missing native file $source" unless -s $source;
    chmod 0644, $dest or croak "Cannot make $dest writable: $!"
        if -e $dest;
    copy( $source, $dest ) or croak "Cannot copy $source to $dest: $!";
    return;
}

sub _remove_owned_tree {
    my ( $tree, $out ) = @_;
    return unless -d $tree;
    my $base = abs_path( File::Spec->catdir( $out, 'work', 'native' ) );
    my $path = abs_path($tree);
    croak "Cannot resolve Tcl/Tk work directory $tree"
        unless defined $base && defined $path;
    $base =~ tr{\\}{/};
    $path =~ tr{\\}{/};
    croak "Refusing to remove path outside native work directory: $tree"
        unless index( lc($path), lc( $base . '/' ) ) == 0;
    remove_tree($tree);
    croak "Cannot remove Tcl/Tk work directory $tree" if -e $tree;
    return;
}

1;
