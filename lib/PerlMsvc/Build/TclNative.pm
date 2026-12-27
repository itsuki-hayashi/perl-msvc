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
    tcl91 => {
        archive => 'tcl-core-9.1.0-8cd2141.tar.gz',
        commit  => '8cd214142108c3620d23a5bda1d928ddb0e4e7b8',
        id      => 'tcl91',
        root    => 'tcl-8cd214142108c3620d23a5bda1d928ddb0e4e7b8',
        sha256  =>
            'b7b79651d79f19daa1f54108969964a54b680a6d197a4a7b9c959cda7681524d',
        url =>
            'https://codeload.github.com/tcltk/tcl/tar.gz/8cd214142108c3620d23a5bda1d928ddb0e4e7b8',
        version => '9.1.0',
    },
    tk91 => {
        archive => 'tk-core-9.1.0-3f45110.tar.gz',
        commit  => '3f45110c0a568b70f2ebd5412f215e87d199bc7d',
        id      => 'tk91',
        root    => 'tk-3f45110c0a568b70f2ebd5412f215e87d199bc7d',
        sha256  =>
            '83cf78a6891484e9fadf0d5eeb5284c17d350fc0f65988dd58f1ca2c25c6b11b',
        url =>
            'https://codeload.github.com/tcltk/tk/tar.gz/3f45110c0a568b70f2ebd5412f215e87d199bc7d',
        version => '9.1.0',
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
        unless $kind eq 'tcl91' || $kind eq 'tk91';

    my $work   = File::Spec->catdir( $arg{out}, 'work', 'native', 'tcltk' );
    my $prefix = File::Spec->catdir( $work,     'install' );
    my $key    = File::Spec->rel2abs($prefix);
    unless ( $prepared{$key} ) {
        _prepare_native( \%arg, $work, $prefix );
        $prepared{$key} = 1;
    }
    _check_prefix($prefix);
    my $tclsh         = File::Spec->catfile( $prefix, 'bin', 'tclsh91.exe' );
    my @makefile_args = ( '--tclsh=' . $tclsh );
    push @makefile_args, '--no-test-for-tk' if $kind eq 'tk91';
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
        unless $kind eq 'tcl91' || $kind eq 'tk91';
    my $prefix = $arg{prefix};
    _check_prefix($prefix);
    _remove_legacy_stage( $arg{stage} );

    my $stage_bin = File::Spec->catdir( $arg{stage}, 'bin' );
    my $stage_lib = File::Spec->catdir( $arg{stage}, 'lib' );
    make_path( $stage_bin, $stage_lib );
    for my $name (
        qw(tcl91.dll tcl9tk91.dll libtommath.dll zlib1.dll tclsh91.exe wish91.exe)
        )
    {
        _copy_required(
            File::Spec->catfile( $prefix,    'bin', $name ),
            File::Spec->catfile( $stage_bin, $name )
        );
    }
    for my $name (qw(tk9.1 dde1.5)) {
        my $from = File::Spec->catdir( $prefix, 'lib', $name );
        croak "Missing Tcl/Tk script library $from" unless -d $from;
        copy_tree( $from, File::Spec->catdir( $stage_lib, $name ) );
    }
    for my $name (qw(libtcl9.1.0.zip libtk9.1.0.zip)) {
        _copy_required(
            File::Spec->catfile( $prefix,    'lib', $name ),
            File::Spec->catfile( $stage_lib, $name )
        );
    }

    my $sdk = File::Spec->catdir( $arg{stage}, 'site', 'native', 'tcltk' );
    copy_tree(
        File::Spec->catdir( $prefix, 'include' ),
        File::Spec->catdir( $sdk,    'include' )
    );
    my $sdk_lib = File::Spec->catdir( $sdk, 'lib' );
    make_path($sdk_lib);
    for my $name (
        qw(tcl91.lib tclstub.lib tcl9tk91.lib tkstub.lib tommath.lib zdll.lib)
        )
    {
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
    my $stamp       = File::Spec->catfile( $prefix, '.source-sha256' );
    my $focus_patch = File::Spec->catfile( $arg->{root}, 'patches',
        'tk-9.1.0-windows-pointer-root-focus.patch' );
    my $wanted = join q{|},
        ( map { $lock->{$_}{sha256} } qw(tcl91 tk91) ),
        _file_sha256($focus_patch);
    if ( -f $stamp && _read_file($stamp) eq $wanted ) {
        _check_prefix($prefix);
        return;
    }

    my $cache = File::Spec->catdir( $arg->{out}, 'native-cache' );
    make_path($cache);
    my %archive;
    for my $id (qw(tcl91 tk91)) {
        $archive{$id} = _cached_archive( $lock->{$id}, $cache, $arg );
    }
    _remove_owned_tree( $work, $arg->{out} );
    my $source_dir = File::Spec->catdir( $work,       'source' );
    my $tcl_dir    = File::Spec->catdir( $source_dir, 'tcl91' );
    my $tk_dir     = File::Spec->catdir( $source_dir, 'tk91' );
    make_path( $tcl_dir, $tk_dir, $prefix );
    my $tcl_source = _extract_source( $archive{tcl91}, $tcl_dir,
        $source_pin{tcl91}{root} );
    my $tk_source
        = _extract_source( $archive{tk91}, $tk_dir, $source_pin{tk91}{root} );

    # https://core.tcl-lang.org/tk/tktview/ae18a4
    # Tk 9.1.0 passes PointerRoot to Tk_GetHWND on Windows and can crash.
    _patch_tk_focus( $arg, $tk_source );

    # The Tcl/Tk makefiles call git while creating build metadata. Ignore
    # incomplete Git config overrides inherited from the host environment.
    local $ENV{GIT_CONFIG_COUNT} = 0;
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
    for my $id (qw(tcl91 tk91)) {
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

sub _patch_tk_focus {
    my ( $arg, $source ) = @_;
    my $patch = File::Spec->catfile( $arg->{root}, 'patches',
        'tk-9.1.0-windows-pointer-root-focus.patch' );
    croak "Missing Tk 9.1.0 Windows focus patch $patch" unless -s $patch;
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
    for my $name (
        qw(tcl91.dll tcl9tk91.dll libtommath.dll zlib1.dll tclsh91.exe wish91.exe)
        )
    {
        my $path = File::Spec->catfile( $prefix, 'bin', $name );
        croak "Missing Tcl/Tk native binary $path" unless -s $path;
    }
    for my $relative (
        'lib/libtcl9.1.0.zip',        'lib/libtk9.1.0.zip',
        'lib/tk9.1/pkgIndex.tcl',     'lib/dde1.5/pkgIndex.tcl',
        'lib/tcl91.lib',              'lib/tcl9tk91.lib',
        'lib/tclstub.lib',            'lib/tkstub.lib',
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

sub _remove_legacy_stage {
    my ($stage) = @_;
    my $base = abs_path($stage)
        or croak "Cannot resolve Tcl/Tk stage $stage";
    $base =~ tr{\\}{/};
    for my $relative (
        qw(bin/tcl86t.dll bin/tk86t.dll bin/tclsh86t.exe bin/wish86t.exe
        lib/tcl8 lib/tcl8.6 lib/tk8.6 lib/dde1.4 lib/reg1.3
        site/native/tcltk)
        )
    {
        my $path = File::Spec->catfile( $stage, split m{/}x, $relative );
        next unless -e $path;
        my $resolved = abs_path($path)
            or croak "Cannot resolve legacy Tcl/Tk path $path";
        $resolved =~ tr{\\}{/};
        croak "Refusing to remove path outside Tcl/Tk stage: $path"
            unless index( lc($resolved), lc( $base . '/' ) ) == 0;
        if ( -d $path ) {
            remove_tree($path);
        }
        else {
            chmod 0644, $path or croak "Cannot make $path writable: $!";
            unlink $path or croak "Cannot remove $path: $!";
        }
        croak "Cannot remove legacy Tcl/Tk path $path" if -e $path;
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
    my $got = _file_sha256($path);
    croak "SHA-256 mismatch for $path: expected $wanted, got $got"
        unless $got eq $wanted;
    return;
}

sub _file_sha256 {
    my ($path) = @_;
    open my $fh, '<:raw', $path or croak "Cannot read $path: $!";
    my $got = Digest::SHA->new(256)->addfile($fh)->hexdigest;
    close $fh or croak "Cannot close $path: $!";
    return $got;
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
